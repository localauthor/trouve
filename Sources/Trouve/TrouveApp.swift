import AppKit
import Quartz
import SwiftUI
import TrouveCore
@preconcurrency import UserNotifications

/// Where the app starts. It creates the database windows, the menus and the Settings window.
@main
struct TrouveApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model: AppModel

    init() {
        // These run before anything reads the settings or the data (AppModel.shared is
        // created after them).
        SettingsMigration.copyFromTrouver()
        SettingsMigration.copyFromThreePane()
        // Trouvé reopens its database windows itself (AppModel.databaseForNewWindow). If macOS
        // restored them too (System Settings ▸ Desktop & Dock ▸ "Close windows when quitting an
        // application" off), they'd open twice. This turns that off for Trouvé only.
        UserDefaults.standard.set(false, forKey: "NSQuitAlwaysKeepsWindows")
        _model = State(initialValue: AppModel.shared)
    }

    var body: some Scene {
        // One window per database (or several on the same one). The value is which database
        // a window shows; nil for a window opened without one (at launch, or from the Dock).
        WindowGroup("Trouvé", id: DatabaseWindow.sceneID, for: DatabaseWindowID.self) { $id in
            DatabaseWindow(id: $id)
                .environment(model)
                .frame(minWidth: 600, minHeight: 420)   // fits half a laptop screen
        }
        .commands { AppCommands(model: model) }

        Settings {
            SettingsView()
                .environment(model.preferences)
                .environment(model)
        }
    }
}

/// One database window. It makes its WindowState when it appears and gives it up when it
/// closes, so the database closes once no window shows it.
struct DatabaseWindow: View {
    static let sceneID = "database"

    @Binding var id: DatabaseWindowID?
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var state: WindowState?

    var body: some View {
        Group {
            if let state {
                ContentView()
                    .environment(state)
                    // Keep the window's value in step when it's switched to another database,
                    // so it reopens on that one.
                    .onChange(of: state.session.location.name) { _, name in
                        id?.database = name
                    }
            } else {
                Color.clear
            }
        }
        .onAppear {
            model.openWindowAction = { openWindow(id: Self.sceneID) }
            open()
        }
        .onDisappear {
            if let state { model.windowClosed(state) }
            state = nil
        }
    }

    private func open() {
        guard state == nil else { return }
        if let id {
            model.windowWasRestored()
            state = model.openWindow(showing: id.database)
        } else {
            let (database, others) = model.databaseForNewWindow()
            state = model.openWindow(showing: database)
            id = DatabaseWindowID(database: state?.session.location.name ?? database)
            // At launch: the other databases that had windows last time.
            for other in others { openWindow(id: Self.sceneID, value: DatabaseWindowID(database: other)) }
        }
    }
}

/// The menu bar items and their keyboard shortcuts. They act on the database window in front;
/// with none in front, most are disabled.
struct AppCommands: Commands {
    let model: AppModel
    @FocusedValue(\.windowState) private var focusedWindow
    @Environment(\.openWindow) private var openWindow

    /// The window commands act on. Nil when no database window is in front (e.g. Settings).
    private var state: WindowState? { focusedWindow }
    private var selection: Set<Int64> { state?.selection ?? [] }

    var body: some Commands {
        @Bindable var preferences = model.preferences
        let noSelection = selection.isEmpty
        CommandGroup(replacing: .newItem) {
            // A new window on the database this window shows (the one used last if none is in front).
            Button("New Window") {
                if let state {
                    openWindow(id: DatabaseWindow.sceneID, value: DatabaseWindowID(database: state.session.location.name))
                } else {
                    openWindow(id: DatabaseWindow.sceneID)
                }
            }
            .keyboardShortcut("n")
            Button("Add Folder…") {
                if let state {
                    state.addFolders()
                } else {
                    // No database window: open one (the database used last) and ask there.
                    model.addFolderWhenWindowOpens = true
                    openWindow(id: DatabaseWindow.sceneID)
                }
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])
            Menu("Database") {
                DatabaseMenuItems(model: model, window: state) { name in
                    openWindow(id: DatabaseWindow.sceneID, value: DatabaseWindowID(database: name))
                }
            }
        }
        CommandGroup(after: .newItem) {
            Divider()
            Button("Open") { state?.open(selection) }
                .keyboardShortcut("o")
                .disabled(noSelection)
            Button("Reveal in Finder") { state?.revealInFinder(selection) }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(noSelection)
            Button("Quick Look") { state?.toggleQuickLook() }
                .keyboardShortcut("y")
                .disabled(noSelection)
            Divider()
            Button("Rename…") { state?.beginRename(selection) }
                .disabled(selection.count != 1)
            Button("Tags…") { state?.beginEditingTags(selection) }
                .keyboardShortcut("t")
                .disabled(noSelection)
            ReadingMenu(state: state, ids: selection)   // ⌃1 … ⌃4 (see Reading.swift)
            Button("Move to Trash") { state?.moveToTrash(selection) }   // Edit ▸ Undo puts them back
                .disabled(noSelection)
        }
        // Replaces the standard Find menu, so ⌘F goes to the search box, or
        // from inside the preview to its find box. ⌘L always goes to the search box.
        CommandGroup(replacing: .textEditing) {
            Button("Search") {
                state?.findOrSearch()
            }
                .keyboardShortcut("f")
                .disabled(state == nil)
            Button("Go to Search Box") { state?.goToSearchBox() }
            .keyboardShortcut("l")
            .disabled(state == nil)
            Button("Search All Databases") { state?.searchAllDatabases() }
            .keyboardShortcut("f", modifiers: [.command, .option])
            .disabled(state == nil)
            Button("Next Match in Preview") { state?.pdfFind.next(); state?.textFind.next() }
                .keyboardShortcut("g")
                .disabled(state == nil)
            Button("Previous Match in Preview") { state?.pdfFind.previous(); state?.textFind.previous() }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(state == nil)
            PDFReadingCommands()   // Go to Page… (see PDFReading.swift)
            Divider()
            Button("Save Search…") { state?.beginSavingSearch() }
                .keyboardShortcut("s")
                .disabled(state?.isSearching != true)
        }
        CommandGroup(replacing: .sidebar) {
            Button(state?.sidebarShown == false ? "Show Sidebar" : "Hide Sidebar") {
                // In Reading View this shows or hides just the sidebar; the list and details stay hidden.
                if state?.readingView == true { state?.readingSidebarShown.toggle(); return }
                state?.sidebarHidden.toggle()
            }
            .keyboardShortcut(preferences.shortcuts(for: .toggleSidebar).first?.menuShortcut)
            .disabled(state == nil)
            Divider()
            Toggle("Preview Below File List", isOn: $preferences.previewBelow)
                .keyboardShortcut("p", modifiers: [.command, .option])
            Toggle("Show Info", isOn: Binding(get: { state?.infoShown ?? preferences.showInfo },
                                              set: { state?.infoShown = $0 }))
                .keyboardShortcut(preferences.shortcuts(for: .showInfo).first?.menuShortcut)
            Toggle("Show Text Excerpts in Results", isOn: $preferences.showSearchExcerpts)
            Divider()
            Toggle("Reading View", isOn: Binding(get: { state?.readingView ?? false },
                                                 set: { state?.readingView = $0 }))
                .keyboardShortcut(preferences.shortcuts(for: .readingView).first?.menuShortcut)
                .disabled(state == nil)
        }
        // Back and Forward between files (see WindowState+History.swift).
        CommandMenu("Go") {
            Button("Back") { state?.goBack() }
                .keyboardShortcut("[")
                .disabled(state?.fileHistory.canGoBack != true)
            Button("Forward") { state?.goForward() }
                .keyboardShortcut("]")
                .disabled(state?.fileHistory.canGoForward != true)
            Divider()
            Button("Quick Search") { QuickSearchController.shared.toggle() }   // also the hotkey
        }
        CommandGroup(before: .help) {
            SearchSyntaxCommand()
        }
        CommandMenu("Index") {
            Button("Rebuild Index") { state?.session.rebuildIndex() }
                .disabled(state == nil)
            Button("Compact Index") { state?.session.compactIndexNow() }
                .disabled(state == nil || state?.session.indexStatus.compacting == true)
            Divider()
            Button("Refresh BookOrbit") { Task { await BookOrbit.shared.refresh() } }
                .disabled(!BookOrbit.shared.isSetUp || BookOrbit.shared.refreshing)
        }
    }
}

/// Handles app-level events, and feeds the big Quick Look panel (opened with Space).
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel { AppModel.shared }
    /// The window the Quick Look panel shows the selection of.
    private var state: WindowState? { model.frontWindow }

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.start()
        BookOrbit.removeOldDownloads()
        KeyboardRouter.shared.install()   // the shortcuts from Settings ▸ Shortcuts
        QuickSearchController.shared.start()   // the hotkey (see QuickSearch.swift)
        UNUserNotificationCenter.current().delegate = self   // see IndexCompaction.announce
    }

    /// The windows close one by one as the app quits: they're still the ones to reopen.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        model.isTerminating = true
        return .terminateNow
    }

    /// Closing the last window keeps Trouvé running in the Dock, like Mail or Notes, and
    /// Default keeps indexing (other databases close with their last window). Clicking the
    /// Dock icon opens a window on the database used last. ⌘Q quits.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }


    // The Quick Look panel asks the "responder chain" who controls it; we answer yes.
    // (It does so on the main thread.)
    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = self
            panel.delegate = self
        }
    }

    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = nil
            panel.delegate = nil
        }
    }
}

// Trouvé's notifications show even while it's the app in front (macOS hides them otherwise).
extension AppDelegate: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }
}

// The panel calls these on the main thread.
extension AppDelegate: QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { state?.quickLookURLs.count ?? 0 }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        let url: URL? = MainActor.assumeIsolated {
            guard let urls = state?.quickLookURLs, urls.indices.contains(index) else { return nil }
            return urls[index]
        }
        return url.map { $0 as NSURL }
    }

    /// While the panel is open, ↑/↓ still move through the list, and Space closes it.
    nonisolated func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown else { return false }
        let key = event.keyCode
        return MainActor.assumeIsolated {
            switch key {
            case 125: state?.moveSelection(by: 1); return true    // ↓
            case 126: state?.moveSelection(by: -1); return true   // ↑
            case 49: panel.orderOut(nil); return true             // Space
            default: return false
            }
        }
    }
}

/// The app used to be called Three-Pane (ID local.threepane.app), then Trouver
/// (local.trouver.app). macOS keeps settings per ID, so on the first launch under a new one
/// they're copied across once: watched folders, excluded folders, shortcuts, saved and recent
/// searches, window and preview sizes, the BookOrbit server.
@MainActor
enum SettingsMigration {
    static let oldID = "local.threepane.app"

    /// Copies Trouver's data folder and settings. If Trouver is still running (its index may
    /// be changing) or the copy fails, says so and quits, rather than start empty.
    static func copyFromTrouver() {
        if RenameMigration.needsFolderCopy() {
            guard NSRunningApplication.runningApplications(withBundleIdentifier: RenameMigration.oldBundleID).isEmpty else {
                quit("Quit Trouver first", "Trouvé copies Trouver’s index and settings the first time it opens. Quit Trouver, then open Trouvé again.")
            }
            do {
                try RenameMigration.copyFolder()
            } catch {
                quit("Trouvé couldn’t copy Trouver’s data", "\(error.localizedDescription)\n\nNothing was changed. Open Trouvé again to retry.")
            }
        }
        RenameMigration.copySettings()
    }

    private static func quit(_ title: String, _ message: String) -> Never {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
        exit(1)
    }

    static func copyFromThreePane() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: DefaultsKey.copiedSettingsFromThreePane) else { return }
        defaults.set(true, forKey: DefaultsKey.copiedSettingsFromThreePane)
        guard let old = defaults.persistentDomain(forName: oldID), !old.isEmpty else { return }
        for (key, value) in old where defaults.object(forKey: key) == nil {
            defaults.set(value, forKey: key)
        }
    }
}
