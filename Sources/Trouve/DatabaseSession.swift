import AppKit
import Observation
import os
import TrouveCore

/// One item in the sidebar.
enum SidebarItem: Hashable {
    case allFiles
    case folder(String)   // the folder's path
    // Smart folders (see SmartFolders.swift):
    case recentlyAdded
    case recentlyModified
    case tag(String)      // every file with this Finder tag
    case smart(UUID)      // one of your own smart folders
    case bookOrbit(BookOrbitList.ID)   // a library, smart scope or collection on your BookOrbit server
}

/// Something that changed in a database, which windows showing it may need to act on.
enum SessionEvent {
    /// Files were indexed, changed or removed: reload the list after this many seconds.
    case indexChanged(reloadAfter: TimeInterval)
    /// The folder tree was rebuilt (folded, unfolded, changed on disk, folders added or removed).
    case treeChanged
    /// A watched folder was removed or renamed: deselect folders that are no longer inside a watched one.
    case folderRemoved
    /// Smart folders were added, changed or deleted.
    case smartFoldersChanged
    /// What "recently" means changed (7, 30 or 90 days).
    case recentDaysChanged
    /// BookOrbit was turned on or off for this database.
    case bookOrbitShownChanged
}

/// A window showing a database (see `DatabaseSession.addObserver`).
@MainActor
protocol SessionObserver: AnyObject {
    func session(_ session: DatabaseSession, posted event: SessionEvent)
}

/// Everything that belongs to one database: the index and its indexer, the watched and excluded
/// folders, the folder tree, smart folders, saved searches, tags and the sidebar's section order.
/// What a window shows of it (selection, search, list) is in `WindowState`.
/// It lives in a ".trouvedb" folder (see `DatabaseLocation`), with its settings in settings.json.
@MainActor @Observable
final class DatabaseSession {
    let location: DatabaseLocation
    /// The database's settings.json.
    let settings: DatabaseSettingsStore

    private(set) var folders: [WatchedFolder] = []
    private(set) var folderRows: [SidebarRow] = []   // the visible folder tree
    private(set) var excludedFolders: [String] = []
    /// Kept in the app's settings (see SavedSearches.swift).
    var savedSearches: [SavedSearch] = []
    /// Your own smart folders (see SmartFolders.swift).
    var smartFolders: [SmartFolder] = []
    /// The order of the Smart Folders rows, as `SmartEntry.key`s.
    var smartOrder: [String] {
        didSet { let order = smartOrder; settings.update { $0.smartFolderOrder = order } }
    }
    /// Tags shown under "Tags" in the sidebar, and the number of files in each smart item.
    var sidebarTags: [String] = []
    var smartCounts: [SidebarItem: Int] = [:]
    /// What "recently" means for Recently Added and Recently Modified: 7, 30 or 90 days.
    var recentDays: Int {
        didSet {
            let days = recentDays
            settings.update { $0.recentDays = days }
            post(.recentDaysChanged)
            refreshSmartCounts()
        }
    }
    /// Whether this database shows BookOrbit: its sidebar section, and ebooks on the shelves and
    /// in searches. Turning it off only hides them: shelves and collections stay as they are.
    var showsBookOrbit: Bool {
        didSet {
            let shows = showsBookOrbit
            settings.update { $0.showBookOrbit = shows }
            post(.bookOrbitShownChanged)
        }
    }
    /// The sidebar sections' order, comma-separated (see SidebarSection).
    var sectionOrder: String {
        didSet { let order = sectionOrder; settings.update { $0.sidebarSectionOrder = order } }
    }
    /// Each shelf's paths in the order you put them, by `Shelf.id` (see Reading.swift). Files
    /// tagged elsewhere aren't in it until they're moved: they come after these.
    var shelfOrders: [String: [String]] = [:]
    /// Goes up when a last page is saved, so what shows it reads it again.
    var readingRevision = 0
    /// Whether the sidebar's Tags section is unfolded.
    var tagSectionExpanded: Bool {
        didSet { let shown = tagSectionExpanded; settings.update { $0.tagSectionExpanded = shown } }
    }

    // MARK: - Machinery

    let tree: FolderTree
    let db: IndexDatabase
    let indexer: Indexer
    /// Last pages and the shelves' order (nil if the file they're in couldn't be opened).
    let reading: ReadingStore?
    /// Writes to `reading`, one at a time and never on the main thread.
    let readingQueue = DispatchQueue(label: "Trouve.reading", qos: .utility)
    /// Indexing progress and write problems. A separate object, so that a progress tick only
    /// redraws the status bar.
    let indexStatus = IndexStatus()
    private let watcher = FolderWatcher()
    @ObservationIgnored private var observers: [WeakObserver] = []
    @ObservationIgnored private var pendingTreeRefresh = false
    @ObservationIgnored private var pendingCountRefresh = false
    /// Waits for indexing to be quiet, then compacts the index if it's worth it (see IndexCompaction.swift).
    @ObservationIgnored var compactionCheck: Task<Void, Never>?

    /// The name you see (it can be changed; the folder's name, `location.name`, can't).
    private(set) var displayName: String

    /// Renames the database: only the name you see changes, in its settings.json.
    func rename(to name: String) {
        settings.update { $0.displayName = name }
        displayName = name
    }

    /// Fails if the index can't be opened (the disk is full, say, or macOS doesn't allow it).
    init(location: DatabaseLocation) throws {
        self.location = location
        settings = DatabaseSettingsStore(url: location.settingsURL)
        let saved = settings.current
        displayName = saved.displayName.flatMap { $0.isEmpty ? nil : $0 } ?? location.name
        smartOrder = saved.smartFolderOrder
        recentDays = saved.recentDays
        showsBookOrbit = saved.showBookOrbit
        sectionOrder = saved.sidebarSectionOrder
        tagSectionExpanded = saved.tagSectionExpanded
        tree = FolderTree(settings: settings)
        db = try IndexDatabase(fileURL: location.indexURL)
        indexer = Indexer(db: db, location: location, settings: settings)
        do {
            reading = try ReadingStore(indexURL: location.indexURL)
        } catch {
            reading = nil
            databaseLog.error("Couldn't open the last pages and shelf order: \(error.localizedDescription, privacy: .public)")
        }
        indexer.onProgress = { [weak self, indexStatus] progress in
            if indexStatus.progress != progress { indexStatus.progress = progress }
            // Indexing stopped: compact later if it stays quiet; it started again: don't.
            if progress == nil { self?.scheduleCompactionCheck() } else { self?.compactionCheck?.cancel() }
        }
        indexer.onError = { [indexStatus] reason in
            indexStatus.problem = "Some files couldn't be saved to the index: \(reason)"
        }
        indexer.onWritesRecovered = { [indexStatus] in
            if indexStatus.problem != nil { indexStatus.problem = nil }
        }
        indexer.onTagsChange = { [weak self] in
            self?.refreshSmartCounts()   // a new tag shows up under Tags at once
            self?.post(.indexChanged(reloadAfter: 0.3))
        }
        indexer.onChange = { [weak self] in
            self?.post(.indexChanged(reloadAfter: 1.0))
            self?.scheduleCountRefresh()
        }
        watcher.onChange = { [weak self, indexer] changes in
            if changes.lostTrack {
                indexer.scanAll()
            } else {
                indexer.update(paths: changes.paths)
            }
            // After the work above: the index has caught up to this batch once it's done.
            if changes.newest > 0 { indexer.checkpoint(through: changes.newest) }
            DispatchQueue.main.async {
                if changes.watchedFolderMoved { self?.followMovedFolders() }
                self?.tree.invalidate(paths: Array(changes.paths.keys))
                self?.scheduleTreeRefresh()
            }
        }
    }

    /// Called once when the app has launched.
    func start() {
        if let file = settings.setAside {
            tellSetAside(file, what: "the settings of the database “\(location.name)”",
                         means: "Your files haven’t changed, and those already indexed can still be found. "
                            + "Add your folders again to keep the index up to date. "
                            + "Smart folders and saved searches start empty.")
        }
        loadSettings()
        loadSavedSearches()
        loadSmartFolders()
        shelfOrders = reading.flatMap { reading in
            // After what `loadSettings` may have moved.
            readingQueue.sync { loggingFailure("read the shelves' order") { try reading.orders() } }
        } ?? [:]
        // Shelves changed in Settings: recount them, and show the new ones.
        for name in [ShelfSettings.changed, EbookShelves.changed] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshSmartCounts()
                    self?.post(.indexChanged(reloadAfter: 0))
                }
            }
        }
        refreshSmartCounts()
        // Catch up on what changed while the app was closed: macOS replays it, from where the
        // index last stood, as soon as watching starts (see FolderWatcher.swift). If that can't
        // be trusted, every watched folder is looked through.
        let checkpoint = settings.current.eventCheckpoint
        let replay = checkpoint?.isUsable(watched: folders.map(\.path), excluded: excludedFolders) == true
        if replay, let checkpoint { watcher.resume(from: checkpoint.eventID) }
        foldersChanged()
        // EPUB text is read since Phase 2: read the books indexed before that once more.
        if !settings.current.epubTextIndexed {
            settings.update { $0.epubTextIndexed = true }
            indexer.reread(extension: "epub")   // this also catches up, like scanAll()
        } else if replay {
            indexer.catchUpWithoutScanning()
        } else {
            indexer.scanAll()
        }
        if let last = watcher.lastEventID { indexer.checkpoint(through: last) }
    }

    /// Stops indexing and watching (closed databases don't index), and closes the index file.
    /// Closing the file waits for a write in progress, so that's done off the main thread; the
    /// task returned ends when the files are closed (await it before the database's folder is
    /// deleted). (The session may live on for a while: SwiftUI can keep a closed window's
    /// views, and so its state.)
    @discardableResult
    func close() -> Task<Void, Never> {
        observers.removeAll()
        compactionCheck?.cancel()
        watcher.stop()
        indexer.close()
        for folder in folders { folder.stopAccessing() }
        return Task.detached(priority: .userInitiated) { [db, reading, readingQueue] in
            db.close()
            readingQueue.sync { reading?.close() }
        }
    }

    // MARK: - Windows showing this database

    func addObserver(_ observer: SessionObserver) {
        observers.removeAll { $0.value == nil }
        observers.append(WeakObserver(value: observer))
    }

    func removeObserver(_ observer: SessionObserver) {
        observers.removeAll { $0.value == nil || $0.value === observer }
    }

    private func post(_ event: SessionEvent) {
        for observer in observers.compactMap(\.value) {
            observer.session(self, posted: event)
        }
    }

    private struct WeakObserver {
        weak var value: SessionObserver?
    }

    // MARK: - Folder tree

    /// Rebuilds the visible sidebar rows (after folding, unfolding or changes on disk).
    func refreshTree() {
        let rows = tree.rows(for: folders)
        if rows != folderRows { folderRows = rows }
        post(.treeChanged)
    }

    /// Refreshes the tree at most twice a second while files are changing.
    private func scheduleTreeRefresh() {
        guard !pendingTreeRefresh else { return }
        pendingTreeRefresh = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.pendingTreeRefresh = false
            self?.refreshTree()
        }
    }

    /// Recounts smart folders at most every 3 seconds while indexing.
    private func scheduleCountRefresh() {
        guard !pendingCountRefresh else { return }
        pendingCountRefresh = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            self?.pendingCountRefresh = false
            self?.refreshSmartCounts()
        }
    }

    func isInsideWatchedFolder(_ path: String) -> Bool {
        folders.contains { path == $0.path || path.hasPrefix($0.path + "/") }
    }

    /// Unfolds every folder above `path` so its row is visible.
    func revealInTree(_ path: String) {
        guard let root = folders.first(where: { path == $0.path || path.hasPrefix($0.path + "/") }) else { return }
        var parent = (path as NSString).deletingLastPathComponent
        while parent.count >= root.path.count {
            tree.setExpanded(parent, true)
            parent = (parent as NSString).deletingLastPathComponent
        }
        refreshTree()
    }

    // MARK: - Watched and excluded folders

    /// Starts watching these folders. Anything that isn't a folder, or is already watched,
    /// is skipped. Returns the folders added.
    func addFolders(urls: [URL]) -> [WatchedFolder] {
        var added: [WatchedFolder] = []
        for url in urls {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue,
                  !NSWorkspace.shared.isFilePackage(atPath: url.path) else { continue }
            guard var folder = WatchedFolder.make(from: url),
                  !folders.contains(where: { $0.path == folder.path }) else { continue }
            folder = folder.resolved()   // starts access
            added.append(folder)
        }
        guard !added.isEmpty else { return [] }
        folders.append(contentsOf: added)
        saveSettings()
        settings.update { $0.foldersLost = false }
        foldersChanged()
        indexer.scan(folders: added.map(\.path))
        return added
    }

    func removeFolder(path: String) {
        guard let folder = folders.first(where: { $0.path == path }) else { return }
        folder.stopAccessing()
        folders.removeAll { $0.id == folder.id }
        post(.folderRemoved)
        saveSettings()
        foldersChanged()
        indexer.forget(folder: folder.path)
    }

    func addExcludedFolders(_ urls: [URL]) {
        let paths = urls.map { $0.canonicalPath }.filter { !excludedFolders.contains($0) }
        guard !paths.isEmpty else { return }
        excludedFolders.append(contentsOf: paths)
        saveSettings()
        foldersChanged()
        indexer.scanAll()   // this forgets the newly excluded files
    }

    func removeExcludedFolder(_ path: String) {
        excludedFolders.removeAll { $0 == path }
        saveSettings()
        foldersChanged()
        indexer.scanAll()   // this brings the files back
    }

    func rebuildIndex() {
        indexer.rebuild()
    }

    /// Dragging a watched folder up or down the sidebar. `source` and `destination` are
    /// positions in `folderRows` (subfolders included); only watched folders can be moved,
    /// and they land before the next watched folder at the drop point.
    func moveFolderRows(from source: IndexSet, to destination: Int) {
        let moving = source.map { folderRows[$0] }.filter(\.isRoot).map(\.path)
        guard !moving.isEmpty else { return }
        let before = folderRows[min(destination, folderRows.count)...].first { $0.isRoot && !moving.contains($0.path) }?.path
        var reordered = folders.filter { !moving.contains($0.path) }
        let moved = folders.filter { moving.contains($0.path) }
        let at = before.flatMap { path in reordered.firstIndex { $0.path == path } } ?? reordered.count
        reordered.insert(contentsOf: moved, at: at)
        guard reordered.map(\.path) != folders.map(\.path) else { return }
        folders = reordered
        saveSettings()
        refreshTree()
    }

    /// Tells the indexer, the watcher and the tree about the current folder lists.
    private func foldersChanged() {
        let paths = folders.map(\.path)
        indexer.configure(roots: paths, excluded: excludedFolders)
        watcher.watch(paths)
        tree.excluded = excludedFolders
        tree.invalidateAll()
        refreshTree()
    }

    private func loadSettings() {
        let saved = settings.current
        folders = saved.watchedFolders
        excludedFolders = saved.excludedFolders.map { URL(fileURLWithPath: $0).canonicalPath }
        replaceFolders(with: saved.watchedFolders.map { $0.resolved() })   // also stores refreshed bookmarks
    }

    /// The same watched folders, some of them perhaps at a new path (renamed or moved in Finder):
    /// what's kept by path follows them.
    private func replaceFolders(with found: [WatchedFolder]) {
        for (old, new) in zip(folders, found) where old.path != new.path {
            excludedFolders = excludedFolders.map { path($0, afterMoving: old.path, to: new.path) }
            fileMoved(from: old.path, to: new.path)
        }
        folders = found
        saveSettings()
    }

    /// A watched folder was renamed or moved while Trouvé runs: goes on watching it there. Its
    /// files are read again, as at a launch after such a change.
    private func followMovedFolders() {
        let found = folders.map { $0.relocated() ?? $0 }
        guard found.map(\.path) != folders.map(\.path) else { return }
        replaceFolders(with: found)
        post(.folderRemoved)   // deselects its old path
        foldersChanged()
        indexer.scanAll()
    }

    private func saveSettings() {
        let folders = self.folders, excluded = excludedFolders
        settings.update {
            $0.watchedFolders = folders
            $0.excludedFolders = excluded
        }
    }

    // MARK: - Smart folders

    func loadSmartFolders() {
        smartFolders = settings.current.smartFolders
    }

    private func storeSmartFolders() {
        let folders = smartFolders
        settings.update { $0.smartFolders = folders }
    }

    func saveSmartFolder(_ folder: SmartFolder) {
        if let index = smartFolders.firstIndex(where: { $0.id == folder.id }) {
            smartFolders[index] = folder
        } else {
            smartFolders.append(folder)
        }
        storeSmartFolders()
        post(.smartFoldersChanged)
        refreshSmartCounts()
    }

    /// Removes it from the sidebar (no files are touched).
    func deleteSmartFolder(_ folder: SmartFolder) {
        smartFolders.removeAll { $0.id == folder.id }
        storeSmartFolders()
        post(.smartFoldersChanged)
        refreshSmartCounts()
    }

    /// Recounts the files in every smart item, and the list of tags, in the background.
    func refreshSmartCounts() {
        let db = self.db
        let since = Date().timeIntervalSince1970 - Double(recentDays) * 86_400
        let folders = smartFolders
        let shelves = ShelfSettings.shared.usable
        DispatchQueue.global(qos: .utility).async {
            // The shelves' tags have their own section (Reading), not a row under Tags.
            let tags = (loggingFailure("list the tags") { try db.allTags() } ?? []).filter { !shelves.isShelfTag($0) }
            var counts: [SidebarItem: Int] = [:]
            counts[.recentlyAdded] = loggingFailure("count files") { try db.count(filter: SQLFilter(condition: "f.added >= ?", values: [since])) }
            counts[.recentlyModified] = loggingFailure("count files") { try db.count(filter: SQLFilter(condition: "f.modified >= ?", values: [since])) }
            for tag in tags {
                if let filter = SmartRule(field: .tags, op: .include, value: tag).filter {
                    counts[.tag(tag)] = loggingFailure("count files") { try db.count(filter: filter) }
                }
            }
            for shelf in shelves {
                counts[.tag(shelf.tag)] = loggingFailure("count files") { try db.count(filter: shelf.filter) }
            }
            for folder in folders where folder.words.trimmingCharacters(in: .whitespaces).isEmpty {
                counts[.smart(folder.id)] = loggingFailure("count files") { try db.count(filter: folder.filter ?? SQLFilter(condition: "1", values: [])) }
            }
            DispatchQueue.main.async { [weak self] in
                // Only assign what changed: this runs every few seconds while indexing,
                // when the counts mostly stay the same.
                guard let self else { return }
                if self.sidebarTags != tags { self.sidebarTags = tags }
                if self.smartCounts != counts { self.smartCounts = counts }
            }
        }
    }

    // MARK: - Tags

    /// Every tag used by any indexed file (for the suggestions in the tag editor).
    /// The shelves' tags are left out: the Reading menu puts files on shelves.
    func knownTags() -> [String] {
        let shelves = ShelfSettings.shared.usable
        return ((try? db.allTags()) ?? []).filter { !shelves.isShelfTag($0) }
    }

    /// Every indexed file with this tag.
    func filesTagged(_ tag: String) -> [FileItem] {
        guard let filter = SmartRule(field: .tags, op: .include, value: tag).filter else { return [] }
        return (try? db.listFiles(inside: nil, filter: filter)) ?? []
    }

    /// A tag as typed, without spaces around it or line breaks in it.
    static func cleanedTag(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
    }
}

/// What the indexer is doing right now, for the status bar.
/// Only `StatusBar` observes this: it changes many times a second while indexing.
@MainActor @Observable
final class IndexStatus {
    var progress: Indexer.Progress?
    /// Files couldn't be saved to the index; cleared once a save works again.
    var problem: String?
    /// The index is being compacted (see IndexCompaction.swift).
    var compacting = false
}

private let databaseLog = Logger(subsystem: "local.trouve.app", category: "database")

/// Runs a database call whose failure would otherwise look like "no data": logs why it failed
/// (Console: subsystem local.trouve.app) and returns nil.
func loggingFailure<T>(_ action: String, _ body: () throws -> T) -> T? {
    do { return try body() } catch {
        databaseLog.error("Couldn't \(action, privacy: .public): \(error.localizedDescription, privacy: .public)")
        return nil
    }
}
