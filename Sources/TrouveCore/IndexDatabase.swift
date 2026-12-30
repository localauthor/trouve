import Foundation

/// Everything the index stores about one file.
public struct FileRecord: Sendable {
    public var path: String
    public var name: String
    public var kind: String
    public var size: Int64
    public var modified: Double   // seconds since 1970
    public var added: Double      // when it arrived in its folder (Finder's "Date Added"), seconds since 1970
    public var pages: Int         // number of pages (PDFs only; 0 for everything else)
    public var labels: String?    // a PDF's printed page labels, one per line ("" if they're just 1, 2, 3…
                                  // or it isn't a PDF; nil if not known yet): see Indexer.pageInfo
    public var tags: [String]
    public var content: String    // the file's text ("" if we can't or don't read it)
    public var comment: String    // the file's Finder comment ("" if none)
    public var unread: UnreadReason? = nil   // why `content` wasn't read, if it should have been

    public init(path: String, name: String, kind: String, size: Int64, modified: Double, added: Double,
                pages: Int, labels: String?, tags: [String], content: String, comment: String = "") {
        self.path = path
        self.name = name
        self.kind = kind
        self.size = size
        self.modified = modified
        self.added = added
        self.pages = pages
        self.labels = labels
        self.tags = tags
        self.content = content
        self.comment = comment
    }
}

/// What we compare to decide whether a file changed since it was indexed.
public struct FileStamp: Equatable, Sendable {
    public var modified: Double
    public var size: Int64
    public var tags: String   // tags joined with newlines
    public var comment: String

    public init(modified: Double, size: Int64, tags: String, comment: String = "") {
        self.modified = modified
        self.size = size
        self.tags = tags
        self.comment = comment
    }

    /// The same file with only its Finder comment changed (so its text needn't be read again).
    public func differsOnlyInComment(from other: FileStamp) -> Bool {
        comment != other.comment && modified == other.modified && size == other.size && tags == other.tags
    }
}

/// One row in the middle file list.
public struct FileItem: Identifiable, Hashable, Sendable {
    public let id: Int64
    public let path: String
    public let name: String
    public let kind: String
    public let size: Int64
    public let modified: Date
    public let added: Date
    public let pages: Int
    public let tags: [String]
    /// Search excerpt with highlighted matches (only for search results; set by the app).
    public var snippet: AttributedString?
    /// The databases it was found in, when searching all databases (else empty).
    public var databases: [String] = []
    /// How many times the search words occur in its text (only for search results; set by the app).
    public var hits: Int?
    /// For sorting by hits: files not counted (yet) go last.
    public var hitsSortKey: Int { hits ?? -1 }

    public init(id: Int64, path: String, name: String, kind: String, size: Int64, modified: Date, added: Date,
                pages: Int, tags: [String], snippet: AttributedString? = nil) {
        self.id = id
        self.path = path
        self.name = name
        self.kind = kind
        self.size = size
        self.modified = modified
        self.added = added
        self.pages = pages
        self.tags = tags
        self.snippet = snippet
    }

    /// A folder found by `folder:` (folders aren't indexed; the app lists them from disk).
    public static let folderKind = "Folder"
    public var isFolder: Bool { kind == Self.folderKind }

    public var url: URL { URL(fileURLWithPath: path) }
    public var tagsText: String { tags.joined(separator: ", ") }
}

/// One search result as trouve-search prints it.
public struct SearchHit: Equatable, Sendable {
    public let id: Int64
    public let path: String
    public let kind: String
    public let pages: Int64
    /// The PDF's printed page labels, one per line ("" when they're the page numbers;
    /// nil when not known yet, or the index is from a Trouvé that didn't store them).
    public let labels: String?
    /// When the file was last changed (seconds since 1970), for ordering results with no score.
    public var modified: Double = 0
}

/// A piece of SQL that narrows the file list, with its `?` values in order.
/// It refers to the files table as `f`. Used for smart folders' rules and for type:, after: and before:.
/// The values are only ever strings, numbers or nil, so a filter can be handed to another thread.
public struct SQLFilter: @unchecked Sendable {
    public var condition: String
    public var values: [Any?]

    public init(condition: String, values: [Any?]) {
        self.condition = condition
        self.values = values
    }

    /// Several filters that must all match.
    public static func all(_ filters: [SQLFilter]) -> SQLFilter? {
        guard !filters.isEmpty else { return nil }
        return SQLFilter(condition: filters.map { "(\($0.condition))" }.joined(separator: " AND "),
                         values: filters.flatMap(\.values))
    }
}

/// The search index: one SQLite file in ~/Library/Application Support/Trouve/.
///
/// It has two tables:
///  • `files` – one row per file (path, name, kind, size, date, tags, Finder comment)
///  • `fts`   – an SQLite "FTS5" full-text index over name, path, tags, content and
///              Finder comment, with the same row id as `files`. (Indexes made before
///              comments have no comment column until `addCommentColumn` runs.)
///
/// Two connections are used: one for the background indexer (writes) and one
/// for the window (reads), so searching never waits for indexing. A third, opened when it's
/// first needed, counts hits, which can take seconds (see `hitCounts`).
/// trouve-search opens it read-only (`init(readOnlyAt:)`), with one connection.
/// Safe to use from any thread: each connection has its own lock (see SQLiteConnection).
public final class IndexDatabase: @unchecked Sendable {
    /// Bump this when the table layout changes; the index is then rebuilt from scratch.
    private static let schemaVersion: Int64 = 1

    private let writer: SQLiteConnection
    private let reader: SQLiteConnection
    private let fileURL: URL
    /// The connection hits are counted on (nil until then), and whether the index was closed.
    private var counter: SQLiteConnection?
    private var isClosed = false
    /// Guards `counter` and `isClosed`.
    private let counterLock = NSLock()
    /// The labels column, or NULL for a read-only index made before it existed (see createTables).
    private let labelsColumn: String
    /// Whether `fts` has its comment column. Only used while holding the writer's lock.
    private var ftsHasComment: Bool

    /// ~/Library/Application Support/Trouve
    public static let folderURL = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Trouve", isDirectory: true)

    /// - Parameter setAsideIfDamaged: if SQLite says the file is damaged (or isn't a database),
    ///   rename it and make a new index, instead of failing. Any other error (busy, no room,
    ///   not allowed…) is thrown and the file is left where it is.
    public init(fileURL: URL = IndexDatabase.folderURL.appendingPathComponent("index.sqlite"),
                setAsideIfDamaged: Bool = true) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let opened: (writer: SQLiteConnection, reader: SQLiteConnection)
        do {
            opened = try Self.open(fileURL)
        } catch let failure as SQLiteConnection.Failure where setAsideIfDamaged && failure.isDamagedFile {
            // The index file is damaged (or not an index at all). It's set aside and a new one is
            // built, instead of the app not starting.
            Self.setAside(fileURL)
            opened = try Self.open(fileURL)
        }
        writer = opened.writer
        reader = opened.reader
        self.fileURL = fileURL
        labelsColumn = "f.labels"
        ftsHasComment = try Self.ftsColumns(writer).contains("comment")
    }

    /// Closes the index file, once whatever is reading or writing it now is done. Used when
    /// a database is closed; anything that still tries to use it afterwards gets an error.
    public func close() {
        let counter = counterLock.withLock {
            isClosed = true   // a count under way stops
            return self.counter
        }
        counter?.close()
        writer.close()
        if reader !== writer { reader.close() }
    }

    private func counterConnection() throws -> SQLiteConnection {
        try counterLock.withLock {
            guard !isClosed else { throw SQLiteConnection.Failure(message: "The index is closed.") }
            if let counter { return counter }
            let made = try SQLiteConnection(path: fileURL.path, readOnly: true)
            // A temporary table, so it works on read-only indexes too.
            try made.execute("CREATE VIRTUAL TABLE temp.fts_positions USING fts5vocab(main, fts, instance)")
            counter = made
            return made
        }
    }

    /// Opens an existing index without changing it: no tables are made or updated, and
    /// writing fails. Safe while Trouvé is indexing.
    public init(readOnlyAt fileURL: URL) throws {
        let connection = try SQLiteConnection(path: fileURL.path, readOnly: true)
        writer = connection
        reader = connection
        self.fileURL = fileURL
        let columns = try connection.query("PRAGMA table_info(files)") { $0.string(1) }
        labelsColumn = columns.contains("labels") ? "f.labels" : "NULL"
        ftsHasComment = try Self.ftsColumns(connection).contains("comment")
    }

    private static func ftsColumns(_ connection: SQLiteConnection) throws -> [String] {
        try connection.query("PRAGMA table_info(fts)") { $0.string(1) }
    }

    /// The full-text table, as made now.
    private static func createFTS(named name: String) -> String {
        // unicode61 + remove_diacritics 2  →  "š" matches "s", "É" matches "e".
        // No stemming: words are matched as written.
        """
        CREATE VIRTUAL TABLE IF NOT EXISTS \(name) USING fts5(
            name, path, tags, content, comment,
            tokenize = 'unicode61 remove_diacritics 2'
        )
        """
    }

    /// Gives an index made before Finder comments were searched its comment column.
    /// FTS5 can't add a column, so the whole text index is copied into a new table: about
    /// a minute for a big index. Searching goes on in the old table meanwhile; saving waits.
    /// Returns whether there was anything to do.
    @discardableResult
    public func addCommentColumn() throws -> Bool {
        var added = false
        try writer.transaction {
            guard !ftsHasComment else { return }
            try writer.execute("DROP TABLE IF EXISTS fts_new")
            try writer.execute(Self.createFTS(named: "fts_new"))
            try writer.execute("""
                INSERT INTO fts_new (rowid, name, path, tags, content, comment)
                SELECT rowid, name, path, tags, content, '' FROM fts
                """)
            let comments = try writer.query("SELECT id, tags, comment FROM files WHERE comment != ''") {
                ($0.int(0), $0.string(1), $0.string(2))
            }
            for (id, tags, comment) in comments {
                try writer.execute("UPDATE fts_new SET tags = ?, comment = ? WHERE rowid = ?",
                                   [Self.searchedTags(tags.isEmpty ? [] : tags.components(separatedBy: "\n")),
                                    comment.precomposedStringWithCanonicalMapping, id])
            }
            try writer.execute("DROP TABLE fts")
            try writer.execute("ALTER TABLE fts_new RENAME TO fts")
            ftsHasComment = true
            added = true
        }
        return added
    }

    private static func open(_ fileURL: URL) throws -> (writer: SQLiteConnection, reader: SQLiteConnection) {
        let writer = try SQLiteConnection(path: fileURL.path)
        try writer.execute("PRAGMA journal_mode = WAL")    // lets reading and writing happen at once
        try writer.execute("PRAGMA synchronous = NORMAL")
        try createTables(using: writer)
        let reader = try SQLiteConnection(path: fileURL.path)
        return (writer, reader)
    }

    /// Renames a damaged index (and its -wal and -shm side files) to "index-damaged…",
    /// keeping any damaged index set aside before ("index-damaged 2.sqlite"…).
    static func setAside(_ fileURL: URL) {
        let manager = FileManager.default
        let folder = fileURL.deletingLastPathComponent()
        let name = fileURL.deletingPathExtension().lastPathComponent
        let ext = fileURL.pathExtension
        // The first name none of the three files has yet.
        var damagedName = "\(name)-damaged"
        var number = 2
        while ["", "-wal", "-shm"].contains(where: {
            manager.fileExists(atPath: folder.appendingPathComponent("\(damagedName).\(ext)\($0)").path)
        }) {
            damagedName = "\(name)-damaged \(number)"
            number += 1
        }
        for suffix in ["", "-wal", "-shm"] {
            let file = folder.appendingPathComponent("\(name).\(ext)\(suffix)")
            let damaged = folder.appendingPathComponent("\(damagedName).\(ext)\(suffix)")
            try? manager.moveItem(at: file, to: damaged)
        }
    }

    private static func createTables(using writer: SQLiteConnection) throws {
        let version = try writer.query("PRAGMA user_version") { $0.int(0) }.first ?? 0
        if version != schemaVersion {
            try writer.execute("DROP TABLE IF EXISTS files")
            try writer.execute("DROP TABLE IF EXISTS fts")
        }
        try writer.execute("""
            CREATE TABLE IF NOT EXISTS files (
                id       INTEGER PRIMARY KEY,
                path     TEXT NOT NULL UNIQUE,
                name     TEXT NOT NULL,
                kind     TEXT NOT NULL,
                size     INTEGER NOT NULL,
                modified REAL NOT NULL,
                tags     TEXT NOT NULL DEFAULT ''
            )
            """)
        try writer.execute(createFTS(named: "fts"))
        try writer.execute("PRAGMA user_version = \(schemaVersion)")
        // Columns added after the first version: added in place, so the index isn't rebuilt.
        // Files indexed before have 0 here until the indexer fills them in (see Indexer.fillInNewColumns).
        let columns = Set(try writer.query("PRAGMA table_info(files)") { $0.string(1) })
        if !columns.contains("added") {
            try writer.execute("ALTER TABLE files ADD COLUMN added REAL NOT NULL DEFAULT 0")
        }
        if !columns.contains("pages") {
            try writer.execute("ALTER TABLE files ADD COLUMN pages INTEGER NOT NULL DEFAULT -1")
        }
        // NULL until the indexer works them out (see Indexer.fillInPageLabels).
        if !columns.contains("labels") {
            try writer.execute("ALTER TABLE files ADD COLUMN labels TEXT")
        }
        // Files indexed before have "" until the indexer notices their comment (see Indexer.scan).
        if !columns.contains("comment") {
            try writer.execute("ALTER TABLE files ADD COLUMN comment TEXT NOT NULL DEFAULT ''")
        }
        // An UnreadReason, or 0.
        if !columns.contains("unread") {
            try writer.execute("ALTER TABLE files ADD COLUMN unread INTEGER NOT NULL DEFAULT 0")
        }
        // 1 for a PDF with no text on most of its pages (see PageText), else 0.
        // NULL until it's worked out (see fillInTextless).
        if !columns.contains("textless") {
            try writer.execute("ALTER TABLE files ADD COLUMN textless INTEGER")
        }
    }

    // MARK: - Writing (used by the indexer)

    /// Adds new files or replaces the stored version of files already in the index.
    /// A file that couldn't be read (`unread`) keeps the text it had, and is stored with a date
    /// a millisecond off, so it never looks up to date and is read when that becomes possible.
    public func save(_ records: [FileRecord]) throws {
        try writer.transaction {
            for record in records {
                let tags = record.tags.joined(separator: "\n")
                if let reason = record.unread, try keepText(of: record, reason) { continue }
                let storedDate = record.unread == nil ? record.modified : record.modified - 0.001
                let unread = record.unread?.rawValue ?? 0
                let textless = Self.textless(record)
                let existingID = try writer.query("SELECT id FROM files WHERE path = ?", [record.path]) { $0.int(0) }.first
                let id: Int64
                if let existingID {
                    id = existingID
                    try writer.execute("UPDATE files SET name = ?, kind = ?, size = ?, modified = ?, added = CASE WHEN added > 0 THEN added ELSE ? END, pages = ?, labels = ?, tags = ?, comment = ?, unread = ?, textless = ? WHERE id = ?",
                                       [record.name, record.kind, record.size, storedDate, record.added, record.pages, record.labels, tags, record.comment, unread, textless, id])
                    try writer.execute("DELETE FROM fts WHERE rowid = ?", [id])
                } else {
                    try writer.execute("INSERT INTO files (path, name, kind, size, modified, added, pages, labels, tags, comment, unread, textless) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                                       [record.path, record.name, record.kind, record.size, storedDate, record.added, record.pages, record.labels, tags, record.comment, unread, textless])
                    id = writer.lastInsertedID
                }
                // Text goes in "precomposed" form so é typed on the keyboard and é from a
                // file name (which macOS may store as e + accent) are treated the same.
                var values: [Any?] = [id,
                                      record.name.precomposedStringWithCanonicalMapping,
                                      record.path.precomposedStringWithCanonicalMapping,
                                      Self.searchedTags(record.tags),
                                      Self.withoutNulls(record.content).precomposedStringWithCanonicalMapping]
                if ftsHasComment {
                    values.append(record.comment.precomposedStringWithCanonicalMapping)
                    try writer.execute("INSERT INTO fts (rowid, name, path, tags, content, comment) VALUES (?, ?, ?, ?, ?, ?)", values)
                } else {
                    try writer.execute("INSERT INTO fts (rowid, name, path, tags, content) VALUES (?, ?, ?, ?, ?)", values)
                }
            }
        }
    }

    /// SQLite takes a null character for the end of the text, and some PDFs have them (JSTOR's, on
    /// the cover sheet): each becomes a space, or everything after the first would be lost.
    private static func withoutNulls(_ text: String) -> String {
        text.utf8.contains(0) ? text.replacingOccurrences(of: "\0", with: " ") : text
    }

    /// What goes in the textless column. Nil for a PDF that's only listed so far, not read
    /// (its labels aren't known yet either).
    private static func textless(_ record: FileRecord) -> Int64? {
        guard record.path.lowercased().hasSuffix(".pdf") else { return 0 }
        if record.labels == nil && record.content.isEmpty { return nil }
        return PageText.isMostlyMissing(in: record.content) ? 1 : 0
    }

    /// Picks the PDFs with no text on most of their pages (for a smart folder). Not those that
    /// couldn't be read yet: they may well have text.
    public static let textlessFilter = SQLFilter(condition: "f.textless = 1 AND f.unread = 0", values: [])

    /// Works out which PDFs indexed before the textless column existed have no text on most of
    /// their pages, from the text in the index: no file is opened. A PDF whose text has fewer pages
    /// than the PDF was cut off at a null character (see `withoutNulls`): it's marked as changed, so
    /// the next scan reads it again. `willMark` is called before the first is. Returns how many were
    /// looked at, and how many of them marked.
    @discardableResult
    public func fillInTextless(willMark: () -> Void = {}, shouldStop: () -> Bool = { false }) throws -> (done: Int, cutOff: Int) {
        var done = 0, cutOff = 0
        try writer.execute("UPDATE files SET textless = 0 WHERE textless IS NULL AND lower(path) NOT LIKE '%.pdf'")
        let missing = try writer.query("SELECT id, pages FROM files WHERE textless IS NULL") { (id: $0.int(0), pages: $0.int(1)) }
        for start in stride(from: 0, to: missing.count, by: 100) {
            if shouldStop() { break }
            let values = try missing[start..<min(start + 100, missing.count)].compactMap { file in
                try reader.query("SELECT content FROM fts WHERE rowid = ?", [file.id]) {
                    let content = $0.string(0)
                    return (id: file.id, textless: PageText.isMostlyMissing(in: content) ? 1 : 0,
                            cutOff: PageText.pageCount(of: content) < file.pages)
                }.first
            }
            if cutOff == 0, values.contains(where: \.cutOff) { willMark() }
            try writer.transaction {
                for value in values {
                    try writer.execute("UPDATE files SET textless = ?, modified = modified - ? WHERE id = ?",
                                       [value.textless, value.cutOff ? 0.001 : 0, value.id])
                }
            }
            done += values.count
            cutOff += values.filter(\.cutOff).count
        }
        return (done, cutOff)
    }

    /// For a file already in the index that can't be read now: updates everything but its text,
    /// pages and labels. False if it isn't in the index yet. Call inside a transaction.
    private func keepText(of record: FileRecord, _ reason: UnreadReason) throws -> Bool {
        guard let stored = try writer.query("SELECT id, modified, size FROM files WHERE path = ?", [record.path], makeValue: {
            (id: $0.int(0), modified: $0.double(1), size: $0.int(2))
        }).first else { return false }
        // Read before and unchanged since (its download was removed to save space, and only its
        // tags changed, say): its text is still right.
        let current = stored.modified == record.modified && stored.size == record.size
        try writer.execute("UPDATE files SET kind = ?, size = ?, modified = ?, tags = ?, unread = ? WHERE id = ?",
                           [record.kind, record.size, current ? record.modified : record.modified - 0.001,
                            record.tags.joined(separator: "\n"), current ? 0 : reason.rawValue, stored.id])
        try writer.execute("UPDATE fts SET tags = ? WHERE rowid = ?", [Self.searchedTags(record.tags), stored.id])
        try setComment(record.comment, of: stored.id)
        return true
    }

    /// The files whose text couldn't be read last time (see `UnreadReason`).
    public func unreadPaths() throws -> [String] {
        try writer.query("SELECT path FROM files WHERE unread != 0") { $0.string(0) }
    }

    /// What the index has of a file's text, or nil if the file isn't in it.
    public func textState(ofPath path: String) throws -> TextState? {
        // A scanned PDF's text is only the form feeds between its pages.
        try reader.query("""
            SELECT f.unread, trim(fts.content, char(9, 10, 12, 13, 32)) != '', f.modified, f.textless
            FROM files f JOIN fts ON fts.rowid = f.id WHERE f.path = ?
            """, [path]) {
            TextState(unread: UnreadReason(rawValue: $0.int(0)), hasText: $0.int(1) != 0,
                      mostlyMissing: $0.int(3) != 0, modified: $0.double(2))
        }.first
    }

    /// How a file is told from another when it's moved: name, size and modified time (to the second).
    public static func moveKey(name: String, size: Int64, modified: Double) -> String {
        "\(name.precomposedStringWithCanonicalMapping)|\(size)|\(Int64(modified.rounded()))"
    }

    /// The dates added of these files, by `moveKey`. Asked before they're forgotten, so a file that
    /// turns up elsewhere in the same scan (it was moved) can keep its date added.
    public func addedDates(ofPaths paths: [String]) -> [String: Double] {
        var result: [String: Double] = [:]
        for path in paths {
            let rows = (try? reader.query("SELECT name, size, modified, added FROM files WHERE path = ?", [path]) {
                (Self.moveKey(name: $0.string(0), size: $0.int(1), modified: $0.double(2)), $0.double(3))
            }) ?? []
            for (key, added) in rows where added > 0 { result[key] = added }
        }
        return result
    }

    /// A file was renamed: its entry goes with it, so it stays the same file (same id, text
    /// and date added), and isn't read again. Does nothing if `old` isn't in the index.
    public func move(from old: String, to new: String) throws {
        try writer.transaction {
            // The index may spell accents either way, and SQLite compares bytes.
            let spellings = [old, old.precomposedStringWithCanonicalMapping, old.decomposedStringWithCanonicalMapping]
            var found: Int64?
            for path in spellings where found == nil {
                found = try writer.query("SELECT id FROM files WHERE path = ?", [path]) { $0.int(0) }.first
            }
            guard let id = found else { return }
            // An entry left over at the new path is for a file that's no longer there.
            try writer.execute("DELETE FROM fts WHERE rowid IN (SELECT id FROM files WHERE path = ? AND id != ?)", [new, id])
            try writer.execute("DELETE FROM files WHERE path = ? AND id != ?", [new, id])
            let name = (new as NSString).lastPathComponent
            try writer.execute("UPDATE files SET path = ?, name = ? WHERE id = ?", [new, name, id])
            try writer.execute("UPDATE fts SET name = ?, path = ? WHERE rowid = ?",
                               [name.precomposedStringWithCanonicalMapping, new.precomposedStringWithCanonicalMapping, id])
        }
    }

    /// Removes these files from the index, however their accents are written: a file that's gone
    /// is reported as the program that renamed or deleted it spelled it, not as the index does.
    public func delete(paths: [String]) throws {
        let accented = Set(paths.filter { !Self.isASCII($0) })
        let stored = accented.isEmpty ? [] : try storedPaths { accented.contains($0) }
        try writer.transaction {
            for path in paths.filter(Self.isASCII) + stored {
                try writer.execute("DELETE FROM fts WHERE rowid IN (SELECT id FROM files WHERE path = ?)", [path])
                try writer.execute("DELETE FROM files WHERE path = ?", [path])
            }
        }
    }

    /// Removes every file inside `folder` (at any depth) from the index, however its accents
    /// are written (see `delete(paths:)`).
    public func deleteFiles(inside folder: String) throws {
        let (low, high) = Self.range(inside: folder)
        guard Self.isASCII(folder) else {
            let stored = try storedPaths { $0.hasPrefix(low) }
            if !stored.isEmpty { try delete(paths: stored) }
            return
        }
        try writer.transaction {
            try writer.execute("DELETE FROM fts WHERE rowid IN (SELECT id FROM files WHERE path >= ? AND path < ?)", [low, high])
            try writer.execute("DELETE FROM files WHERE path >= ? AND path < ?", [low, high])
        }
    }

    /// The indexed paths that match, as the index spells them. SQLite compares bytes, but Swift
    /// compares by meaning: "é" matches whether it's one character or an e and an accent.
    private func storedPaths(where matches: (String) -> Bool) throws -> [String] {
        try writer.query("SELECT path FROM files") { $0.string(0) }.filter(matches)
    }

    /// Whether a path can be written in only one way, so SQLite can look it up as it is.
    private static func isASCII(_ path: String) -> Bool { path.utf8.allSatisfy { $0 < 0x80 } }

    /// Empties the whole index (used by "Rebuild Index").
    ///
    /// The tables are dropped and made again rather than emptied with DELETE: FTS5 deletes
    /// row by row, which took close to a minute on a 1.7 GB index, against seconds for this.
    public func deleteAll() throws {
        try writer.transaction {
            try writer.execute("DROP TABLE IF EXISTS fts")
            try writer.execute("DROP TABLE IF EXISTS files")
            try Self.createTables(using: writer)
            ftsHasComment = true
        }
    }

    /// Changes just the tags of one file (quicker than reading the whole file again).
    public func updateTags(path: String, tags: [String]) throws {
        try writer.transaction {
            guard let id = try writer.query("SELECT id FROM files WHERE path = ?", [path], makeValue: { $0.int(0) }).first else { return }
            try writer.execute("UPDATE files SET tags = ? WHERE id = ?", [tags.joined(separator: "\n"), id])
            try writer.execute("UPDATE fts SET tags = ? WHERE rowid = ?", [Self.searchedTags(tags), id])
        }
    }

    /// Changes just the Finder comments of some files.
    public func updateComments(_ changes: [(path: String, comment: String)]) throws {
        try writer.transaction {
            for change in changes {
                guard let id = try writer.query("SELECT id FROM files WHERE path = ?", [change.path],
                                                makeValue: { $0.int(0) }).first else { continue }
                try setComment(change.comment, of: id)
            }
        }
    }

    private func setComment(_ comment: String, of id: Int64) throws {
        try writer.execute("UPDATE files SET comment = ? WHERE id = ?", [comment, id])
        // Before addCommentColumn has run, the comment is kept in `files` and copied over then.
        if ftsHasComment {
            try writer.execute("UPDATE fts SET comment = ? WHERE rowid = ?",
                               [comment.precomposedStringWithCanonicalMapping, id])
        }
    }

    /// What goes in the fts tags column.
    private static func searchedTags(_ tags: [String]) -> String {
        tags.joined(separator: " ").precomposedStringWithCanonicalMapping
    }

    /// Files indexed before the "added" and "pages" columns existed (see createTables).
    public func filesMissingNewColumns() throws -> [(id: Int64, path: String)] {
        try writer.query("SELECT id, path FROM files WHERE pages = -1") { ($0.int(0), $0.string(1)) }
    }

    public func setAddedAndPages(_ values: [(id: Int64, added: Double, pages: Int)]) throws {
        try writer.transaction {
            for value in values {
                try writer.execute("UPDATE files SET added = ?, pages = ? WHERE id = ?", [value.added, value.pages, value.id])
            }
        }
    }

    /// PDFs whose page labels aren't known yet. Every other file gets "" (no labels) first.
    public func filesMissingLabels() throws -> [(id: Int64, path: String)] {
        try writer.execute("UPDATE files SET labels = '' WHERE labels IS NULL AND lower(path) NOT LIKE '%.pdf'")
        return try writer.query("SELECT id, path FROM files WHERE labels IS NULL") { ($0.int(0), $0.string(1)) }
    }

    public func setLabels(_ values: [(id: Int64, labels: String)]) throws {
        try writer.transaction {
            for value in values {
                try writer.execute("UPDATE files SET labels = ? WHERE id = ?", [value.labels, value.id])
            }
        }
    }

    /// Forgets every file with this extension, so the next scan reads them again
    /// (used when the app learns to read a new kind of file).
    public func deleteFiles(withExtension ext: String) throws {
        let pattern = "%." + ext.lowercased()
        try writer.transaction {
            try writer.execute("DELETE FROM fts WHERE rowid IN (SELECT id FROM files WHERE lower(path) LIKE ?)", [pattern])
            try writer.execute("DELETE FROM files WHERE lower(path) LIKE ?", [pattern])
        }
    }

    /// Makes every file with this extension look changed, so the next scan reads it again
    /// while the old text stays searchable until then. (The date shifts by a millisecond, as
    /// for PDFs only partly read: see Indexer.index.)
    public func markChanged(withExtension ext: String) throws {
        try writer.execute("UPDATE files SET modified = modified - 0.001 WHERE lower(path) LIKE ?", ["%." + ext.lowercased()])
    }

    /// Path → stamp for every indexed file inside `folder` (or all files if nil).
    public func stamps(inside folder: String?) throws -> [String: FileStamp] {
        var sql = "SELECT path, modified, size, tags, comment FROM files"
        var arguments: [Any?] = []
        if let folder {
            let (low, high) = Self.range(inside: folder)
            sql += " WHERE path >= ? AND path < ?"
            arguments = [low, high]
        }
        let rows = try writer.query(sql, arguments) { row in
            (row.string(0), FileStamp(modified: row.double(1), size: row.int(2), tags: row.string(3), comment: row.string(4)))
        }
        return Dictionary(rows, uniquingKeysWith: { first, _ in first })
    }

    /// The stamp of one indexed file, or nil if it isn't in the index.
    public func stamp(for path: String) throws -> FileStamp? {
        try writer.query("SELECT modified, size, tags, comment FROM files WHERE path = ?", [path]) { row in
            FileStamp(modified: row.double(0), size: row.int(1), tags: row.string(2), comment: row.string(3))
        }.first
    }

    // MARK: - Compacting

    /// How big the index file is, and how much of it is empty: space left by files that were
    /// removed or read again, which SQLite keeps for later instead of giving back to the disk.
    public struct SpaceUsage: Equatable, Sendable {
        public var fileBytes: Int64
        public var freeBytes: Int64
        public var usedBytes: Int64 { fileBytes - freeBytes }
        /// The empty part, from 0 to 1.
        public var freeShare: Double { fileBytes > 0 ? Double(freeBytes) / Double(fileBytes) : 0 }

        public init(fileBytes: Int64, freeBytes: Int64) {
            self.fileBytes = fileBytes
            self.freeBytes = freeBytes
        }
    }

    public func spaceUsage() throws -> SpaceUsage {
        func number(_ pragma: String) throws -> Int64 {
            try reader.query("PRAGMA \(pragma)") { $0.int(0) }.first ?? 0
        }
        let pageSize = try number("page_size")
        return SpaceUsage(fileBytes: try number("page_count") * pageSize,
                          freeBytes: try number("freelist_count") * pageSize)
    }

    /// Gives the empty space back to the disk. First FTS5's "optimize" merges the text index's
    /// many small pieces (one or more per save) into one, dropping the entries of removed and
    /// re-read files that FTS5 still keeps: searches get faster and more pages come free. Then
    /// SQLite's VACUUM copies what's used into a new, tight file: about 30 seconds for a 1.5 GB
    /// index. Searching goes on meanwhile (it reads the old copy); saving waits until it's done.
    /// Needs free disk space of about twice the used size while it runs (a temporary copy, and
    /// the -wal file).
    @discardableResult
    public func compact() throws -> (before: SpaceUsage, after: SpaceUsage) {
        let before = try spaceUsage()
        try writer.execute("INSERT INTO fts(fts) VALUES('optimize')")
        try writer.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        try writer.execute("VACUUM")
        // VACUUM wrote the new copy into the -wal file: move it into the index, and empty the
        // -wal file, so the disk space really comes back now.
        try writer.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        return (before, try spaceUsage())
    }

    /// How many pieces FTS5's text index is in (for the tests: compacting merges them into one).
    func ftsSegmentCount() throws -> Int {
        try writer.query("SELECT count(DISTINCT segid) FROM fts_idx") { $0.int(0) }.first.map(Int.init) ?? 0
    }

    // MARK: - Reading (used by the window and trouve-search)

    /// Every indexed file inside any of `folders` (or every file if nil), unsorted.
    /// A file inside two of the folders (one inside the other) is listed once.
    /// `filter` narrows the list further (a smart folder's rules; see SmartFolders.swift).
    public func listFiles(inside folders: [String]?, filter: SQLFilter? = nil) throws -> [FileItem] {
        var sql = "SELECT \(Self.itemColumns) FROM files f WHERE 1"
        var arguments: [Any?] = []
        if let (condition, values) = Self.pathCondition(column: "f.path", folders: folders) {
            sql += " AND " + condition
            arguments += values
        }
        if let filter {
            sql += " AND (\(filter.condition))"
            arguments += filter.values
        }
        return try reader.query(sql, arguments, makeValue: Self.item(from:))
    }

    /// How many indexed files match `filter` (for the numbers next to smart folders).
    public func count(filter: SQLFilter) throws -> Int {
        let sql = "SELECT count(*) FROM files f WHERE \(filter.condition)"
        return Int(try reader.query(sql, filter.values) { $0.int(0) }.first ?? 0)
    }

    /// Every kind of file in the index ("PDF document", "EPUB book", …), sorted.
    public func allKinds() throws -> [String] {
        try reader.query("SELECT DISTINCT kind FROM files ORDER BY kind COLLATE NOCASE") { $0.string(0) }
    }

    /// Runs a full-text search (see QueryParser). Results come back best match first.
    /// A search with only `exclude` (like `-draft`) lists every file that doesn't match it,
    /// newest first. No excerpts here: see `excerpts(for:terms:)`.
    public func search(_ query: QueryParser.Query, inside folders: [String]?, filter: SQLFilter? = nil, limit: Int = 2000) throws -> [FileItem] {
        try run(query, inside: folders, filter: filter, limit: limit, columns: Self.itemColumns, makeValue: Self.item(from:))
    }

    /// Searches for what was typed in the search box, the way QueryParser describes, with
    /// type:, after: and before: as extra conditions (along with `filter`, if any).
    /// With only those (e.g. `type:pdf`), every matching file is listed (however many), newest first.
    /// Nothing to search for gives no files. Throws `QueryParser.Problem` for searches that make no sense.
    public func search(typed text: String, inside folders: [String]?, filter: SQLFilter? = nil, limit: Int = 2000) throws -> [FileItem] {
        let (filters, rest) = try QueryParser.filters(from: text)
        if filters.wantsFolders { return [] }
        let both = SQLFilter.all([filter, Self.sqlFilter(filters)].compactMap { $0 })
        if let query = try QueryParser.query(from: rest) {
            return try search(query, inside: folders, filter: both, limit: limit)
        }
        guard !filters.isEmpty else { return [] }
        return try run(nil, inside: folders, filter: both, limit: nil, columns: Self.itemColumns, makeValue: Self.item(from:))
    }

    /// The most files the app lists for a word search. It asks for one more, to know whether
    /// there were others (see `cutToListLimit`).
    public static let listLimit = 2000

    /// Cuts the results of a search for `text`, asked for with a limit of `listLimit + 1`, to
    /// `listLimit`. True if there were more. Searches with only type:, after: or before: have no
    /// limit, so they're left alone.
    public static func cutToListLimit(_ items: inout [FileItem], typed text: String, limit: Int = listLimit) -> Bool {
        guard items.count > limit, let rest = try? QueryParser.filters(from: text).rest,
              (try? QueryParser.query(from: rest)) != nil else { return false }
        items.removeSubrange(limit...)
        return true
    }

    /// The same search as `search(typed:inside:filter:limit:)`, with each file's relevance
    /// score (bm25: lower is better; nil when there was only type:, after: or before: to match),
    /// for putting several databases' results in one list (see CrossSearch).
    public func scoredSearch(typed text: String, limit: Int = 2000) throws -> [(item: FileItem, score: Double?)] {
        let (filters, rest) = try QueryParser.filters(from: text)
        if filters.wantsFolders { return [] }
        let filter = Self.sqlFilter(filters)
        if let query = try QueryParser.query(from: rest) {
            let score = query.match != nil ? "bm25(fts, 10.0, 2.0, 5.0, 1.0, 5.0)" : "NULL"
            return try run(query, inside: nil, filter: filter, limit: limit, columns: "\(Self.itemColumns), \(score)") { row in
                (Self.item(from: row), row.isNull(9) ? nil : row.double(9))
            }
        }
        guard !filters.isEmpty else { return [] }
        return try run(nil, inside: nil, filter: filter, limit: nil, columns: "\(Self.itemColumns), NULL") { row in
            (Self.item(from: row), nil)
        }
    }

    /// The search trouve-search runs: the same as `search(_:inside:filter:limit:)`, but each
    /// result with what trouve-search prints. `query` nil lists the files that match `filters`.
    public func hits(for query: QueryParser.Query?, filters: QueryParser.Filters, inside folders: [String]?, limit: Int) throws -> [SearchHit] {
        try scoredHits(for: query, filters: filters, inside: folders, limit: limit).map(\.item)
    }

    /// `hits(for:filters:inside:limit:)` with each file's relevance score (bm25: lower is
    /// better; nil when there are no words to match), for merging several databases' results.
    public func scoredHits(for query: QueryParser.Query?, filters: QueryParser.Filters, inside folders: [String]?,
                           limit: Int) throws -> [(item: SearchHit, score: Double?)] {
        let score = query?.match != nil ? "bm25(fts, 10.0, 2.0, 5.0, 1.0, 5.0)" : "NULL"
        let columns = "f.id, f.path, f.kind, f.pages, \(labelsColumn), f.modified, \(score)"
        return try run(query, inside: folders, filter: Self.sqlFilter(filters), limit: limit, columns: columns) { row in
            var hit = SearchHit(id: row.int(0), path: row.string(1), kind: row.string(2), pages: row.int(3),
                                labels: row.isNull(4) ? nil : row.string(4))
            hit.modified = row.double(5)
            return (hit, row.isNull(6) ? nil : row.double(6))
        }
    }

    /// One file, if it's inside `folders`.
    public func hit(id: Int64, inside folders: [String]) throws -> SearchHit? {
        guard let (condition, values) = Self.pathCondition(column: "f.path", folders: folders) else { return nil }
        return try reader.query("SELECT f.path, f.kind, f.pages, \(labelsColumn) FROM files f WHERE f.id = ? AND \(condition)",
                                [id] + values) { row in
            SearchHit(id: id, path: row.string(0), kind: row.string(1), pages: row.int(2),
                      labels: row.isNull(3) ? nil : row.string(3))
        }.first
    }

    /// The indexed text of one file ("" if there is none).
    public func content(of id: Int64) throws -> String {
        try reader.query("SELECT content FROM fts WHERE rowid = ?", [id]) { $0.string(0) }.first ?? ""
    }

    /// The indexed text of the file at `path` ("" if it isn't indexed or has no text).
    public func content(ofPath path: String) throws -> String {
        try reader.query("SELECT fts.content FROM files JOIN fts ON fts.rowid = files.id WHERE files.path = ?",
                         [path]) { $0.string(0) }.first ?? ""
    }

    /// The one search behind every other: files matching `query` (all files if nil), inside
    /// `folders`, matching `filter`. Best match first when there's text to match, else newest first.
    private func run<T>(_ query: QueryParser.Query?, inside folders: [String]?, filter: SQLFilter?, limit: Int?,
                        columns: String, makeValue: (SQLiteConnection.Row) -> T) throws -> [T] {
        var sql: String
        var arguments: [Any?] = []
        if let match = query?.match {
            sql = "SELECT \(columns) FROM fts JOIN files f ON f.id = fts.rowid WHERE fts MATCH ?"
            arguments.append(match)
        } else {
            sql = "SELECT \(columns) FROM files f WHERE 1"
        }
        if let exclude = query?.exclude {
            sql += " AND f.id NOT IN (SELECT rowid FROM fts WHERE fts MATCH ?)"
            arguments.append(exclude)
        }
        if let (condition, values) = Self.pathCondition(column: "f.path", folders: folders) {
            sql += " AND " + condition
            arguments += values
        }
        if let filter {
            sql += " AND (\(filter.condition))"
            arguments += filter.values
        }
        // bm25(): relevance score; the weights make a match in the name count most,
        //         then tags and Finder comments, then the path, then the text.
        sql += query?.match != nil ? " ORDER BY bm25(fts, 10.0, 2.0, 5.0, 1.0, 5.0)" : " ORDER BY f.modified DESC"
        if let limit { sql += " LIMIT \(limit)" }
        return try reader.query(sql, arguments, makeValue: makeValue)
    }

    /// type:, after: and before: as a filter (nil when there are none).
    private static func sqlFilter(_ filters: QueryParser.Filters) -> SQLFilter? {
        filters.condition.map { SQLFilter(condition: $0, values: filters.values.map { Optional($0) }) }
    }

    /// A short piece of text around the first place each file's text contains one of `terms`
    /// (at most 300 characters, starting about 110 before the match), and whether it was cut
    /// at the start. Only call it for the few results on screen: it reads each file's text up
    /// to its first match. The app highlights the terms in it (see IndexDatabase+Snippets.swift).
    public func excerpts(for ids: [Int64], terms: [String]) -> [Int64: (text: String, cutAtStart: Bool)] {
        guard !terms.isEmpty else { return [:] }
        // The text is searched as typed, lower case, Capitalised and UPPER CASE (SQLite's instr()
        // is exact, and fast); the first that occurs wins.
        var variants: [String] = []
        for term in terms.prefix(3) {
            let term = term.precomposedStringWithCanonicalMapping
            for variant in [term, term.lowercased(), term.capitalized, term.uppercased()] where !variants.contains(variant) {
                variants.append(variant)
            }
        }
        let position = "coalesce(" + variants.map { _ in "nullif(instr(content, ?), 0)" }.joined(separator: ", ") + ")"
        let sql = """
            SELECT substr(content, max(1, p - 110), 300), p > 110
            FROM (SELECT content, \(position) AS p FROM fts WHERE rowid = ?) WHERE p IS NOT NULL
            """
        var result: [Int64: (text: String, cutAtStart: Bool)] = [:]
        for id in ids {
            let rows = (try? reader.query(sql, variants + [id]) { ($0.string(0), $0.int(1) != 0) }) ?? []
            if let (text, cutAtStart) = rows.first { result[id] = (text, cutAtStart) }
        }
        return result
    }

    /// How many times the words of the search `text` occur in the text of each file in `ids`
    /// (names, tags and comments aren't counted). A "phrase" counts where its words follow each
    /// other. Reads FTS5's stored word positions (through an fts5vocab table), not the text itself,
    /// so big files cost no more than small ones. Files with no hits are left out.
    ///
    /// A common word in a big index takes seconds, so this has its own connection: searches go
    /// on meanwhile. It gives up, with no counts, soon after `shouldStop` returns true.
    public func hitCounts(for ids: Set<Int64>, typed text: String, shouldStop: () -> Bool = { false }) -> [Int64: Int] {
        let nearGroups = QueryParser.nearGroups(from: text)
        let nearTerms = Set(nearGroups.flatMap(\.terms))
        // The words of NEAR groups are counted only where they're close.
        let terms = QueryParser.countedTerms(from: text).filter {
            !nearTerms.contains(NearSpots.fold($0.words.joined(separator: " ")))
        }
        guard !ids.isEmpty, !(terms.isEmpty && nearGroups.isEmpty) else { return [:] }
        do {
            let connection = try counterConnection()
            var counts: [Int64: Int] = [:]
            for term in terms {
                // One word: just count its rows per file (no positions needed).
                if term.words.count == 1 {
                    let token = term.words[0].lowercased().folding(options: .diacriticInsensitive, locale: nil)
                    let condition = term.prefix ? "term >= ? AND term < ?" : "term = ?"
                    let arguments: [Any?] = term.prefix ? [token, token + "\u{10FFFF}"] : [token]
                    try forEachPosition("SELECT doc FROM temp.fts_positions WHERE col = 'content' AND \(condition)", arguments,
                                        on: connection, shouldStop) { row in
                        let file = row.int(0)
                        if ids.contains(file) { counts[file, default: 0] += 1 }
                    }
                    continue
                }
                for (file, starts) in try phraseStarts(of: term.words, prefix: term.prefix, in: ids, on: connection, shouldStop) {
                    counts[file, default: 0] += starts.count
                }
            }
            // NEAR groups count their places (as the excerpt shows them), not each word.
            for group in nearGroups {
                var lists: [[Int64: [NearSpots.Occurrence]]] = []
                for phrase in group.phrases {
                    let starts = try phraseStarts(of: phrase.words, prefix: phrase.prefix, in: ids, on: connection, shouldStop)
                    lists.append(starts.mapValues { $0.sorted().map { NearSpots.Occurrence(start: Int($0), end: Int($0) + phrase.words.count) } })
                }
                guard let first = lists.first else { continue }
                for file in first.keys {
                    let perPhrase = lists.map { $0[file] ?? [] }
                    let found = NearSpots.places(of: group, in: perPhrase, limit: Int.max).count
                    if found > 0 { counts[file, default: 0] += found }
                }
            }
            return counts
        } catch {
            return [:]
        }
    }

    /// Reads rows of word positions, checking now and then whether to stop (then it throws
    /// `CancellationError`).
    private func forEachPosition(_ sql: String, _ arguments: [Any?], on connection: SQLiteConnection,
                                 _ shouldStop: () -> Bool, _ use: (SQLiteConnection.Row) -> Void) throws {
        var seen = 0
        try connection.forEach(sql, arguments) { row in
            if seen % 4096 == 0, shouldStop() || counterLock.withLock({ isClosed }) { throw CancellationError() }
            seen += 1
            use(row)
            return true
        }
    }

    /// Where (word number) a phrase starts in each of the files `ids`, from FTS5's word
    /// positions. The last word matches as a prefix if `prefix`.
    private func phraseStarts(of words: [String], prefix: Bool, in ids: Set<Int64>, on connection: SQLiteConnection,
                              _ shouldStop: () -> Bool) throws -> [Int64: [Int64]] {
        var positions: [[Int64: Set<Int64>]] = []
        for (index, word) in words.enumerated() {
            // As the index stores words: lower case, without accents.
            let token = word.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            var sql = "SELECT doc, offset FROM temp.fts_positions WHERE col = 'content' AND "
            let arguments: [Any?]
            if prefix && index == words.count - 1 {
                sql += "term >= ? AND term < ?"
                arguments = [token, token + "\u{10FFFF}"]
            } else {
                sql += "term = ?"
                arguments = [token]
            }
            var byFile: [Int64: Set<Int64>] = [:]
            try forEachPosition(sql, arguments, on: connection, shouldStop) { row in
                let file = row.int(0)
                if ids.contains(file) { byFile[file, default: []].insert(row.int(1)) }
            }
            positions.append(byFile)
        }
        var result: [Int64: [Int64]] = [:]
        guard let first = positions.first else { return result }
        for (file, starts) in first {
            let found = starts.filter { start in
                positions.indices.dropFirst().allSatisfy { positions[$0][file]?.contains(start + Int64($0)) == true }
            }
            if !found.isEmpty { result[file] = Array(found) }
        }
        return result
    }

    /// Every tag used by any indexed file, sorted alphabetically.
    public func allTags() throws -> [String] {
        let rows = try reader.query("SELECT DISTINCT tags FROM files WHERE tags != ''") { $0.string(0) }
        let tags = Set(rows.flatMap { $0.components(separatedBy: "\n") }).filter { !$0.isEmpty }
        return tags.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    // MARK: - Helpers

    /// The columns `item(from:)` reads, in order.
    private static let itemColumns = "f.id, f.path, f.name, f.kind, f.size, f.modified, f.tags, f.added, f.pages"

    private static func item(from row: SQLiteConnection.Row) -> FileItem {
        let tags = row.string(6)
        return FileItem(id: row.int(0),
                        path: row.string(1),
                        name: row.string(2),
                        kind: row.string(3),
                        size: row.int(4),
                        modified: Date(timeIntervalSince1970: row.double(5)),
                        added: Date(timeIntervalSince1970: row.double(7)),
                        pages: Int(row.int(8)),
                        tags: tags.isEmpty ? [] : tags.components(separatedBy: "\n"),
                        snippet: nil)
    }

    /// SQL that matches paths inside any of the folders, e.g.
    /// "((path >= ? AND path < ?) OR (path >= ? AND path < ?))". Nil means "no limit".
    public static func pathCondition(column: String, folders: [String]?) -> (String, [Any?])? {
        guard let folders, !folders.isEmpty else { return nil }
        var parts: [String] = []
        var values: [Any?] = []
        for folder in folders {
            let (low, high) = range(inside: folder)
            parts.append("(\(column) >= ? AND \(column) < ?)")
            values += [low, high]
        }
        return ("(" + parts.joined(separator: " OR ") + ")", values)
    }

    /// Every path inside "/a/b" sorts between "/a/b/" and "/a/b0", because "0" comes
    /// right after "/" in the character table. This lets SQLite use its fast path index.
    private static func range(inside folder: String) -> (String, String) {
        var folder = folder
        while folder.count > 1 && folder.hasSuffix("/") { folder.removeLast() }
        return (folder + "/", folder + "0")
    }
}
