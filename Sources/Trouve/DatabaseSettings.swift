import Foundation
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
    private let state: OSAllocatedUnfairLock<DatabaseSettings>
    private static let log = Logger(subsystem: "local.trouve.app", category: "settings")

    /// Loads settings.json (defaults if it's missing or unreadable).
    init(url: URL) {
        self.url = url
        var settings = DatabaseSettings()
        if let data = try? Data(contentsOf: url) {
            do {
                settings = try JSONDecoder().decode(DatabaseSettings.self, from: data)
            } catch {
                Self.log.error("Couldn't read \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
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
            do {
                try changed.encoded().write(to: url, options: .atomic)
            } catch {
                Self.log.error("Couldn't save \(self.url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
