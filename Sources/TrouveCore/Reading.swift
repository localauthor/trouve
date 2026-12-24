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

/// What the reading shelves keep beyond their tags, by path, in reading.sqlite beside the index:
///  • `reading` – the last page seen in each PDF
///  • `shelf_order` – the order you dragged each shelf's files into (by `Shelf.id`)
///
/// It's a small file of its own because, unlike the index, it can't be made again from your
/// files. Saving here also never waits for the indexer, or for the index being compacted.
/// (Before Trouvé 0.4 these tables were in the index: they're copied from there once.)
/// Safe to use from any thread.
public final class ReadingStore: @unchecked Sendable {
    /// reading.sqlite. Read-only, it can be the index instead: one an older Trouvé made.
    private let connection: SQLiteConnection
    /// The index, only read: which files are on a shelf, and the PDFs' page labels.
    private let index: SQLiteConnection
    /// False for an index from before the shelves (only when opened read-only).
    private let hasTable: Bool

    static func fileURL(beside indexURL: URL) -> URL {
        indexURL.deletingLastPathComponent().appendingPathComponent("reading.sqlite")
    }

    /// Opens the store beside this index, making it if needed.
    public init(indexURL: URL) throws {
        index = try SQLiteConnection(path: indexURL.path, readOnly: true)
        let fileURL = Self.fileURL(beside: indexURL)
        do {
            connection = try Self.open(fileURL)
        } catch let failure as SQLiteConnection.Failure where failure.isDamagedFile {
            IndexDatabase.setAside(fileURL)   // kept under another name
            connection = try Self.open(fileURL)
        }
        hasTable = true
        try copyFromIndex()
    }

    /// Opens it without changing anything (for trouve-search).
    public init(readOnlyAt indexURL: URL) throws {
        index = try SQLiteConnection(path: indexURL.path, readOnly: true)
        let fileURL = Self.fileURL(beside: indexURL)
        connection = FileManager.default.fileExists(atPath: fileURL.path)
            ? try SQLiteConnection(path: fileURL.path, readOnly: true) : index
        hasTable = try Self.hasTable("shelf_order", in: connection)
    }

    public func close() {
        connection.close()
        index.close()
    }

    private static func open(_ fileURL: URL) throws -> SQLiteConnection {
        let connection = try SQLiteConnection(path: fileURL.path)
        try connection.execute("""
            CREATE TABLE IF NOT EXISTS reading (
                path    TEXT PRIMARY KEY,
                page    INTEGER NOT NULL,
                pages   INTEGER,
                opened  REAL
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
        return connection
    }

    private static func hasTable(_ name: String, in connection: SQLiteConnection) throws -> Bool {
        try !connection.query("SELECT 1 FROM sqlite_master WHERE name = ?", [name]) { _ in true }.isEmpty
    }

    /// Once: takes over what an older Trouvé kept in the index. (It stays there too, unused.)
    private func copyFromIndex() throws {
        let copied: Int64 = 1
        guard try connection.query("PRAGMA user_version", makeValue: { $0.int(0) }).first != copied else { return }
        let places = try !Self.hasTable("shelf_order", in: index) ? [] :
            index.query("SELECT shelf, path, position FROM shelf_order") { ($0.string(0), $0.string(1), $0.double(2)) }
        let hasReading = try Self.hasTable("reading", in: index)
        let pages = try !hasReading ? [] :
            index.query("SELECT path, page, pages, opened FROM reading WHERE page IS NOT NULL") {
                ($0.string(0), $0.int(1), $0.int(2), $0.double(3))
            }
        // The first version kept only Up next's order, in `reading.up_next`.
        let upNext = try !hasReading ? [] :
            index.query("SELECT path, up_next FROM reading WHERE up_next IS NOT NULL") { ("up-next", $0.string(0), $0.double(1)) }
        try connection.transaction {
            for (path, page, count, opened) in pages {
                try connection.execute("INSERT OR IGNORE INTO reading (path, page, pages, opened) VALUES (?, ?, ?, ?)",
                                       [path, page, count, opened])
            }
            for (shelf, path, position) in places + upNext {
                try connection.execute("INSERT OR IGNORE INTO shelf_order (shelf, path, position) VALUES (?, ?, ?)",
                                       [shelf, path, position])
            }
            try connection.execute("PRAGMA user_version = \(copied)")
        }
    }

    /// The ways a path's accents can be written, for looking it up: SQLite compares bytes.
    private static func spellings(of path: String) -> [String] {
        [path, path.precomposedStringWithCanonicalMapping, path.decomposedStringWithCanonicalMapping]
            .reduce(into: []) { forms, form in
                if !forms.contains(where: { $0.utf8.elementsEqual(form.utf8) }) { forms.append(form) }
            }
    }

    // MARK: - Last page

    public func lastPage(of path: String) throws -> LastPage? {
        try lastPages(of: [path])[path]
    }

    /// The last pages of the files that have one, with their printed labels.
    public func lastPages(of paths: [String]) throws -> [String: LastPage] {
        var found = try storedPages(of: paths)
        guard !found.isEmpty, try columnsOfFiles().contains("labels") else { return found }
        try forEachRow("SELECT path, labels FROM files WHERE path IN", Array(found.keys), in: index) { row in
            let path = row.string(0)
            if let page = found[path]?.page, !row.isNull(1) { found[path]?.label = LastPage.label(of: page, in: row.string(1)) }
        }
        return found
    }

    private func storedPages(of paths: [String]) throws -> [String: LastPage] {
        guard hasTable else { return [:] }
        var found: [String: LastPage] = [:]
        try forEachRow("SELECT path, page, pages, opened FROM reading WHERE page IS NOT NULL AND path IN", paths, in: connection) { row in
            let page = LastPage(page: Int(row.int(1)), pageCount: Int(row.int(2)), date: Date(timeIntervalSince1970: row.double(3)))
            // Under two spellings: the latest.
            if let other = found[row.string(0)], other.date > page.date { return }
            found[row.string(0)] = page
        }
        return found
    }

    /// Runs `sql`, which ends in "IN", for these paths in each of their spellings.
    private func forEachRow(_ sql: String, _ paths: [String], in connection: SQLiteConnection,
                            _ use: (SQLiteConnection.Row) -> Void) throws {
        // A few hundred at a time: SQLite allows only so many "?" in one statement.
        for start in stride(from: 0, to: paths.count, by: 250) {
            let chunk = paths[start..<min(start + 250, paths.count)].flatMap(Self.spellings(of:))
            let marks = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
            try connection.forEach("\(sql) (\(marks))", chunk) { row in
                use(row)
                return true
            }
        }
    }

    /// Which columns the index has (one an older Trouvé made, or a test's, can lack some).
    private func columnsOfFiles() throws -> Set<String> {
        Set(try index.query("PRAGMA table_info(files)") { $0.string(1) })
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

    /// A file or folder was renamed or moved: its last page and places go with it, and those of
    /// everything in the folder.
    public func move(from old: String, to new: String) throws {
        guard old != new else { return }
        try connection.transaction {
            for table in ["reading", "shelf_order"] {
                // What was kept for another file that used to be there isn't about this one.
                try connection.execute("DELETE FROM \(table) WHERE path = ?", [new])
                for old in Self.spellings(of: old) {
                    let (insideOld, oldRange) = IndexDatabase.pathCondition(column: "path", folders: [old])!
                    try connection.execute("""
                        UPDATE OR REPLACE \(table) SET path = ? || substr(path, length(?) + 1) WHERE path = ? OR \(insideOld)
                        """, [new, old, old] + oldRange)
                }
            }
        }
    }

    // MARK: - Listing a shelf (trouve-search)

    /// The files on a shelf, inside `folders` if given: those placed in its order, then the
    /// others by name.
    public func entries(on shelf: Shelf, inside folders: [String]? = nil, ebooks: [ShelvedBook] = []) throws -> [ShelfEntry] {
        let columns = try columnsOfFiles()
        var sql = """
            SELECT f.path, f.kind, \(columns.contains("pages") ? "f.pages" : "0"), \(columns.contains("labels") ? "f.labels" : "NULL")
            FROM files f WHERE \(shelf.filter.condition)
            """
        var arguments = shelf.filter.values
        if let (condition, values) = IndexDatabase.pathCondition(column: "f.path", folders: folders) {
            sql += " AND " + condition
            arguments += values
        }
        var entries = try index.query(sql, arguments) { row in
            ShelfEntry(path: row.string(0), kind: row.string(1), pages: max(Int(row.int(2)), 0),
                       labels: row.isNull(3) ? nil : row.string(3))
        }
        let lastPages = try storedPages(of: entries.map(\.path))
        let order = try orders()[shelf.id] ?? []
        let positions = Dictionary(order.enumerated().map { ($1, Double($0)) }, uniquingKeysWith: min)
        for at in entries.indices {
            entries[at].lastPage = lastPages[entries[at].path]
            entries[at].position = positions[entries[at].path]
        }
        // Ebooks aren't in any folder, so a search limited to folders leaves them out.
        if folders == nil {
            for book in ebooks where book.shelf == shelf.id {
                entries.append(ShelfEntry(path: book.orderKey, kind: "BookOrbit ebook", pages: 0, labels: nil, lastPage: nil,
                                          position: positions[book.orderKey], title: book.title))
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

/// Where `path` is after the file or folder `old` became `new`: whatever is in a folder goes along.
public func path(_ path: String, afterMoving old: String, to new: String) -> String {
    if path == old { return new }
    return path.hasPrefix(old + "/") ? new + path.dropFirst(old.count) : path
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
