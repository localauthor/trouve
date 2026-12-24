import AppKit
import Observation
import os
import SwiftUI
import TrouveCore

/// Which database a window shows. `id` makes every window distinct, so a database can be
/// open in two windows. SwiftUI keeps this with the window (see TrouveApp).
struct DatabaseWindowID: Codable, Hashable {
    var database: String
    var id = UUID()
}

/// The app as a whole: the open windows, the databases they show, and the settings they share.
/// Created once, when the app starts.
@MainActor @Observable
final class AppModel {
    static let shared = AppModel()
    private static let log = Logger(subsystem: "local.trouve.app", category: "windows")

    let preferences = AppPreferences()
    /// Every database, Default first (see `refreshDatabases`).
    private(set) var databases: [DatabaseLocation] = []
    /// The windows that are open, each showing one database.
    private(set) var windows: [WindowState] = []
    /// The database window used last (the key window, or the last one that was).
    private(set) var lastActiveWindow: WindowState?
    /// The open databases. Default is always open while Trouvé runs, so trouve-search (Emacs)
    /// stays up to date; any other database is open only while a window shows it, so a closed
    /// one doesn't index. Two windows on one database share its session.
    @ObservationIgnored private var sessions: [DatabaseSession] = []
    @ObservationIgnored let library = DatabaseLibrary()
    /// Set while the app quits, so the windows closing then aren't forgotten (see `saveOpenWindows`).
    @ObservationIgnored var isTerminating = false
    /// Set when Add Folder… is chosen with no window open: the window it opens asks.
    @ObservationIgnored var addFolderWhenWindowOpens = false
    /// Set when New Database… or Manage Databases… is chosen with no window open: the window
    /// it opens shows the sheet.
    @ObservationIgnored var sheetWhenWindowOpens: DatabaseSheet?
    /// Databases being deleted (folder names): not opened again meanwhile.
    @ObservationIgnored private var beingDeleted: Set<String> = []
    /// The databases to reopen at launch, besides the first window's (see `databaseForNewWindow`).
    @ObservationIgnored private var launchRestorationDone = false
    /// Opens a database window (set by the first window that appears), for quick search when none is open.
    @ObservationIgnored var openWindowAction: (() -> Void)?
    /// A quick search waiting for the window it opens: the search, and the file to select.
    @ObservationIgnored private var pendingSearch: (text: String, path: String?)?

    private init() {
        // Before databases, the index and its settings were kept elsewhere: move them, once.
        do {
            try DatabaseMigration.run { try DatabaseSettings.fromUserDefaults().encoded() }
        } catch {
            Self.quit(because: "Trouvé can’t set up its database", error)
        }
        databases = library.all()
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil,
                                               queue: .main) { note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated { AppModel.shared.windowBecameKey(window) }
        }
    }

    /// Called once when the app has launched: opens Default, which stays open (see `sessions`).
    func start() {
        _ = mainSession()
        // PDF backups older than 30 days go even if nothing is highlighted for a while.
        Task.detached(priority: .background) { PDFBackups().prune() }
    }

    // MARK: - Quick search (see QuickSearch.swift)

    /// The database quick search looks in: the one in the window used last, else Default.
    var quickSearchSession: DatabaseSession {
        lastActiveWindow?.session ?? mainSession()
    }

    /// Brings Trouvé forward showing `text` searched in All Folders, with `path` selected (its
    /// preview jumps to the first match). Opens a window on Default if none is open.
    func showInMainWindow(search text: String, selecting path: String?) {
        NSApp.activate(ignoringOtherApps: true)
        if let state = frontWindow ?? windows.last {
            state.nsWindow?.makeKeyAndOrderFront(nil)
            state.showSearch(text, selecting: path)
        } else if let openWindowAction {
            pendingSearch = (text, path)
            UserDefaults.standard.set(DatabaseLocation.defaultName, forKey: DefaultsKey.currentDatabase)
            openWindowAction()
        }
    }

    // MARK: - Windows

    /// The window state for an NSWindow, if it's one of our database windows.
    func windowState(for window: NSWindow?) -> WindowState? {
        guard let window else { return nil }
        return windows.first { $0.nsWindow === window }
    }

    /// The window that the Quick Look panel and Settings act on: the key window if it's a
    /// database window, else the database window used last.
    var frontWindow: WindowState? {
        windowState(for: NSApp.keyWindow) ?? lastActiveWindow
    }

    private func windowBecameKey(_ window: NSWindow?) {
        guard let state = windowState(for: window) else { return }
        if lastActiveWindow !== state { lastActiveWindow = state }
        rememberLastUsed(state.session.location)
    }

    /// Which database a new window without one shows. At launch, the first window gets the
    /// first of the databases that had windows when Trouvé quit, and `others` the rest, to
    /// open in windows of their own. Afterwards: the database used last, else Default.
    func databaseForNewWindow() -> (database: String, others: [String]) {
        let fallback = existing(UserDefaults.standard.string(forKey: DefaultsKey.currentDatabase)) ?? DatabaseLocation.defaultName
        guard !launchRestorationDone else { return (fallback, []) }
        launchRestorationDone = true
        let saved = (UserDefaults.standard.stringArray(forKey: DefaultsKey.openDatabases) ?? []).compactMap(existing)
        guard let first = saved.first else { return (fallback, []) }
        return (first, Array(saved.dropFirst()))
    }

    /// A window restored by macOS with its database: don't also reopen the saved ones.
    func windowWasRestored() {
        Self.log.info("window restored with its database")
        launchRestorationDone = true
    }

    /// The name if that database still exists.
    private func existing(_ name: String?) -> String? {
        guard let name, !beingDeleted.contains(name) else { return nil }
        return FileManager.default.fileExists(atPath: library.location(named: name).url.path) ? name : nil
    }

    /// A window opened: it gets its database (opened if no other window has it).
    func openWindow(showing name: String) -> WindowState {
        Self.log.info("window opened: \(name, privacy: .public)")
        let location = existing(name).map { library.location(named: $0) } ?? .standard
        var problem: String?
        var session: DatabaseSession?
        if !location.isDefault {
            do { session = try self.session(for: location) } catch { problem = couldNotOpen(location, error) }
        }
        let state = WindowState(session: session ?? mainSession(), preferences: preferences)
        windows.append(state)
        state.start()
        if lastActiveWindow == nil { lastActiveWindow = state }
        if let problem {
            DispatchQueue.main.async { state.errorMessage = problem }   // once the window is there
        }
        if let pending = pendingSearch {
            pendingSearch = nil
            DispatchQueue.main.async {
                state.showSearch(pending.text, selecting: pending.path)
                NSApp.activate(ignoringOtherApps: true)
            }
        }
        if addFolderWhenWindowOpens {
            addFolderWhenWindowOpens = false
            DispatchQueue.main.async { state.addFolders() }
        }
        if let sheet = sheetWhenWindowOpens {
            sheetWhenWindowOpens = nil
            DispatchQueue.main.async { state.databaseSheet = sheet }
        }
        saveOpenWindows()
        return state
    }

    /// A window closed: its database closes too unless another window shows it.
    func windowClosed(_ state: WindowState) {
        Self.log.info("window closed: \(state.session.location.name, privacy: .public)")
        windows.removeAll { $0 === state }
        if lastActiveWindow === state { lastActiveWindow = windows.last }
        state.session.removeObserver(state)
        state.windowDidClose()
        closeUnusedSessions()
        saveOpenWindows()
    }

    /// The database window shows (or is shown by) `location`, opened if it isn't yet.
    private func session(for location: DatabaseLocation) throws -> DatabaseSession {
        if let open = sessions.first(where: { $0.location == location }) { return open }
        let opened = try DatabaseSession(location: location)
        sessions.append(opened)
        opened.start()
        return opened
    }

    /// The main database, which Trouvé can't do without.
    private func mainSession() -> DatabaseSession {
        do {
            return try session(for: .standard)
        } catch {
            Self.quit(because: "Trouvé can’t open its index", error)
        }
    }

    private func couldNotOpen(_ location: DatabaseLocation, _ error: Error) -> String {
        "Couldn't open the database “\(library.displayName(of: location))”: \(error.localizedDescription)"
    }

    /// Says why Trouvé can't start, and quits.
    private static func quit(because problem: String, _ error: Error) -> Never {
        log.fault("\(problem, privacy: .public): \(error.localizedDescription, privacy: .public)")
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = problem
        alert.informativeText = "\(error.localizedDescription)\n\nThis can happen when the disk is full, or when Trouvé "
            + "isn’t allowed to write to \(IndexDatabase.folderURL.path). Your files haven’t been changed."
        alert.addButton(withTitle: "Quit")
        NSApplication.shared.activate()
        alert.runModal()
        exit(EXIT_FAILURE)
    }

    /// Saves the notes and comments being typed, before quitting. (Saves already under way are
    /// waited for: see `PendingSaves`.)
    func saveEdits() {
        for window in windows {
            window.saveComment?()
            (window.pdfFind.pdfView as? TrouvePDFView)?.marks.saveOpenNote()
        }
        for session in sessions { session.readingQueue.sync {} }   // last pages and shelves' order
    }

    /// Closes every database no window shows (closed databases don't index), except Default.
    /// Returns the tasks that end when their index files are closed.
    @discardableResult
    private func closeUnusedSessions() -> [Task<Void, Never>] {
        let unused = sessions.filter { session in
            !session.location.isDefault && !windows.contains { $0.session === session }
        }
        var closing: [Task<Void, Never>] = []
        for session in unused {
            Self.log.info("closing database \(session.location.name, privacy: .public)")
            closing.append(session.close())
        }
        sessions.removeAll { session in unused.contains { $0 === session } }
        return closing
    }

    /// Remembers which databases have windows, to reopen them at the next launch.
    /// (Not while quitting, when the windows close one by one.)
    private func saveOpenWindows() {
        guard !isTerminating else { return }
        UserDefaults.standard.set(windows.map(\.session.location.name), forKey: DefaultsKey.openDatabases)
    }

    private func rememberLastUsed(_ location: DatabaseLocation) {
        UserDefaults.standard.set(location.name, forKey: DefaultsKey.currentDatabase)
    }

    // MARK: - Databases

    func refreshDatabases() {
        databases = library.all()
    }

    /// Shows this database in the window, in place of the one it showed.
    func show(_ location: DatabaseLocation, in window: WindowState) {
        guard location != window.session.location, !beingDeleted.contains(location.name) else { return }
        let new: DatabaseSession
        do { new = try session(for: location) } catch {
            window.errorMessage = couldNotOpen(location, error)
            return
        }
        window.session.removeObserver(window)
        window.show(new)
        closeUnusedSessions()
        rememberLastUsed(location)
        saveOpenWindows()
        refreshDatabases()
    }

    /// Makes a new, empty database and shows it in the window.
    func createDatabase(named name: String, in window: WindowState) throws {
        let made = try library.create(named: name)
        refreshDatabases()
        show(made, in: window)
    }

    /// The windows showing a database.
    private func windows(showing location: DatabaseLocation) -> [WindowState] {
        windows.filter { $0.session.location == location }
    }

    /// The index of a database that's open (nil if it isn't), for searching it.
    func openDatabase(_ location: DatabaseLocation) -> IndexDatabase? {
        sessions.first { $0.location == location }?.db
    }

    /// The name you see for a database.
    func displayName(of location: DatabaseLocation) -> String {
        sessions.first { $0.location == location }?.displayName ?? library.displayName(of: location)
    }

    /// Renames a database, the main one too. Only the name you see changes (in settings.json),
    /// so an open database stays open and keeps indexing.
    func renameDatabase(_ location: DatabaseLocation, to typed: String) throws {
        let name = try library.checkedName(typed, renaming: location)
        if let open = sessions.first(where: { $0.location == location }) {
            open.rename(to: name)   // through its settings store, which owns settings.json now
        } else {
            try library.rename(location, to: name)
        }
        refreshDatabases()
    }

    /// Moves a database to the Trash (never the main one). Its windows show the main one instead.
    /// Its index is closed off the main thread first (that waits for a write in progress), so
    /// the app keeps responding; meanwhile it can't be opened again.
    func deleteDatabase(_ location: DatabaseLocation) async throws {
        guard !location.isDefault else { throw DatabaseLibrary.Problem.isMain }
        guard !beingDeleted.contains(location.name) else { return }
        beingDeleted.insert(location.name)
        defer {
            beingDeleted.remove(location.name)
            refreshDatabases()
        }
        for window in windows(showing: location) { show(library.main, in: window) }
        // Its files must be closed before it goes to the Trash.
        for closing in closeUnusedSessions() { await closing.value }
        try library.delete(location)
    }
}

/// The window state of the window in front, for menu commands.
struct WindowStateKey: FocusedValueKey {
    typealias Value = WindowState
}

extension FocusedValues {
    var windowState: WindowState? {
        get { self[WindowStateKey.self] }
        set { self[WindowStateKey.self] = newValue }
    }
}
