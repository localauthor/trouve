import AppKit
import SwiftUI
import TrouveCore

/// Trouvé ▸ Settings… (⌘,)
struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
            ShortcutsSettings()
                .tabItem { Label("Shortcuts", systemImage: "keyboard") }
            ReadingSettings()   // (ReadingSettings.swift)
                .tabItem { Label("Reading", systemImage: "books.vertical") }
            BookOrbitSettings()   // (BookOrbitViews.swift)
                .tabItem { Label("BookOrbit", systemImage: "globe") }
            ExcludedFoldersTab()
                .tabItem { Label("Excluded Folders", systemImage: "folder.badge.minus") }
        }
        .frame(width: 620, height: 540)
    }
}

// MARK: - General

private struct GeneralSettings: View {
    @Environment(AppPreferences.self) private var preferences
    @AppStorage(DefaultsKey.highlightCopyFormat) private var copyFormat = HighlightExport.Format.markdown

    var body: some View {
        @Bindable var preferences = preferences
        Form {
            Toggle(isOn: $preferences.showSearchExcerpts) {
                Text("Show text excerpts in search results")
                Text("A line or two of each file’s text, with the search words highlighted, under its name in the list.")
            }
            Picker(selection: $preferences.quickSearchKey) {
                ForEach(QuickSearchKey.allCases) { Text($0.title).tag($0) }
            } label: {
                Text("Quick search from any app")
                Text("A small search panel over whatever you're doing. ↩ opens the result in Trouvé at the first match. ⌥Space types a space in some apps; pick another key if that bothers you.")
            }
            Picker("Copy highlights and notes as", selection: $copyFormat) {
                ForEach(HighlightExport.Format.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Shortcuts

/// Lists every keyboard action with its shortcuts. Click + and press keys to add one;
/// click × on a shortcut to remove it.
private struct ShortcutsSettings: View {
    @Environment(AppPreferences.self) private var preferences
    @State private var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Form {   // a grouped Form, not a List: List section headers stick to the top while scrolling
                ForEach(ShortcutAction.groups, id: \.title) { group in
                    Section(group.title) {
                        ForEach(group.actions) { action in
                            HStack(spacing: 6) {
                                Text(action.title)
                                Spacer()
                                ForEach(preferences.shortcuts(for: action), id: \.self) { shortcut in
                                    ShortcutChip(shortcut: shortcut) {
                                        preferences.removeShortcut(shortcut, from: action)
                                    }
                                }
                                ShortcutRecorder { shortcut in
                                    note = preferences.addShortcut(shortcut, to: action)
                                }
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            if let note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Text("While you type in the search box, only shortcuts with ⌘ (and Tab) are used, so ⌃F, ⌃B and the arrows keep editing the text.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Restore Defaults") {
                    preferences.resetShortcuts()
                    note = nil
                }
            }
        }
        .padding(16)
    }
}

/// A shortcut shown as a small rounded label with a remove button.
private struct ShortcutChip: View {
    let shortcut: Shortcut
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 3) {
            Text(shortcut.display)
                .font(.system(.callout, design: .rounded))
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Remove \(shortcut.display)")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 5).fill(Color.secondary.opacity(0.15)))
    }
}

/// The + button. After you click it, the next key combination you press is recorded.
/// Esc cancels.
private struct ShortcutRecorder: View {
    let record: (Shortcut) -> Void
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        Button {
            recording ? stop() : start()
        } label: {
            if recording {
                Text("Press keys…").foregroundStyle(Color.accentColor)
            } else {
                Image(systemName: "plus")
            }
        }
        .help(recording ? "Press the new shortcut, or Esc to cancel" : "Add a shortcut")
        .onDisappear { stop() }
    }

    private func start() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode != 53, let shortcut = Shortcut(event: event) {   // 53 = Esc
                record(shortcut)
            }
            stop()
            return nil   // don't let the key do anything else
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
    }
}

// MARK: - Excluded folders

/// Excluded folders belong to a database: those of the database window used last.
private struct ExcludedFoldersTab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let session = model.lastActiveWindow?.session {
            ExcludedFoldersSettings(session: session)
        } else {
            ContentUnavailableView("No Database Open", systemImage: "cylinder",
                                   description: Text("Open a database window to change which of its folders are excluded."))
        }
    }
}

private struct ExcludedFoldersSettings: View {
    let session: DatabaseSession
    @State private var selected: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Database: \(session.displayName)").font(.headline)
            Text("Files inside these folders are not listed or searched, and the folders don't appear in the sidebar. Hidden files, system files and node_modules folders are always skipped.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            List(session.excludedFolders, id: \.self, selection: $selected) { path in
                Text(path).lineLimit(1).truncationMode(.middle)
            }
            HStack {
                Button("Add…") { addExcludedFolders() }
                Button("Remove") {
                    if let selected { session.removeExcludedFolder(selected) }
                    selected = nil
                }
                .disabled(selected == nil)
                Spacer()
                Button("Rebuild Index") { session.rebuildIndex() }
            }
        }
        .padding(16)
    }

    private func addExcludedFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Exclude"
        panel.message = "Files inside these folders won't be listed or searched."
        guard panel.runModal() == .OK else { return }
        session.addExcludedFolders(panel.urls)
    }
}
