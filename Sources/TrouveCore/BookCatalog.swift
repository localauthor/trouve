import Foundation

/// One book of the BookOrbit library as last fetched: enough to find it by title or author and
/// to open it, without asking the server.
public struct CatalogBook: Codable, Hashable, Identifiable, Sendable {
    public var id: Int { bookID }
    public var bookID: Int
    /// The file Readest or the BookOrbit reader opens.
    public var fileID: Int?
    /// "EPUB", "PDF"… (may be empty).
    public var format: String
    public var title: String
    public var authors: [String]
    public var hasCover: Bool
    public var libraryID: Int?
    public var added: Date
    public var modified: Date

    public init(bookID: Int, fileID: Int?, format: String, title: String, authors: [String],
                hasCover: Bool, libraryID: Int?, added: Date, modified: Date) {
        self.bookID = bookID
        self.fileID = fileID
        self.format = format
        self.title = title
        self.authors = authors
        self.hasCover = hasCover
        self.libraryID = libraryID
        self.added = added
        self.modified = modified
    }
}

/// Every book in the BookOrbit libraries, kept in bookorbit-catalog.json so searches find books
/// that aren't on a shelf. Replaced whole each time the libraries are fetched (a few hundred
/// books are about 100 KB). Only metadata: BookOrbit's API gives no book text.
public struct BookCatalog: Codable, Equatable, Sendable {
    /// The server the books came from (lower case); the catalog means nothing for another one.
    public var server: String?
    public var books: [CatalogBook] = []
    public var fetched: Date?

    public init() {}

    public static var fileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Trouve/bookorbit-catalog.json")
    }

    public static func load(from url: URL = fileURL) -> BookCatalog {
        guard let data = try? Data(contentsOf: url) else { return BookCatalog() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(BookCatalog.self, from: data)) ?? BookCatalog()
    }

    public func save(to url: URL = fileURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}
