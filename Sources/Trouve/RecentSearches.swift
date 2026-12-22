import SwiftUI

/// Recent searches, like Safari's: kept once you've stopped typing for a moment, or pressed
/// Return, or opened a result. Typing "landsc" then "landscape" keeps only "landscape".
extension WindowState {
    static let recentSearchLimit = 10

    /// Called on every change of the search text; remembers it once it has settled.
    func noteSearchForRecents() {
        pendingRecent?.cancel()
        let text = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let work = DispatchWorkItem { [weak self] in self?.rememberSearch(text) }
        pendingRecent = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }

    /// Keeps `text` at the top of the recent searches now (Return, or a result was opened).
    func rememberCurrentSearch() {
        pendingRecent?.cancel()
        rememberSearch(searchText.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func rememberSearch(_ text: String) {
        guard !text.isEmpty else { return }
        var list = preferences.recentSearches.filter { $0.caseInsensitiveCompare(text) != .orderedSame }
        // Still typing the same search: replace it rather than keep both.
        if let top = list.first, text.lowercased().hasPrefix(top.lowercased()) || top.lowercased().hasPrefix(text.lowercased()),
           Date().timeIntervalSince(lastRecentAt) < 30 {
            list.removeFirst()
        }
        list.insert(text, at: 0)
        preferences.recentSearches = Array(list.prefix(Self.recentSearchLimit))
        lastRecentAt = Date()
    }

    func clearRecentSearches() {
        preferences.recentSearches = []
    }

    /// The search box's placeholder says where it searches.
    var searchPrompt: String {
        if scope == .current, let item = selectedSmartItem, let name = session.smartTitle(item) {
            return "Search in \(name)"
        }
        if scope == .current, let paths = selectedFolderPaths {
            return paths.count == 1 ? "Search in \((paths[0] as NSString).lastPathComponent)"
                                    : "Search in \(paths.count) Folders"
        }
        if scope == .allDatabases { return "Search All Databases" }
        return "Search All Folders"
    }
}

/// The magnifying glass in the search box: where to search, and recent searches.
struct SearchMenu: View {
    @Environment(WindowState.self) private var state
    @State private var showingSyntax = false

    var body: some View {
        Menu {
            Section("Search In") {
                scopeButton(.all, "All Folders")
                scopeButton(.current, currentTitle)
                    .disabled(!hasCurrent)
                scopeButton(.allDatabases, "All Databases")
            }
            Section("Recent Searches") {
                if state.preferences.recentSearches.isEmpty {
                    Text("No Recent Searches")
                } else {
                    ForEach(state.preferences.recentSearches, id: \.self) { text in
                        Button(text) {
                            state.searchText = text
                            state.rememberCurrentSearch()
                        }
                    }
                }
            }
            if !state.preferences.recentSearches.isEmpty {
                Divider()
                Button("Clear Recent Searches") { state.clearRecentSearches() }
            }
            Divider()
            Button("Search Syntax…") { showingSyntax = true }
        } label: {
            HStack(spacing: 1) {
                Image(systemName: "magnifyingglass")
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
            }
            .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Where to search, recent searches, and search syntax")
        .popover(isPresented: $showingSyntax, arrowEdge: .bottom) {
            SearchSyntaxSheet()
        }
        .focusedSceneValue(\.searchSyntaxShown, $showingSyntax)
    }

    /// A folder or a smart folder is selected in the sidebar.
    private var hasCurrent: Bool {
        state.selectedFolderPaths != nil || state.selectedSmartItem != nil
    }

    private var currentTitle: String {
        if let item = state.selectedSmartItem, let name = state.session.smartTitle(item) { return "This Smart Folder (\(name))" }
        if let paths = state.selectedFolderPaths {
            return paths.count == 1 ? "This Folder (\((paths[0] as NSString).lastPathComponent))" : "These \(paths.count) Folders"
        }
        return "This Folder"
    }

    private func scopeButton(_ scope: WindowState.SearchScope, _ title: String) -> some View {
        Button {
            state.scope = scope
        } label: {
            // "This Folder" with nothing selected searches all folders.
            let shown = state.scope == .current && !hasCurrent ? .all : state.scope
            if shown == scope {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }
}
