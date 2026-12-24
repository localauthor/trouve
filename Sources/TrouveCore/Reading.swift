import Foundation

/// A reading shelf. A file is on a shelf when it has a Finder tag that is the shelf's name,
/// so tagging a file in Finder (or anywhere else) puts it on the shelf too. A file is on one
/// shelf at most: Trouvé takes the other shelves' tags off when it puts a file on one.
/// The shelves are set in Settings ▸ Reading, for every database (see `ShelfList`).
public struct Shelf: Codable, Identifiable, Hashable, Sendable {
    /// Never changes, so a shelf keeps its order when renamed.
    public var id: String
    /// The name shown, which is also the Finder tag. Capitals don't matter: "up next" is "Up next".
    public var title: String
    /// An SF Symbol.
    public var symbol: String

    /// The Finder tag that puts a file on the shelf: its name.
    public var tag: String { title }

    public init(id: String = UUID().uuidString, title: String, symbol: String) {
        self.id = id
        self.title = title
        self.symbol = symbol
    }

    private enum CodingKeys: String, CodingKey { case id, title, symbol, tag }

    /// Shelves saved before the name was the tag had both: the tag wins, as files have it.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        symbol = try values.decode(String.self, forKey: .symbol)
        let tag = try values.decodeIfPresent(String.self, forKey: .tag) ?? ""
        title = tag.trimmingCharacters(in: .whitespaces).isEmpty ? try values.decode(String.self, forKey: .title) : tag
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(title, forKey: .title)
        try values.encode(symbol, forKey: .symbol)
    }

    /// The shelves you start with.
    public static let defaults: [Shelf] = [
        Shelf(id: "reading-now", title: "Reading Now", symbol: "book"),
        Shelf(id: "up-next", title: "Up next", symbol: "list.number"),
        Shelf(id: "pile", title: "Pile", symbol: "square.stack.3d.up"),
        Shelf(id: "shelf", title: "Shelf", symbol: "books.vertical"),
    ]

    /// Whether `tag` is this shelf's (ignoring capitals).
    public func has(tag other: String) -> Bool {
        !tag.isEmpty && tag.caseInsensitiveCompare(other) == .orderedSame
    }

    /// The files on this shelf, as SQL over the files table (`f`). Tags are stored one per
    /// line; LIKE ignores capitals, as `has(tag:)` does.
    public var filter: SQLFilter {
        SQLFilter(condition: "(char(10) || f.tags || char(10)) LIKE ('%' || char(10) || ? || char(10) || '%')",
                  values: [tag])
    }
}

extension Array where Element == Shelf {
    /// The shelf a tag stands for.
    public func shelf(tag: String) -> Shelf? { first { $0.has(tag: tag) } }

    /// Whether this is one of the shelves' tags.
    public func isShelfTag(_ tag: String) -> Bool { shelf(tag: tag) != nil }

    /// The shelf a file with these tags is on (the first, if it somehow has several).
    public func shelf(of tags: [String]) -> Shelf? {
        tags.lazy.compactMap { shelf(tag: $0) }.first
    }

    /// A shelf as typed on the command line: "up next", "Up-Next", "upnext", "pile"…
    public func shelf(typed: String) -> Shelf? {
        let squeezed = { (text: String) in text.lowercased().filter { $0.isLetter || $0.isNumber } }
        let wanted = squeezed(typed)
        guard !wanted.isEmpty else { return nil }
        return first { squeezed($0.title) == wanted }
    }
}

/// Renaming a shelf renames its tag on the files that have it (the indexed ones: Trouvé
/// doesn't change files outside the folders it watches).
public enum ShelfRename {
    /// Replaces the tag `old` (any capitals) with `new` on these files, in its place, keeping
    /// their other tags. Returns the files changed, with their new tags, and the names of
    /// those that couldn't be changed (locked, say).
    public static func retag(_ urls: [URL], from old: String, to new: String) -> (changed: [(path: String, tags: [String])], failed: [String]) {
        var changed: [(path: String, tags: [String])] = []
        var failed: [String] = []
        for url in urls {
            guard let current = try? url.resourceValues(forKeys: [.tagNamesKey]).tagNames,
                  current.contains(where: { $0.caseInsensitiveCompare(old) == .orderedSame }) else { continue }
            var tags: [String] = []
            for tag in current.map({ $0.caseInsensitiveCompare(old) == .orderedSame ? new : $0 })
            where !tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
                tags.append(tag)
            }
            do {
                try (url as NSURL).setResourceValue(tags, forKey: .tagNamesKey)
                changed.append((url.path, tags))
            } catch {
                failed.append(url.lastPathComponent)
            }
        }
        return (changed, failed)
    }
}

/// Where the shelves are kept: shelves.json in Trouvé's folder in Application Support, shared
/// by every database (Finder tags are the same everywhere) and read by trouve-search too.
public enum ShelfList {
    public static var fileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Trouve/shelves.json")
    }

    /// The saved shelves, or the defaults if there are none yet, or they can't be read (the app
    /// then sets the file aside: see `KeptFile`).
    public static func load(from url: URL = fileURL, setAside: ((URL, Error) -> Void)? = nil) -> [Shelf] {
        KeptFile.load(url, setAside: setAside) { try JSONDecoder().decode([Shelf].self, from: $0) } ?? Shelf.defaults
    }

    public static func save(_ shelves: [Shelf], to url: URL = fileURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(shelves).write(to: url, options: .atomic)
    }
}

/// Where you were in a PDF the last time Trouvé showed it.
public struct LastPage: Equatable, Sendable {
    /// The page, counted from 1.
    public var page: Int
    /// How many pages the PDF had then.
    public var pageCount: Int
    public var date: Date
    /// The page's printed label ("xii", "214") when it isn't just the page number. Read
    /// from the index, not stored.
    public var label: String?

    public init(page: Int, pageCount: Int, date: Date, label: String? = nil) {
        self.page = page
        self.pageCount = pageCount
        self.date = date
        self.label = label
    }

    /// The label of page `page` among a PDF's labels (one per line, as the index keeps them),
    /// or nil if it's just the page number.
    public static func label(of page: Int, in labels: String?) -> String? {
        guard let labels, !labels.isEmpty else { return nil }
        let all = labels.components(separatedBy: "\n")
        guard page >= 1, page <= all.count else { return nil }
        let label = all[page - 1].trimmingCharacters(in: .whitespaces)
        return label.isEmpty || label == String(page) ? nil : label
    }
}

extension IndexDatabase {
    /// The indexed files at these URLs (files dropped on a shelf), in their order: nil for
    /// one that isn't indexed. A dragged URL can spell its path differently from the index
    /// (accents decomposed or not, a link not resolved), so each spelling is looked up.
    public func files(at urls: [URL]) -> [FileItem?] {
        let forms = urls.map(Self.pathForms(of:))
        let paths = forms.flatMap { $0 }
        guard !paths.isEmpty else { return [] }
        let marks = Array(repeating: "?", count: paths.count).joined(separator: ", ")
        let found = (try? listFiles(inside: nil, filter: SQLFilter(condition: "f.path IN (\(marks))", values: paths))) ?? []
        // Swift compares strings by meaning, so "é" matches whichever way it's written.
        return forms.map { spellings in found.first { spellings.contains($0.path) } }
    }

    /// A path as given and with links resolved, each with accents composed and decomposed.
    /// SQLite compares bytes, so all are asked for. (Not a Set: Swift thinks the
    /// spellings of "é" equal, so a Set would keep only one.)
    static func pathForms(of url: URL) -> [String] {
        var forms: [String] = []
        for path in [url.path, url.resolvingSymlinksInPath().path] {
            for form in [path, path.precomposedStringWithCanonicalMapping, path.decomposedStringWithCanonicalMapping]
            where !forms.contains(where: { Array($0.utf8) == Array(form.utf8) }) {
                forms.append(form)
            }
        }
        return forms
    }
}

/// One file on a shelf, as trouve-search lists it.
public struct ShelfEntry: Sendable {
    public var path: String
    public var kind: String
    public var pages: Int
    /// The PDF's printed page labels, one per line (see `SearchHit.labels`).
    public var labels: String?
    public var lastPage: LastPage?
    /// Its place in the shelf's order (nil: not placed, so it goes after those that are).
    public var position: Double?
    /// The title, for a BookOrbit ebook (its `path` is then `bookorbit:<id>`).
    public var title: String?
}

/// What the reading shelves keep beyond their tags, in the database's index file, by path:
///  • `reading` – the last page seen in each PDF
///  • `shelf_order` – the order you dragged each shelf's files into (by `Shelf.id`)
/// (Rebuilding the index leaves them alone: they only hold what you did, not copies of files.)
///
/// It has its own connection to the index, so it never waits for the indexer's reads, and the
/// indexer never waits for it longer than one small write. Safe to use from any thread.
public final class ReadingStore: @unchecked Sendable {
    private let connection: SQLiteConnection
    /// False for an index from before the shelves (only when opened read-only).
    private let hasTable: Bool

    /// Opens the reading table in this index file, making it if needed.
    public init(indexURL: URL) throws {
        connection = try SQLiteConnection(path: indexURL.path)
        try connection.execute("""
            CREATE TABLE IF NOT EXISTS reading (
                path    TEXT PRIMARY KEY,
                page    INTEGER,
                pages   INTEGER,
                opened  REAL,
                up_next REAL
            )
            """)
        try connection.execute("""
            CREATE TABLE IF NOT EXISTS shelf_order (
                shelf    TEXT NOT NULL,
                path     TEXT NOT NULL,
                position REAL NOT NULL,
                PRIMARY KEY (shelf, path)
            )
            """)
        // The first version kept only Up next's order, in `reading.up_next` (now unused).
        let connection = self.connection
        try connection.transaction {
            try connection.execute("""
                INSERT OR IGNORE INTO shelf_order (shelf, path, position)
                SELECT 'up-next', path, up_next FROM reading WHERE up_next IS NOT NULL
                """)
            try connection.execute("UPDATE reading SET up_next = NULL WHERE up_next IS NOT NULL")
            try connection.execute("DELETE FROM reading WHERE page IS NULL")
        }
        hasTable = true
    }

    /// Opens it without changing anything (for trouve-search).
    public init(readOnlyAt indexURL: URL) throws {
        connection = try SQLiteConnection(path: indexURL.path, readOnly: true)
        hasTable = !(try connection.query("SELECT name FROM sqlite_master WHERE name = 'shelf_order'") { $0.string(0) }).isEmpty
    }

    public func close() { connection.close() }

    // MARK: - Last page

    public func lastPage(of path: String) throws -> LastPage? {
        try lastPages(of: [path])[path]
    }

    public func lastPages(of paths: [String]) throws -> [String: LastPage] {
        guard hasTable, !paths.isEmpty else { return [:] }
        var found: [String: LastPage] = [:]
        let withLabels = hasLabels
        let labelsColumn = withLabels ? "f.labels" : "NULL"
        let labelsJoin = withLabels ? "LEFT JOIN files f ON f.path = r.path" : ""
        // A few hundred at a time: SQLite allows only so many "?" in one statement.
        for start in stride(from: 0, to: paths.count, by: 500) {
            let chunk = Array(paths[start..<min(start + 500, paths.count)])
            let marks = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
            let rows = try connection.query("""
                SELECT r.path, r.page, r.pages, r.opened, \(labelsColumn) FROM reading r \(labelsJoin)
                WHERE r.page IS NOT NULL AND r.path IN (\(marks))
                """, chunk) { row in
                let page = Int(row.int(1))
                return (row.string(0), LastPage(page: page, pageCount: Int(row.int(2)),
                                                date: Date(timeIntervalSince1970: row.double(3)),
                                                label: row.isNull(4) ? nil : LastPage.label(of: page, in: row.string(4))))
            }
            for (path, page) in rows { found[path] = page }
        }
        return found
    }

    /// The files' page labels, if the index has them (an index from before them, or a test's, doesn't).
    private var hasLabels: Bool {
        ((try? connection.query("PRAGMA table_info(files)") { $0.string(1) }) ?? []).contains("labels")
    }

    public func setLastPage(_ page: LastPage, of path: String) throws {
        try connection.execute("""
            INSERT INTO reading (path, page, pages, opened) VALUES (?, ?, ?, ?)
            ON CONFLICT(path) DO UPDATE SET page = excluded.page, pages = excluded.pages, opened = excluded.opened
            """, [path, page.page, page.pageCount, page.date.timeIntervalSince1970])
    }

    // MARK: - Order

    /// Every shelf's placed paths, first first, by shelf id. (Files tagged elsewhere aren't
    /// placed until you move them.)
    public func orders() throws -> [String: [String]] {
        guard hasTable else { return [:] }
        let rows = try connection.query("SELECT shelf, path FROM shelf_order ORDER BY shelf, position") {
            ($0.string(0), $0.string(1))
        }
        return Dictionary(grouping: rows, by: \.0).mapValues { $0.map(\.1) }
    }

    /// Puts a shelf in this order. Paths left out lose their place.
    public func setOrder(_ paths: [String], of shelf: String) throws {
        try connection.transaction {
            try connection.execute("DELETE FROM shelf_order WHERE shelf = ?", [shelf])
            for (index, path) in paths.enumerated() {
                try connection.execute("INSERT OR REPLACE INTO shelf_order (shelf, path, position) VALUES (?, ?, ?)",
                                       [shelf, path, Double(index)])
            }
        }
    }

    // MARK: - Files that moved

    /// A file was renamed or moved by Trouvé: its last page and places go with it.
    public func move(from old: String, to new: String) throws {
        try connection.transaction {
            try connection.execute("DELETE FROM reading WHERE path = ?", [new])
            try connection.execute("UPDATE reading SET path = ? WHERE path = ?", [new, old])
            try connection.execute("DELETE FROM shelf_order WHERE path = ?", [new])
            try connection.execute("UPDATE shelf_order SET path = ? WHERE path = ?", [new, old])
        }
    }

    // MARK: - Listing a shelf (trouve-search)

    /// The files on a shelf, inside `folders` if given: those placed in its order, then the
    /// others by name. Reads the index's files table, so the store must be on an index file.
    public func entries(on shelf: Shelf, inside folders: [String]? = nil, ebooks: [ShelvedBook] = []) throws -> [ShelfEntry] {
        let columns = Set(try connection.query("PRAGMA table_info(files)") { $0.string(1) })
        let labels = columns.contains("labels") ? "f.labels" : "NULL"
        let pages = columns.contains("pages") ? "f.pages" : "0"
        let join = hasTable ? "LEFT JOIN reading r ON r.path = f.path LEFT JOIN shelf_order o ON o.path = f.path AND o.shelf = ?" : ""
        let reading = hasTable ? "r.page, r.pages, r.opened, o.position" : "NULL, NULL, NULL, NULL"
        var sql = "SELECT f.path, f.kind, \(pages), \(labels), \(reading) FROM files f \(join) WHERE \(shelf.filter.condition)"
        var arguments: [Any?] = (hasTable ? [shelf.id] : []) + shelf.filter.values
        if let (condition, values) = IndexDatabase.pathCondition(column: "f.path", folders: folders) {
            sql += " AND " + condition
            arguments += values
        }
        var entries = try connection.query(sql, arguments) { row in
            ShelfEntry(path: row.string(0), kind: row.string(1), pages: max(Int(row.int(2)), 0),
                       labels: row.isNull(3) ? nil : row.string(3),
                       lastPage: row.isNull(4) ? nil : LastPage(page: Int(row.int(4)), pageCount: Int(row.int(5)),
                                                                date: Date(timeIntervalSince1970: row.double(6))),
                       position: row.isNull(7) ? nil : row.double(7), title: nil)
        }
        // Ebooks aren't in any folder, so a search limited to folders leaves them out.
        if folders == nil, !ebooks.isEmpty {
            let order = try orders()[shelf.id] ?? []
            for book in ebooks where book.shelf == shelf.id {
                entries.append(ShelfEntry(path: book.orderKey, kind: "BookOrbit ebook", pages: 0, labels: nil, lastPage: nil,
                                          position: order.firstIndex(of: book.orderKey).map(Double.init), title: book.title))
            }
        }
        return entries.sorted { a, b in
            switch (a.position, b.position) {
            case let (x?, y?) where x != y: return x < y
            case (.some, nil): return true
            case (nil, .some): return false
            default:
                let nameA = a.title ?? (a.path as NSString).lastPathComponent, nameB = b.title ?? (b.path as NSString).lastPathComponent
                return nameA.localizedStandardCompare(nameB) == .orderedAscending
            }
        }
    }
}

public enum ShelfOrder {
    /// `new`, a shelf's order made from the rows shown, with the entries of `old` that weren't
    /// shown because they're hidden put back, each after the same neighbour as before.
    public static func keeping(_ isHidden: (String) -> Bool, of old: [String], in new: [String]) -> [String] {
        var order = new
        var after = 0   // where the next hidden entry goes
        for key in old {
            if let index = order.firstIndex(of: key) {
                after = index + 1
            } else if isHidden(key) {
                order.insert(key, at: after)
                after += 1
            }
        }
        return order
    }
}
