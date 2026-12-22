import SwiftUI

/// A search you saved: what you typed, and which folders it looks in (nil = all folders).
struct SavedSearch: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var query: String
    var folders: [String]?
}

/// A request to name (or rename) a saved search, shown as a sheet.
struct SavedSearchNaming: Identifiable {
    let id = UUID()
    /// nil: save the current search as a new one. Otherwise: rename this one.
    let renaming: SavedSearch?
}

/// Saved searches belong to the database. They're kept in its settings.json.
extension DatabaseSession {
    func loadSavedSearches() {
        savedSearches = settings.current.savedSearches
    }

    func storeSavedSearches() {
        let searches = savedSearches
        settings.update { $0.savedSearches = searches }
    }

    func renameSavedSearch(_ saved: SavedSearch, to name: String) {
        guard let index = savedSearches.firstIndex(where: { $0.id == saved.id }), !name.isEmpty else { return }
        savedSearches[index].name = name
        storeSavedSearches()
    }

    /// Removes it from the sidebar (no files are touched).
    func deleteSavedSearch(_ saved: SavedSearch) {
        savedSearches.removeAll { $0.id == saved.id }
        storeSavedSearches()
    }

    func moveSavedSearches(from source: IndexSet, to destination: Int) {
        savedSearches.move(fromOffsets: source, toOffset: destination)
        storeSavedSearches()
    }
}

/// Saving the window's search, and running a saved one in it.
extension WindowState {
    /// The folders the current search looks in (nil = all of them).
    var currentSearchFolders: [String]? {
        scope == .current ? selectedFolderPaths : nil
    }

    /// True when the window is showing exactly this saved search.
    func isShowing(_ saved: SavedSearch) -> Bool {
        isSearching && searchText.trimmingCharacters(in: .whitespaces) == saved.query
            && currentSearchFolders == saved.folders?.sorted()
    }

    func beginSavingSearch() {
        guard isSearching else { return }
        savedSearchNaming = SavedSearchNaming(renaming: nil)
    }

    func saveCurrentSearch(named name: String) {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return }
        session.savedSearches.append(SavedSearch(name: name.isEmpty ? query : name, query: query, folders: currentSearchFolders))
        session.storeSavedSearches()
    }

    /// Replaces what a saved search looks for with the search showing now.
    func updateSavedSearch(_ saved: SavedSearch) {
        guard isSearching, let index = session.savedSearches.firstIndex(where: { $0.id == saved.id }) else { return }
        session.savedSearches[index].query = searchText.trimmingCharacters(in: .whitespaces)
        session.savedSearches[index].folders = currentSearchFolders
        session.storeSavedSearches()
    }

    /// Runs a saved search: selects its folders, sets the scope and fills in the search box.
    func run(_ saved: SavedSearch) {
        // Folders that are no longer watched (or no longer exist) are left out.
        let folders = (saved.folders ?? []).filter { session.isInsideWatchedFolder($0) && FileManager.default.fileExists(atPath: $0) }
        if saved.folders == nil || folders.isEmpty {
            selectSidebar(.allFiles)
            scope = .all
        } else {
            for path in folders { session.revealInTree(path) }
            selectSidebar(.folder(folders[0]))
            sidebarSelection = Set(folders.map { .folder($0) })
            scope = .current
        }
        searchText = saved.query
        requestFocus(.list)
    }
}

/// The "Saved Searches" part of the sidebar.
struct SavedSearchRows: View {
    @Environment(WindowState.self) private var state

    var body: some View {
        ForEach(state.session.savedSearches) { saved in
            let showing = state.isShowing(saved)
            Button {
                state.run(saved)
            } label: {
                Label(saved.name, systemImage: "magnifyingglass")
                    .lineLimit(1)
                    .fontWeight(showing ? .semibold : .regular)
                    .foregroundStyle(showing ? Color.accentColor : Color.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(helpText(for: saved))
            .contextMenu {
                Button("Rename…") { state.savedSearchNaming = SavedSearchNaming(renaming: saved) }
                Button("Replace with Current Search") { state.updateSavedSearch(saved) }
                    .disabled(!state.isSearching)
                Divider()
                Button("Remove from Sidebar") { state.session.deleteSavedSearch(saved) }
            }
        }
        .onMove { state.session.moveSavedSearches(from: $0, to: $1) }
    }

    private func helpText(for saved: SavedSearch) -> String {
        let place: String
        if let folders = saved.folders, !folders.isEmpty {
            place = folders.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
        } else {
            place = "all folders"
        }
        return "\(saved.query)  —  in \(place)"
    }
}

/// The little window that asks for a saved search's name.
struct SavedSearchNameSheet: View {
    @Environment(WindowState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let naming: SavedSearchNaming
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(naming.renaming == nil ? "Save Search" : "Rename Saved Search").font(.headline)
            if naming.renaming == nil {
                Text("“\(state.searchText.trimmingCharacters(in: .whitespaces))” in "
                     + (state.currentSearchFolders == nil ? "all folders" : state.title))
                    .font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
            TextField("Name", text: $name)
                .frame(width: 340)
                .onSubmit(commit)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(naming.renaming == nil ? "Save" : "Rename", action: commit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .onAppear {
            name = naming.renaming?.name ?? state.searchText.trimmingCharacters(in: .whitespaces)
        }
    }

    private func commit() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        dismiss()
        if let saved = naming.renaming {
            state.session.renameSavedSearch(saved, to: trimmed)
        } else {
            state.saveCurrentSearch(named: trimmed)
        }
    }
}
