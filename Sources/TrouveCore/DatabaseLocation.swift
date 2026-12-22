import Foundation

/// Where one Trouvé database lives: a folder named "<Name>.trouvedb" in
/// ~/Library/Application Support/Trouve/Databases/, holding the search index
/// (index.sqlite and its -wal and -shm side files) and the database's settings
/// (settings.json: watched folders, smart folders, saved searches…).
public struct DatabaseLocation: Equatable, Sendable {
    public static let fileExtension = "trouvedb"
    /// The database made from the index and settings Trouvé had before it had databases.
    public static let defaultName = "Default"

    /// The ".trouvedb" folder.
    public let url: URL

    /// Two locations are the same database when they name the same folder
    /// (however the path is spelled: "/var" and "/private/var", a trailing slash…).
    public static func == (a: DatabaseLocation, b: DatabaseLocation) -> Bool {
        a.url.resolvingSymlinksInPath().standardizedFileURL.path
            == b.url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    public init(url: URL) {
        self.url = url
    }

    /// The database called `name` inside `databasesFolder`.
    public init(name: String, in databasesFolder: URL = DatabaseLocation.databasesFolder) {
        let current = databasesFolder.appendingPathComponent("\(name).\(Self.fileExtension)", isDirectory: true)
        // trouve-search can be reading Trouver's folder, where databases have the old extension.
        let old = databasesFolder.appendingPathComponent("\(name).\(RenameMigration.oldDatabaseExtension)",
                                                         isDirectory: true)
        let manager = FileManager.default
        url = !manager.fileExists(atPath: current.path) && manager.fileExists(atPath: old.path) ? old : current
    }

    /// Its folder's name ("Default"), which never changes: Trouvé knows the database by it.
    /// The name you see can differ (see `DatabaseLibrary.displayName(of:)`).
    public var name: String { url.deletingPathExtension().lastPathComponent }
    public var indexURL: URL { url.appendingPathComponent("index.sqlite") }
    public var settingsURL: URL { url.appendingPathComponent("settings.json") }
    /// Files being read by the indexer right now (see Indexer.guarded).
    public var readingNowURL: URL { url.appendingPathComponent("reading-now.txt") }

    /// ~/Library/Application Support/Trouve/Databases
    public static var databasesFolder: URL {
        IndexDatabase.folderURL.appendingPathComponent("Databases", isDirectory: true)
    }

    /// The Default database.
    public static var standard: DatabaseLocation { DatabaseLocation(name: defaultName) }

    /// The index trouve-search reads: the Default database's, or the index from before
    /// databases if Trouvé hasn't moved it yet.
    /// (Unlike `IndexDatabase.folderURL`, this never moves anything.)
    public static func indexForSearch(supportFolder: URL = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Trouve", isDirectory: true)) -> URL {
        let moved = DatabaseLocation(name: defaultName, in: supportFolder.appendingPathComponent("Databases"))
        if FileManager.default.fileExists(atPath: moved.indexURL.path) { return moved.indexURL }
        return supportFolder.appendingPathComponent("index.sqlite")
    }
}

/// Moves the index and settings from before databases into the Default database, once.
///
/// It can be interrupted at any point and run again: each step checks whether it's done.
/// 1. The Default database's folder is made.
/// 2. settings.json is written (atomically) from the old settings, unless it exists.
/// 3. The old index files are moved in, side files first and index.sqlite last, unless the
///    database already has an index. Moving keeps everything indexed, so nothing is read again.
/// Nothing is ever deleted, and an index is never moved over another one.
public enum DatabaseMigration {
    public enum Outcome: Equatable {
        /// Already done before (or nothing to do).
        case nothingToDo
        /// The Default database was made (or finished) just now.
        case migrated
    }

    /// The index files from before databases, in the order they're moved.
    static let indexFiles = ["index.sqlite-wal", "index.sqlite-shm", "index.sqlite"]

    /// - Parameters:
    ///   - supportFolder: ~/Library/Application Support/Trouve
    ///   - oldSettings: the settings.json to write, made from the old settings. Only called
    ///     when settings.json doesn't exist yet.
    @discardableResult
    public static func run(supportFolder: URL = IndexDatabase.folderURL,
                           oldSettings: () throws -> Data) throws -> Outcome {
        let manager = FileManager.default
        let location = DatabaseLocation(name: DatabaseLocation.defaultName,
                                        in: supportFolder.appendingPathComponent("Databases", isDirectory: true))
        let oldIndex = supportFolder.appendingPathComponent("index.sqlite")
        let needsSettings = !manager.fileExists(atPath: location.settingsURL.path)
        let needsIndex = manager.fileExists(atPath: oldIndex.path)
            && !manager.fileExists(atPath: location.indexURL.path)
        guard needsSettings || needsIndex else { return .nothingToDo }

        try manager.createDirectory(at: location.url, withIntermediateDirectories: true)
        if needsSettings {
            try oldSettings().write(to: location.settingsURL, options: .atomic)
        }
        if needsIndex {
            for name in indexFiles + ["reading-now.txt"] {
                let from = supportFolder.appendingPathComponent(name)
                let to = location.url.appendingPathComponent(name)
                guard manager.fileExists(atPath: from.path), !manager.fileExists(atPath: to.path) else { continue }
                try manager.moveItem(at: from, to: to)
            }
        }
        return .migrated
    }
}
