import AppKit
import os
import TrouveCore

/// The settings that belong to one database, kept in its settings.json.
/// (Settings shared by all databases, like shortcuts, stay in UserDefaults: see AppPreferences.)
struct DatabaseSettings: Codable, Equatable {
    /// The name you see, if it isn't the folder's name (see DatabaseLibrary).
    var displayName: String?
    var watchedFolders: [WatchedFolder] = []
    var excludedFolders: [String] = []
    /// Whether this database shows BookOrbit and its ebooks (Settings ▸ BookOrbit).
    var showBookOrbit = true
    var smartFolders: [SmartFolder] = []
    /// The order of the Smart Folders rows, as `SmartEntry.key`s.
    var smartFolderOrder: [String] = []
    var savedSearches: [SavedSearch] = []
    /// The sidebar sections' order, comma-separated (see SidebarSection).
    var sidebarSectionOrder = ""
    var tagSectionExpanded = true
    /// What "recently" means for Recently Added and Recently Modified.
    var recentDays = 30
    /// Unfolded folders in the sidebar's tree.
    var expandedFolders: [String] = []
    /// The folders selected in the sidebar last time.
    var sidebarSelectionPaths: [String] = []
    /// Files that crashed or froze Trouvé (see Indexer.guarded).
    var filesNotRead: [String] = []
    var filesSuspected: [String] = []
    /// One-time catch-ups that have been done for this index.
    var epubTextIndexed = false
    var pdfPageBreaks = false
    /// Where the index last stood in macOS's history of file changes (see FolderWatcher.swift).
    var eventCheckpoint: EventCheckpoint?
    /// The watched folders were lost with a settings.json that couldn't be read: until you add
    /// folders again, the index keeps its files (see Indexer.scan).
    var foldersLost = false

    init() {}

    /// Missing keys keep their defaults, so a settings.json from an older Trouvé still loads.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = DatabaseSettings()
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName)
        watchedFolders = try c.decodeIfPresent([WatchedFolder].self, forKey: .watchedFolders) ?? d.watchedFolders
        excludedFolders = try c.decodeIfPresent([String].self, forKey: .excludedFolders) ?? d.excludedFolders
        showBookOrbit = try c.decodeIfPresent(Bool.self, forKey: .showBookOrbit) ?? d.showBookOrbit
        smartFolders = try c.decodeIfPresent([SmartFolder].self, forKey: .smartFolders) ?? d.smartFolders
        smartFolderOrder = try c.decodeIfPresent([String].self, forKey: .smartFolderOrder) ?? d.smartFolderOrder
        savedSearches = try c.decodeIfPresent([SavedSearch].self, forKey: .savedSearches) ?? d.savedSearches
        sidebarSectionOrder = try c.decodeIfPresent(String.self, forKey: .sidebarSectionOrder) ?? d.sidebarSectionOrder
        tagSectionExpanded = try c.decodeIfPresent(Bool.self, forKey: .tagSectionExpanded) ?? d.tagSectionExpanded
        recentDays = try c.decodeIfPresent(Int.self, forKey: .recentDays) ?? d.recentDays
        expandedFolders = try c.decodeIfPresent([String].self, forKey: .expandedFolders) ?? d.expandedFolders
        sidebarSelectionPaths = try c.decodeIfPresent([String].self, forKey: .sidebarSelectionPaths) ?? d.sidebarSelectionPaths
        filesNotRead = try c.decodeIfPresent([String].self, forKey: .filesNotRead) ?? d.filesNotRead
        filesSuspected = try c.decodeIfPresent([String].self, forKey: .filesSuspected) ?? d.filesSuspected
        epubTextIndexed = try c.decodeIfPresent(Bool.self, forKey: .epubTextIndexed) ?? d.epubTextIndexed
        pdfPageBreaks = try c.decodeIfPresent(Bool.self, forKey: .pdfPageBreaks) ?? d.pdfPageBreaks
        eventCheckpoint = try c.decodeIfPresent(EventCheckpoint.self, forKey: .eventCheckpoint)
        foldersLost = try c.decodeIfPresent(Bool.self, forKey: .foldersLost) ?? d.foldersLost
    }

    /// The settings Trouvé kept in UserDefaults before it had databases (used once, to make
    /// the Default database). The old keys are left where they are.
    static func fromUserDefaults(_ defaults: UserDefaults = .standard) -> DatabaseSettings {
        var s = DatabaseSettings()
        func decoded<T: Decodable>(_ key: String, as type: T.Type) -> T? {
            defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
        }
        s.watchedFolders = decoded(DefaultsKey.watchedFolders, as: [WatchedFolder].self) ?? []
        s.excludedFolders = defaults.stringArray(forKey: DefaultsKey.excludedFolders) ?? []
        s.smartFolders = decoded(DefaultsKey.smartFolders, as: [SmartFolder].self) ?? []
        s.smartFolderOrder = defaults.stringArray(forKey: DefaultsKey.smartFolderOrder) ?? []
        s.savedSearches = decoded(DefaultsKey.savedSearches, as: [SavedSearch].self) ?? []
        s.sidebarSectionOrder = defaults.string(forKey: DefaultsKey.sidebarSectionOrder) ?? ""
        s.tagSectionExpanded = defaults.object(forKey: DefaultsKey.tagSectionExpanded) as? Bool ?? true
        s.recentDays = defaults.object(forKey: DefaultsKey.recentDays) as? Int ?? 30
        s.expandedFolders = defaults.stringArray(forKey: DefaultsKey.expandedFolders) ?? []
        s.sidebarSelectionPaths = defaults.stringArray(forKey: DefaultsKey.sidebarSelectionPaths) ?? []
        s.filesNotRead = defaults.stringArray(forKey: DefaultsKey.filesNotRead) ?? []
        s.filesSuspected = defaults.stringArray(forKey: DefaultsKey.filesSuspected) ?? []
        s.epubTextIndexed = defaults.bool(forKey: DefaultsKey.epubTextIndexed)
        s.pdfPageBreaks = defaults.bool(forKey: DefaultsKey.pdfPageBreaks)
        return s
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}

/// Reads and writes a database's settings.json. Safe to use from any thread (the indexer
/// saves the files it couldn't read from its own queue): the settings are behind a lock,
/// and every change is written to disk at once, atomically.
final class DatabaseSettingsStore: Sendable {
    let url: URL
    /// Where a settings.json that couldn't be read is now (see `KeptFile`), to tell you about it.
    let setAside: URL?
    private let state: OSAllocatedUnfairLock<DatabaseSettings>
    private static let log = Logger(subsystem: "local.trouve.app", category: "settings")

    /// Loads settings.json (defaults if it's missing). One that can't be read is set aside, and
    /// the index is kept as it is.
    init(url: URL) {
        self.url = url
        var aside: URL?
        var settings = KeptFile.load(url, setAside: { file, error in
            Self.log.error("Couldn't read \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            aside = file
        }) { try JSONDecoder().decode(DatabaseSettings.self, from: $0) } ?? DatabaseSettings()
        if aside != nil {
            settings.foldersLost = true
            // The index has had these: doing them again would forget or re-read its files.
            settings.epubTextIndexed = true
            settings.pdfPageBreaks = true
            Self.write(settings, to: url)   // now, so that the next launch knows too
        }
        setAside = aside
        state = OSAllocatedUnfairLock(initialState: settings)
    }

    var current: DatabaseSettings { state.withLock { $0 } }

    func read<T: Sendable>(_ value: @Sendable (DatabaseSettings) -> T) -> T {
        state.withLock { value($0) }
    }

    /// Changes the settings and saves them (only if something changed).
    func update(_ change: @Sendable (inout DatabaseSettings) -> Void) {
        state.withLock { settings in
            var changed = settings
            change(&changed)
            guard changed != settings else { return }
            settings = changed
            Self.write(changed, to: url)
        }
    }

    private static func write(_ settings: DatabaseSettings, to url: URL) {
        do {
            try settings.encoded().write(to: url, options: .atomic)
        } catch {
            log.error("Couldn't save \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// Tells you that one of Trouvé's own files couldn't be read and was set aside (see `KeptFile`):
/// `what` it is, and what that `means` for you.
@MainActor
func tellSetAside(_ file: URL, what: String, means: String) {
    // From the run loop, once the app has launched: a modal alert inside other main-actor work
    // would hold that up until it's closed.
    RunLoop.main.perform {
        MainActor.assumeIsolated {
            let alert = NSAlert()
            alert.messageText = "Trouvé couldn’t read \(what)"
            alert.informativeText = "The file is damaged, or was made by a newer version of Trouvé. "
                + "It’s kept as “\(file.lastPathComponent)”.\n\n\(means)"
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Show in Finder")
            NSApp.activate()
            if alert.runModal() == .alertSecondButtonReturn {
                NSWorkspace.shared.activateFileViewerSelecting([file])
            }
        }
    }
}
