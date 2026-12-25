import os
import SwiftUI
import UniformTypeIdentifiers
import TrouveCore

/// Middle pane: the sortable file list, the search box and the status bar.
struct FileListView: View {
    @Environment(WindowState.self) private var state
    /// Which pane has the keyboard (owned by ContentView).
    var focus: FocusState<WindowState.Pane?>.Binding
    @State private var dropTargeted = false
    /// The list's width: a narrow window gets a shorter search field, so it stays in the toolbar.
    @State private var listWidth: CGFloat = 1000
    /// Which columns are shown, and in what order (right-click the header; drag to reorder).
    @State private var columns = FileListView.savedColumns()
    @AppStorage(DefaultsKey.shelfCovers) private var shelfCovers = true

    var body: some View {
        @Bindable var state = state
        // Read here, not in NameCell: table cells (and a dragged column's image) don't
        // reliably get the environment, so a cell reading WindowState from it can crash.
        let showExcerpts = state.preferences.showSearchExcerpts
        Group {
            // A reading shelf can show covers instead (see Reading.swift).
            if let shelf = state.shownShelf, shelfCovers {
                CoverGrid(focus: focus, shelf: shelf)
            } else {
                Table(of: FileItem.self, selection: $state.selection, sortOrder: $state.sortOrder,
                      columnCustomization: $columns) {
                    TableColumn("Name", value: \.name) { item in
                        NameCell(item: item, showExcerpt: showExcerpts)
                    }
                    .width(min: 120, ideal: ColumnDefaults.name)
                    .customizationID("name")
                    .disabledCustomizationBehavior(.visibility)

                    // The last two folders it's in, to tell copies with the same name apart.
                    TableColumn("Folder", value: \.place) { item in
                        Text(item.place).foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                    .width(min: 60, ideal: ColumnDefaults.folder)
                    .customizationID("folder")

                    // How many times the search words occur in the file's text. Most first on
                    // the first click. Empty when not searching.
                    TableColumn("Hits", sortUsing: KeyPathComparator(\FileItem.hitsSortKey, order: .reverse)) { item in
                        Text(verbatim: item.shortHits)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .width(min: 36, ideal: ColumnDefaults.hits, max: ColumnDefaults.hits)
                    .customizationID("hits")

                    TableColumn("Kind", value: \.shortKind) { item in
                        Text(item.shortKind).foregroundStyle(.secondary)
                            .lineLimit(1)
                            .help(item.kind)
                    }
                    .width(min: 40, ideal: ColumnDefaults.kind, max: ColumnDefaults.kind)
                    .customizationID("kind")

                    TableColumn("Date Modified", value: \.modified) { item in
                        // The day; the time is in the tooltip.
                        Text(item.modified, format: .dateTime.year().month(.abbreviated).day())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .help(item.modified.formatted(date: .long, time: .shortened))
                    }
                    .width(min: 70, ideal: ColumnDefaults.date, max: ColumnDefaults.date)
                    .customizationID("modified")

                    TableColumn("Date Added", value: \.added) { item in
                        // The day; the time is in the tooltip.
                        Text(item.added, format: .dateTime.year().month(.abbreviated).day())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .help(item.added.formatted(date: .long, time: .shortened))
                    }
                    .width(min: 70, ideal: ColumnDefaults.date, max: ColumnDefaults.date)
                    .customizationID("added")

                    TableColumn("Tags", value: \.tagsText) { item in
                        Text(item.tagsText).foregroundStyle(.secondary)
                    }
                    .width(min: 40, ideal: ColumnDefaults.tags)
                    .customizationID("tags")
                } rows: {
                    // Rows can be dragged to Finder, the Desktop, Mail or any other app.
                    // (Dropping on Finder works as in Finder: what happens to the file is up to Finder.)
                    if let shelf = state.shownShelf {
                        // A shelf in your order: drag rows (or files from Finder) between others.
                        ForEach(state.shownFiles) { item in
                            TableRow(item)
                                .itemProvider { EbookShelves.isEbook(item) ? EbookShelves.dragProvider(for: item) : NSItemProvider(contentsOf: item.url) }
                        }
                        .onInsert(of: [.fileURL, .utf8PlainText, .plainText]) { index, providers in
                            let rows = state.shownFiles
                            if loadBookIDs(providers, then: { ids in
                                state.placeBooks(ids, on: shelf, before: index < rows.count ? rows[index].path : nil)
                            }) { return }
                            _ = loadFileURLs(providers) { urls in
                                state.placeFiles(at: urls, on: shelf, before: index < rows.count ? rows[index].path : nil)
                            }
                        }
                    } else {
                        ForEach(state.displayed) { item in
                            TableRow(item)
                                .itemProvider { EbookShelves.isEbook(item) ? EbookShelves.dragProvider(for: item) : NSItemProvider(contentsOf: item.url) }
                        }
                    }
                }
                // Widths aren't kept by `columns`, so they're saved separately (see ColumnWidths.swift).
                // Before `.id`, so a rebuilt table gets its widths back too.
                .background(ColumnWidthKeeper(customization: columns))
                // A fresh identity after a big change: rebuilding is much faster than diffing.
                // Likewise on going to or from a shelf, whose rows come from another list.
                .id([String(state.tableGeneration), state.shownShelf?.id ?? ""])
                .focused(focus, equals: .list)
                .onChange(of: columns) { _, new in
                    UserDefaults.standard.set(try? JSONEncoder().encode(new), forKey: DefaultsKey.fileListColumns)
                }
                .contextMenu(forSelectionType: Int64.self) { ids in
                    if !ids.isEmpty {
                        let onlyEbooks = state.onlyEbooks(ids)
                        Button(onlyEbooks ? BookOrbit.shared.openTitle : "Open") { state.open(ids) }
                        if !onlyEbooks {
                            Button("Reveal in Finder") { state.revealInFinder(ids) }
                            Button("Reveal in Sidebar") { state.revealInSidebar(ids) }
                                .disabled(ids.count != 1)
                            Button("Quick Look") { state.selection = ids; state.toggleQuickLook() }
                            Divider()
                            Button("Rename…") { state.beginRename(ids) }
                                .disabled(ids.count != 1)
                            if !state.onlyFolders(ids) { Button("Tags…") { state.beginEditingTags(ids) } }
                            if state.hasPDF(ids) { Button("Copy Highlights and Notes") { state.copyHighlights(ids) } }
                            if ids.count == 1, state.hasPDF(ids), let url = state.fileURLs(ids).first {
                                Button("Edit Page Labels…") { PageLabelsWindow.shared.open(url) }
                            }
                            QuickActionsMenu(urls: state.fileURLs(ids))
                        }
                        ReadingMenu(state: state, ids: ids)
                        if !onlyEbooks {
                            Divider()
                            Button("Move to Trash") { state.moveToTrash(ids) }
                        }
                    }
                } primaryAction: { ids in
                    state.open(ids)   // double-click
                }
            }
        }
        // Files dropped here from Finder are moved or copied into the selected folder (see FileDrop.swift),
        // or put on the shelf shown.
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            let held = NSEvent.modifierFlags
            let action = DropAction(option: held.contains(.option), command: held.contains(.command))
            let group = DispatchGroup()
            let urls = OSAllocatedUnfairLock(initialState: [URL]())   // filled in on other threads
            for provider in providers {
                group.enter()
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url, url.isFileURL { urls.withLock { $0.append(url) } }
                    group.leave()
                }
            }
            group.notify(queue: .main) {
                let dropped = urls.withLock { $0 }
                if let shelf = state.shownShelf {
                    state.placeFiles(at: dropped, on: shelf)
                } else {
                    state.dropFiles(dropped, action: action)
                }
            }
            return true
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.accentColor, lineWidth: 2)
                    .padding(2)
                    .allowsHitTesting(false)
            }
        }
        // Space, Return and ⌘⌫ are handled by KeyboardRouter (see Settings ▸ Shortcuts).
        .safeAreaInset(edge: .bottom, spacing: 0) {
            StatusBar(status: state.session.indexStatus)
        }
        .background(GeometryReader { space in
            Color.clear
                .onAppear { listWidth = space.size.width }
                .onChange(of: space.size.width) { listWidth = space.size.width }
        })
        .navigationTitle(state.title)
        .navigationSubtitle(state.session.displayName)
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button { state.goBack() } label: { Label("Back", systemImage: "chevron.left") }
                    .disabled(!state.fileHistory.canGoBack)
                    .help("Back to the previous file (⌘[)")
                Button { state.goForward() } label: { Label("Forward", systemImage: "chevron.right") }
                    .disabled(!state.fileHistory.canGoForward)
                    .help("Forward to the next file (⌘])")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                // Recently Added / Modified: how far back "recently" goes.
                if state.selectedSmartItem == .recentlyAdded || state.selectedSmartItem == .recentlyModified {
                    Picker("Recent", selection: Bindable(state.session).recentDays) {
                        ForEach(DatabaseSession.recentDaysChoices, id: \.self) { Text("\($0) days").tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .help("How far back to look")
                }
                if state.shownShelf != nil { ShelfViewPicker() }
                searchField
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    state.readingView.toggle()
                } label: {
                    Label("Reading View", systemImage: state.readingView ? "eyeglasses.slash" : "eyeglasses")
                }
                .help(state.readingView ? "Show the sidebar, list and details again (⌃⌥R)"
                                        : "Only the preview: hide the sidebar, list and details (⌃⌥R)")
            }
            // At the far right, the counterpart of the sidebar button on the left.
            ToolbarItem(placement: .primaryAction) {
                Button {
                    state.infoShown.toggle()
                } label: {
                    Label(state.infoShown ? "Hide Info" : "Show Info",
                          systemImage: state.preferences.previewBelow ? "sidebar.right" : "rectangle.bottomthird.inset.filled")
                }
                .help(state.infoShown ? "Hide the file's details (⌃⌥I)" : "Show the file's details (⌃⌥I)")
            }
        }
        .sheet(item: $state.renameTarget) { item in
            RenameSheet(item: item)
                .environment(state)
        }
        .sheet(item: $state.tagEditTarget) { edit in
            TagEditorSheet(edit: edit)
                .environment(state)
        }
        .sheet(item: $state.savedSearchNaming) { naming in
            SavedSearchNameSheet(naming: naming)
                .environment(state)
        }
        .sheet(item: $state.fileDropRequest) { request in
            FileDropSheet(request: request)
                .environment(state)
        }
        .sheet(item: $state.smartFolderEditing) { folder in
            SmartFolderSheet(folder: folder, isNew: !state.session.smartFolders.contains { $0.id == folder.id })
                .environment(state)
        }
    }

    private var searchField: some View {
        SearchBox(focus: focus, listWidth: listWidth)
    }
}

/// The search box in the toolbar: a real Mac search field (`NSSearchField`), with the
/// search menu and the save-search button around it.
///
/// It's an AppKit field so the window can put the keyboard in it directly (⌘F): SwiftUI
/// won't move the keyboard into a toolbar text field, and setting its focus state does nothing.
private struct SearchBox: View {
    @Environment(WindowState.self) private var state
    var focus: FocusState<WindowState.Pane?>.Binding
    let listWidth: CGFloat

    var body: some View {
        @Bindable var state = state
        return HStack(spacing: 4) {
            SearchMenu()
            SearchField(text: $state.searchText, prompt: state.searchPrompt,
                        onSubmit: { state.rememberCurrentSearch() },
                        onDownArrow: {
                            if state.selection.isEmpty, let first = state.displayed.first {
                                state.selection = [first.id]
                            }
                            focus.wrappedValue = .list
                        })
                .help("Search (⌘F or ⌘L)")
                .onChange(of: state.focusRequest, initial: false) {
                    if state.focusRequest.pane == .search { state.focusSearchField() }
                }
            if state.isSearching {
                Button {
                    state.beginSavingSearch()
                } label: {
                    Image(systemName: state.session.savedSearches.contains(where: state.isShowing) ? "bookmark.fill" : "bookmark")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Save this search in the sidebar (⌘S)")
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
        // A width worked out from the list's: the toolbar doesn't squeeze a flexible field, it
        // moves it into the » menu. The rest of the toolbar takes about 350 points.
        .frame(width: min(max(listWidth - 350, 80), 280))
    }
}

/// An `NSSearchField` without its own frame or magnifying glass (`SearchMenu` is the
/// magnifying glass), keeping its clear button. The window holds on to it (`WindowState.searchField`)
/// to put the keyboard in it and to keep it there while you type (see SearchTypingGuard.swift).
private struct SearchField: NSViewRepresentable {
    @Binding var text: String
    let prompt: String
    let onSubmit: () -> Void
    let onDownArrow: () -> Void
    @Environment(WindowState.self) private var state

    func makeNSView(context: Context) -> NSSearchField {
        let field = ToolbarSearchField()
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.sendsSearchStringImmediately = true
        (field.cell as? NSSearchFieldCell)?.searchButtonCell = nil
        // The field sends its action when the clear button empties it, which doesn't count
        // as editing the text (`controlTextDidChange`). The button's own action is left alone.
        field.target = context.coordinator
        field.action = #selector(Coordinator.textChanged(_:))
        field.delegate = context.coordinator
        field.setAccessibilityLabel("Search")
        state.searchField = field
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.parent = self
        // Only when it differs: setting it while you type would move the cursor to the end.
        if field.stringValue != text { field.stringValue = text }
        if field.placeholderString != prompt { field.placeholderString = prompt }
        if state.searchField !== field { state.searchField = field }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: SearchField
        init(parent: SearchField) { self.parent = parent }

        func controlTextDidChange(_ note: Notification) {
            if let field = note.object as? NSSearchField { textChanged(field) }
        }

        @objc func textChanged(_ field: NSSearchField) {
            if parent.text != field.stringValue { parent.text = field.stringValue }
        }

        /// Return saves the search to Recent Searches; ↓ goes into the list; Esc clears it.
        /// (Esc and ↓ usually get to KeyboardRouter first: see `handleSearchBoxKey`.)
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                parent.onSubmit()
            case #selector(NSResponder.moveDown(_:)):
                parent.onDownArrow()
            case #selector(NSResponder.cancelOperation(_:)):
                parent.text = ""
            default:
                return false
            }
            return true
        }
    }
}

/// Without its frame, a search field's text editor covers the whole field, clear button
/// included, so clicks on the button only moved the cursor. This keeps the editor beside it.
private final class ToolbarSearchField: NSSearchField {
    override class var cellClass: AnyClass? {
        get { ToolbarSearchFieldCell.self }
        set {}
    }
}

private final class ToolbarSearchFieldCell: NSSearchFieldCell {
    override func edit(withFrame rect: NSRect, in view: NSView, editor: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: searchTextRect(forBounds: rect), in: view, editor: editor,
                   delegate: delegate, event: event)
    }

    override func select(withFrame rect: NSRect, in view: NSView, editor: NSText, delegate: Any?,
                         start: Int, length: Int) {
        super.select(withFrame: searchTextRect(forBounds: rect), in: view, editor: editor,
                     delegate: delegate, start: start, length: length)
    }
}

extension FileItem {
    /// The Kind column: "pdf", "org", "html", the file's extension as in a type: search, and
    /// "ebook" for a BookOrbit book. (Details and the tooltip have the full kind, like "PDF document".)
    var shortKind: String {
        if EbookShelves.isEbook(self) { return "ebook" }
        if isFolder { return "folder" }
        let ext = (path as NSString).pathExtension
        return (ext.isEmpty ? kind : ext).lowercased()
    }

    /// The Hits column, in four characters at most: "1234", "12k". Empty without hits.
    var shortHits: String {
        guard let hits, hits > 0 else { return "" }
        return hits < 10_000 ? String(hits) : "\(hits / 1000)k"
    }

    /// The folder it's in, as the last two folder names (or "BookOrbit", for an ebook).
    var place: String {
        if EbookShelves.isEbook(self) { return "BookOrbit" }
        let folder = (path as NSString).deletingLastPathComponent
        return folder.split(separator: "/").suffix(2).joined(separator: " ▸ ")
    }
}

/// File icon, name and (when searching) a snippet with the matches highlighted.
private struct NameCell: View {
    let item: FileItem
    /// Whether to show the search snippet (passed in: cells mustn't read the environment).
    let showExcerpt: Bool

    var body: some View {
        HStack(spacing: 6) {
            if EbookShelves.isEbook(item) {
                Image(systemName: "book.closed")
                    .frame(width: 16, height: 16)
                    .foregroundStyle(.secondary)
            } else if item.isFolder {
                Image(nsImage: NSWorkspace.shared.icon(for: .folder))
                    .resizable()
                    .frame(width: 16, height: 16)
            } else {
                Image(nsImage: IconCache.icon(for: item.path))
                    .resizable()
                    .frame(width: 16, height: 16)
            }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(item.name).lineLimit(1)
                    // Searching all databases: which ones the file is in.
                    ForEach(item.databases, id: \.self) { name in
                        Text(name)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(.quaternary, in: Capsule())
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                .accessibilityElement(children: .combine)
                if showExcerpt, let snippet = item.snippet {
                    Text(snippet)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .help(item.path)
    }
}

/// Bottom bar: indexing progress and the number of items.
private struct StatusBar: View {
    @Environment(WindowState.self) private var state
    /// The only view that watches indexing progress (see `IndexStatus`).
    let status: IndexStatus

    var body: some View {
        HStack(spacing: 8) {
            if let progress = status.progress {
                if progress.total == 0 {
                    ProgressView().controlSize(.small)
                    Text("Looking for changes…")
                } else if progress.done == progress.total && progress.largeLeft > 0 {
                    ProgressView().controlSize(.small)
                    Text(progress.largeLeft == 1 ? "Reading 1 large PDF in full…"
                                                 : "Reading \(progress.largeLeft) large PDFs in full…")
                } else {
                    ProgressView(value: Double(progress.done), total: Double(progress.total))
                        .frame(width: 140)
                    Text("Indexing \(progress.done.formatted()) of \(progress.total.formatted())…"
                         + (progress.largeLeft > 0 ? (progress.largeLeft == 1 ? " (1 large PDF later)" : " (\(progress.largeLeft) large PDFs later)") : ""))
                }
            } else if status.compacting {
                ProgressView().controlSize(.small)
                Text("Compacting the index…")
            }
            if let transfer = FileTransfers.shared.status {
                ProgressView().controlSize(.small)
                Text(transfer).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if let problem = status.problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(problem)
            }
            if let problem = state.searchProblem {
                Text(problem).foregroundStyle(.red)
            } else {
                if state.searchWasCut {
                    Text("Only the first \(IndexDatabase.listLimit.formatted()) matching files are listed")
                        .help("More files match. Add a word, or click a folder in the sidebar, to narrow the search.")
                }
                Text(state.displayed.count == 1 ? "1 item" : "\(state.displayed.count.formatted()) items")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.bar)
    }
}

/// The little window that asks for a new name.
private struct RenameSheet: View {
    @Environment(WindowState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let item: FileItem
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename “\(item.name)”").font(.headline)
            TextField("Name", text: $name)
                .frame(width: 340)
                .onSubmit(commit)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Rename", action: commit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .onAppear { name = item.name }
    }

    private func commit() {
        dismiss()
        state.rename(item, to: name)
    }
}

/// Remembers one icon per file extension, so the list scrolls smoothly.
@MainActor
enum IconCache {
    private static var icons: [String: NSImage] = [:]

    static func icon(for path: String) -> NSImage {
        let ext = (path as NSString).pathExtension.lowercased()
        if let icon = icons[ext] { return icon }
        let icon = NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data)
        icons[ext] = icon
        return icon
    }
}

extension FileListView {
    /// The column layout saved last time, or the default (every column, in its usual order).
    static func savedColumns() -> TableColumnCustomization<FileItem> {
        guard let data = UserDefaults.standard.data(forKey: DefaultsKey.fileListColumns),
              let saved = try? JSONDecoder().decode(TableColumnCustomization<FileItem>.self, from: data)
        else { return TableColumnCustomization() }
        return saved
    }
}
