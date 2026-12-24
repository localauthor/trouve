import Foundation

/// A BookOrbit ebook put on a reading shelf. Ebooks have no file to tag, so Trouvé keeps them
/// in bookorbit-shelf.json (shared by every database, and read by trouve-search too).
public struct ShelvedBook: Codable, Hashable, Identifiable, Sendable {
    public var id: Int { bookID }
    public var bookID: Int
    /// The file Readest or the BookOrbit reader opens.
    public var fileID: Int?
    /// "EPUB", "PDF"… (may be empty).
    public var format: String
    /// `Shelf.id`.
    public var shelf: String
    public var placed: Date
    /// A copy of what BookOrbit said when it was put on the shelf, so the shelf shows
    /// without asking the server.
    public var title: String
    public var authors: [String]
    public var hasCover: Bool

    public init(bookID: Int, fileID: Int?, format: String, shelf: String, placed: Date = Date(),
                title: String, authors: [String], hasCover: Bool) {
        self.bookID = bookID
        self.fileID = fileID
        self.format = format
        self.shelf = shelf
        self.placed = placed
        self.title = title
        self.authors = authors
        self.hasCover = hasCover
    }

    /// How the book is named in a shelf's order (`shelf_order.path`).
    public var orderKey: String { Self.orderKey(bookID) }
    public static func orderKey(_ bookID: Int) -> String { "bookorbit:\(bookID)" }
    public static func bookID(fromKey key: String) -> Int? {
        key.hasPrefix("bookorbit:") ? Int(key.dropFirst("bookorbit:".count)) : nil
    }
}

/// Everything kept for ebooks on shelves.
public struct EbookShelfFile: Codable, Equatable, Sendable {
    public var books: [ShelvedBook] = []
    /// Shelf id → BookOrbit collection id: shelves linked to a collection (Settings ▸ Reading).
    public var links: [String: Int] = [:]
    /// Shelf id → the book ids its collection held when last compared, to tell what was added
    /// or removed in BookOrbit since from what Trouvé changed.
    public var seen: [String: [Int]] = [:]
    /// The BookOrbit server `links` and `seen` belong to (collection numbers mean nothing on
    /// another server). Nil in files saved before this was kept.
    public var server: String?

    public init() {}

    public static var fileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Trouve/bookorbit-shelf.json")
    }

    /// The saved file, or an empty one if there's none yet, or it can't be read (the app then
    /// sets it aside: see `KeptFile`).
    public static func load(from url: URL = fileURL, setAside: ((URL, Error) -> Void)? = nil) -> EbookShelfFile {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return KeptFile.load(url, setAside: setAside) { try decoder.decode(EbookShelfFile.self, from: $0) } ?? EbookShelfFile()
    }

    public func save(to url: URL = fileURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    /// Brings the copies of what BookOrbit said about the shelved books up to date: a book's file
    /// gets a new number when it's replaced there, and titles get corrected. Returns whether
    /// anything changed.
    ///
    /// Only for a book that still has its title or its authors: after moving to another server,
    /// the same number can be a different book.
    public mutating func refresh(from library: [CatalogBook]) -> Bool {
        let fresh = Dictionary(library.map { ($0.bookID, $0) }, uniquingKeysWith: { first, _ in first })
        let before = books
        for index in books.indices {
            let old = books[index]
            guard let now = fresh[old.bookID],
                  now.title == old.title || (!old.authors.isEmpty && now.authors == old.authors) else { continue }
            books[index].fileID = now.fileID
            books[index].format = now.format
            books[index].title = now.title
            books[index].authors = now.authors
            books[index].hasCover = now.hasCover
        }
        return books != before
    }

    /// The books on a shelf, in the shelf's order (`order`: keys as `ShelvedBook.orderKey`),
    /// those not placed after, by title.
    public func books(on shelfID: String, order: [String] = []) -> [ShelvedBook] {
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        return books.filter { $0.shelf == shelfID }.sorted { a, b in
            switch (rank[a.orderKey], rank[b.orderKey]) {
            case let (x?, y?): return x < y
            case (.some, nil): return true
            case (nil, .some): return false
            default: return a.title.localizedStandardCompare(b.title) == .orderedAscending
            }
        }
    }
}
