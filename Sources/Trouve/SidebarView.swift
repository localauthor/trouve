import SwiftUI
import TrouveCore

/// Left pane: "All Files" and the watched folders as a tree you can fold and unfold.
/// Saved searches are listed underneath. Folders dragged in from Finder are added to the list.
struct SidebarView: View {
    @Environment(WindowState.self) private var state
    var focus: FocusState<WindowState.Pane?>.Binding
    @State private var dropTargeted = false

    /// The sections that have something to show, in the order you put them in.
    private var visibleSections: [SidebarSection] {
        SidebarSection.order(from: state.session.sectionOrder).filter { state.session.isShown($0) }
    }

    var body: some View {
        ScrollViewReader { scroller in
            List(selection: Binding(get: { state.sidebarSelection }, set: { state.sidebarPicked($0) })) {
                // Everything in this database. No heading: the database row above names it.
                Label("All Files", systemImage: "tray.full")
                    .tag(SidebarItem.allFiles)
                ForEach(visibleSections) { section in
                    sectionView(section)
                }
            }
            .listStyle(.sidebar)
            // Folders dropped here (from Finder) are watched. Files are never moved.
            .dropDestination(for: URL.self) { urls, _ in
                state.addFolders(urls: urls)
            } isTargeted: { dropTargeted = $0 }
            .overlay {
                if dropTargeted {
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.accentColor, lineWidth: 2)
                        .padding(4)
                        .allowsHitTesting(false)
                }
            }
            .focused(focus, equals: .sidebar)
            // A shelf clicked during a search is shown: the search is cleared (otherwise
            // you'd see only the books on it that match).
            .onChange(of: state.sidebarSelection) { old, new in
                guard state.isSearching, case .tag(let tag)? = new.subtracting(old).first,
                      ShelfSettings.shared.usable.isShelfTag(tag) else { return }
                state.searchText = ""
            }
            // Keep the selected folder in view when it's changed with the keyboard.
            .onChange(of: state.sidebarSelection) {
                if let path = state.selectedFolderPath, let row = state.session.folderRows.first(where: { $0.path == path }) {
                    scroller.scrollTo(row.id)
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            DatabaseSwitcher()
                .padding(.horizontal, 10)
                .padding(.top, 2)
                .padding(.bottom, 6)
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button {
                    state.addFolders()
                } label: {
                    Label("Add Folder", systemImage: "plus")
                }
                .buttonStyle(.borderless)
                .help("Add a folder to watch (⇧⌘O)")
                Spacer()
            }
            .padding(8)
        }
    }

    @ViewBuilder private func sectionView(_ section: SidebarSection) -> some View {
        switch section {
        case .reading:
            // The shelves (Finder tags; see Reading.swift). Drop files on one to put them there.
            Section {
                ForEach(ShelfSettings.shared.usable) { shelf in
                    ShelfSidebarRow(shelf: shelf)
                        .tag(SidebarItem.tag(shelf.tag))
                }
            } header: {
                header(section) { EmptyView() }
            }
        case .bookOrbit:
            // Your BookOrbit lists (BookOrbitViews.swift). Clicking one shows its books as covers.
            Section {
                BookOrbitSidebarRows()
            } header: {
                header(section) { BookOrbitRefreshButton() }
            }
        case .smartFolders:
            Section {
                SmartFolderRows()
            } header: {
                header(section) {
                    Button {
                        state.smartFolderEditing = SmartFolder(name: "")
                    } label: {
                        Label("New Smart Folder", systemImage: "plus").labelStyle(.iconOnly)
                    }
                    .buttonStyle(.borderless)
                    .help("New Smart Folder")
                }
            }
        case .tags:
            // Right-click a tag to rename or delete it; drop files on it to tag them.
            // Folded by leaving its rows out, not with Section(isExpanded:): the app crashed once when
            // the header was clicked, in AppKit's code for that section's fold arrow (macOS 15.7,
            // a row already freed). It couldn't be reproduced, so this avoids that code.
            Section {
                if state.session.tagSectionExpanded {
                    ForEach(state.session.sidebarTags, id: \.self) { tag in
                        TagSidebarRow(tag: tag)   // (TagChips.swift)
                            .tag(SidebarItem.tag(tag))
                    }
                }
            } header: {
                header(section, isExpanded: Bindable(state.session).tagSectionExpanded) { EmptyView() }
            }
            .collapsible(false)   // no fold arrow from macOS next to ours
        case .folders:
            Section {
                ForEach(state.session.folderRows) { row in
                    FolderRowView(row: row)
                        .tag(SidebarItem.folder(row.path))
                        .moveDisabled(!row.isRoot)   // watched folders can be dragged into a new order
                }
                .onMove { state.session.moveFolderRows(from: $0, to: $1) }
                if state.session.folders.isEmpty {
                    Text("Click + or drag folders here")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                header(section) { EmptyView() }
            }
        case .savedSearches:
            Section {
                SavedSearchRows()
            } header: {
                header(section) { EmptyView() }
            }
        }
    }

    private func header<Accessory: View>(_ section: SidebarSection, isExpanded: Binding<Bool>? = nil,
                                         @ViewBuilder accessory: () -> Accessory) -> some View {
        MovableSectionHeader(section: section, orderRaw: Bindable(state.session).sectionOrder, visible: visibleSections,
                             isExpanded: isExpanded, accessory: accessory)
    }
}

/// One folder line: indentation, a fold/unfold triangle, and the name.
private struct FolderRowView: View {
    @Environment(WindowState.self) private var state
    let row: SidebarRow

    var body: some View {
        HStack(spacing: 3) {
            Color.clear.frame(width: CGFloat(row.depth) * 12, height: 1)
            Button {
                state.toggleExpanded(row)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(row.isExpanded ? 90 : 0))
                    .frame(width: 12, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(row.hasChildren ? 1 : 0)
            .disabled(!row.hasChildren)
            .accessibilityHidden(!row.hasChildren)
            .accessibilityLabel("\(row.isExpanded ? "Fold" : "Unfold") \(row.name)")
            Label(row.name, systemImage: "folder")
                .lineLimit(1)
        }
        .help(row.path)
        .contextMenu {
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: row.path)])
            }
            QuickActionsMenu(urls: [URL(fileURLWithPath: row.path, isDirectory: true)])
            if row.hasChildren {
                Divider()
                Button("Unfold Everything Inside") {
                    state.session.tree.expandAll(under: row.path)
                    state.session.refreshTree()
                }
                Button("Fold Everything Inside") {
                    state.session.tree.collapseAll(under: row.path)
                    state.session.refreshTree()
                }
            }
            if row.isRoot {
                Divider()
                Button("Remove from Sidebar") { state.session.removeFolder(path: row.path) }
            }
        }
    }
}
