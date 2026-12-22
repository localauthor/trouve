import SwiftUI
import TrouveCore

/// The sheets for making and managing databases.
enum DatabaseSheet: String, Identifiable {
    case new, manage
    var id: String { rawValue }
}

/// The items of the database menu, in the sidebar's header and in File ▸ Database:
/// every database (✓ the one this window shows, ⌃⌘1…9), Open in New Window, then
/// New Database… and Manage Databases…. Choosing a database shows it in this window;
/// with ⌥ held, or with no database window in front, it opens in a new window.
struct DatabaseMenuItems: View {
    let model: AppModel
    /// The window the menu belongs to (nil: no database window is in front).
    let window: WindowState?
    /// Opens a new window on the named database.
    let openInNewWindow: (String) -> Void

    var body: some View {
        ForEach(Array(model.databases.enumerated()), id: \.element.url) { index, location in
            let item = Button {
                choose(location)
            } label: {
                if location == window?.session.location {
                    Label(model.displayName(of: location), systemImage: "checkmark")
                } else {
                    Text(model.displayName(of: location))
                }
            }
            if index < 9 {
                item.keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: [.control, .command])
            } else {
                item
            }
        }
        Divider()
        Menu("Open in New Window") {
            ForEach(model.databases, id: \.url) { location in
                Button(model.displayName(of: location)) { openInNewWindow(location.name) }
            }
        }
        Divider()
        Button("New Database…") { showSheet(.new) }
        Button("Manage Databases…") { showSheet(.manage) }
    }

    /// Shows the sheet in this window; with no window, in a new one on Default.
    private func showSheet(_ sheet: DatabaseSheet) {
        if let window {
            window.databaseSheet = sheet
        } else {
            model.sheetWhenWindowOpens = sheet
            openInNewWindow(DatabaseLocation.defaultName)
        }
    }

    private func choose(_ location: DatabaseLocation) {
        if let window, !NSEvent.modifierFlags.contains(.option) {
            model.show(location, in: window)
        } else {
            openInNewWindow(location.name)
        }
    }
}

/// The sidebar's header: a full-width row naming the database this window shows (a faint fill
/// appears on hover). Click it to switch databases.
struct DatabaseSwitcher: View {
    @Environment(AppModel.self) private var model
    @Environment(WindowState.self) private var state
    @Environment(\.openWindow) private var openWindow
    @State private var hovering = false

    var body: some View {
        Menu {
            DatabaseMenuItems(model: model, window: state) { name in
                openWindow(id: DatabaseWindow.sceneID, value: DatabaseWindowID(database: name))
            }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "cylinder")
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text(state.session.displayName)
                    .font(.system(size: 13))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Image(systemName: "chevron.down")
                    .imageScale(.small)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: 30)
            // No fill at rest; a very faint one under the pointer, to show it can be clicked.
            .background(Color.primary.opacity(hovering ? 0.05 : 0), in: RoundedRectangle(cornerRadius: 7))
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        // Not in the Tab order, so the window opens with the sidebar list focused (as before) and
        // no focus ring on the row. From the keyboard: ⌃⌘1…9 or File ▸ Database; VoiceOver reaches it.
        .focusable(false)
        .onHover { hovering = $0 }
        .help("Switch database (⌃⌘1, ⌃⌘2…; hold ⌥ for a new window)")
        .accessibilityLabel("Database: \(state.session.displayName)")
    }
}

/// Asks for a new database's name, makes it and opens it.
struct NewDatabaseSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(WindowState.self) private var window
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    /// Why the name can't be used (nil while it's empty, or when it's fine).
    private var problem: String? {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        do {
            _ = try model.library.checkedName(name)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private var canCreate: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && problem == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Database").font(.headline)
            Text("A database has its own watched folders, index, smart folders and saved searches. It's indexed while a window shows it; the main database is always indexed.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Name", text: $name, prompt: Text("Database name"))
                .onSubmit(create)
            if let problem {
                Text(problem).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create", action: create)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canCreate)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private func create() {
        guard canCreate else { return }
        do {
            try model.createDatabase(named: name, in: window)
            dismiss()
        } catch {
            window.errorMessage = error.localizedDescription
            dismiss()
        }
    }
}

/// Renaming and deleting databases. The main database can be renamed but not deleted.
struct ManageDatabasesSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var selected: URL?
    @State private var renaming = false
    @State private var newName = ""
    @State private var deleting = false
    @State private var problem: String?

    private var chosen: DatabaseLocation? {
        model.databases.first { $0.url == selected }
    }

    private var chosenName: String {
        chosen.map { model.displayName(of: $0) } ?? ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Databases").font(.headline)
            List(model.databases, id: \.url, selection: $selected) { location in
                HStack {
                    Label(model.displayName(of: location), systemImage: "cylinder")
                    if location.isDefault {
                        Text("Main · always indexed").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    let count = model.windows.filter { $0.session.location == location }.count
                    if count > 0 {
                        Text(count == 1 ? "Open" : "Open in \(count) windows")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(minHeight: 180)
            if let problem {
                Text(problem).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Button("Rename…") {
                    newName = chosenName
                    renaming = true
                }
                .disabled(chosen == nil)
                Button("Delete…") { deleting = true }
                    .disabled(chosen == nil || chosen?.isDefault == true)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            Text("The main database can be renamed but not deleted. Deleting moves a database to the Trash: its index and settings, not the files in its folders.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(width: 420)
        .onAppear { model.refreshDatabases() }
        .alert("Rename “\(chosenName)”", isPresented: $renaming) {
            TextField("New name", text: $newName)
            Button("Rename") { rename() }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Move “\(chosenName)” to the Trash?", isPresented: $deleting) {
            Button("Move to Trash", role: .destructive) { delete() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its index, smart folders and saved searches go to the Trash. The files in its folders stay where they are.")
        }
    }

    private func rename() {
        guard let chosen else { return }
        do {
            try model.renameDatabase(chosen, to: newName)   // its folder, and so `selected`, stay the same
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    private func delete() {
        guard let chosen else { return }
        Task {
            do {
                try await model.deleteDatabase(chosen)
                selected = nil
                problem = nil
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}
