import SwiftUI

/// The main window: sidebar | file list + preview.
/// The preview sits to the right of the list or below it ("Preview Below"),
/// and keeps the size you drag it to, even when nothing is selected.
struct ContentView: View {
    @Environment(WindowState.self) private var state
    /// Which pane has the keyboard. Shared with the sidebar and the file list.
    @FocusState private var focus: WindowState.Pane?
    /// The preview's size, remembered between launches.
    @AppStorage(DefaultsKey.previewWidth) private var previewWidth = 380.0
    @AppStorage(DefaultsKey.previewHeight) private var previewHeight = 300.0
    /// The sidebar as you left it, so Reading View can hide it and bring it back the same.
    @State private var columns = NavigationSplitViewVisibility.automatic
    @State private var columnsBeforeReading: NavigationSplitViewVisibility?

    private var windowMenuTitle: String {
        "\(state.title) — \(state.session.displayName)"
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView(focus: $focus)
                .navigationSplitViewColumnWidth(min: 150, ideal: 220, max: 360)
        } detail: {
            ZStack {
                PreviewSplit(below: state.preferences.previewBelow, listHidden: state.readingView,
                             previewSize: state.preferences.previewBelow ? $previewHeight : $previewWidth) {
                    FileListView(focus: $focus)
                } preview: {
                    PreviewPane()
                }
                // A BookOrbit list covers the files and preview (they stay, so coming back is quick;
                // nothing is selected meanwhile: see `sidebarSelectionChanged`).
                .opacity(state.selectedBookOrbitList == nil ? 1 : 0)
                .allowsHitTesting(state.selectedBookOrbitList == nil)
                if let list = state.selectedBookOrbitList {
                    BookOrbitBrowser(listID: list)
                }
            }
        }
        .background(WindowFinder { state.nsWindow = $0 })
        // View ▸ Hide/Show Sidebar (⌃⌥S) flips this; dragging the divider closed flips it back.
        .onChange(of: state.sidebarHidden) {
            guard !state.readingView else { return }
            withAnimation { columns = state.sidebarHidden ? .detailOnly : .all }
        }
        .onChange(of: columns) {
            // The toolbar's sidebar button changes only `columns`, in Reading View too.
            if state.readingView {
                state.readingSidebarShown = columns != .detailOnly
            } else {
                state.sidebarHidden = columns == .detailOnly
            }
        }
        .onChange(of: state.readingSidebarShown) {
            guard state.readingView else { return }
            withAnimation { columns = state.readingSidebarShown ? .all : .detailOnly }
        }
        // Reading View hides the sidebar; leaving it puts the sidebar back as it was.
        .onChange(of: state.readingView) {
            state.readingSidebarShown = false
            state.readingInfoShown = false
            if state.readingView {
                columnsBeforeReading = columns
                withAnimation { columns = .detailOnly }
            } else {
                withAnimation { columns = columnsBeforeReading ?? .automatic }
                columnsBeforeReading = nil
            }
        }
        // The Window menu lists each window as "<Folder> — <Database>". (SwiftUI sets the entry
        // from the title when the title changes, so this runs after it.)
        .onChange(of: windowMenuTitle, initial: true) { _, title in
            DispatchQueue.main.async {
                guard let window = state.nsWindow else { return }
                NSApp.changeWindowsItem(window, title: title, filename: false)
            }
        }
        .focusedSceneValue(\.windowState, state)
        .onChange(of: focus) { state.focusedPane = focus }
        .onChange(of: state.focusRequest) { focus = state.focusRequest.pane }
        .sheet(item: Bindable(state).databaseSheet) { sheet in
            switch sheet {
            case .new: NewDatabaseSheet()
            case .manage: ManageDatabasesSheet()
            }
        }
        .alert("Something went wrong",
               isPresented: Binding(get: { state.errorMessage != nil }, set: { if !$0 { state.errorMessage = nil } })) {
            Button("OK") { state.errorMessage = nil }
        } message: {
            Text(state.errorMessage ?? "")
        }
        .alert("Couldn’t open the book",
               isPresented: Binding(get: { BookOrbit.shared.openProblem != nil }, set: { if !$0 { BookOrbit.shared.openProblem = nil } })) {
            Button("OK") { BookOrbit.shared.openProblem = nil }
        } message: {
            Text(BookOrbit.shared.openProblem ?? "")
        }
    }
}

/// The file list and the preview, side by side or one above the other, with a
/// divider you can drag. The preview keeps a fixed size; the list gets the rest.
private struct PreviewSplit<ListContent: View, Preview: View>: View {
    let below: Bool
    /// Reading View: the preview takes all the room. The list stays (hidden, at no size), so
    /// coming back doesn't rebuild its table.
    var listHidden = false
    @Binding var previewSize: Double
    @ViewBuilder let list: ListContent
    @ViewBuilder let preview: Preview

    private let minimumPreview = 140.0
    private let minimumList = 200.0
    /// The size while the divider is being dragged; saved to `previewSize` when the drag ends,
    /// so settings are written once per drag rather than on every mouse move.
    @State private var dragSize: Double?
    @State private var sizeAtDragStart: Double?
    /// True while a drag is under way. A gesture state, so SwiftUI resets it even when the
    /// drag is cancelled (no `onEnded` then), and the resize cursor can't get stuck.
    @GestureState private var dragging = false
    /// Whether we pushed the resize cursor (so every push gets exactly one pop).
    @State private var cursorPushed = false
    @State private var hovering = false

    var body: some View {
        GeometryReader { space in
            let total = below ? space.size.height : space.size.width
            let size = listHidden ? total
                : min(max(dragSize ?? previewSize, minimumPreview), max(total - minimumList, minimumPreview))
            if below {
                VStack(spacing: 0) {
                    list.frame(maxWidth: .infinity, maxHeight: listHidden ? 0 : .infinity)
                        .opacity(listHidden ? 0 : 1)
                        .allowsHitTesting(!listHidden)
                    if !listHidden { divider }
                    preview.frame(maxWidth: .infinity).frame(height: size)
                }
            } else {
                HStack(spacing: 0) {
                    list.frame(maxWidth: listHidden ? 0 : .infinity, maxHeight: .infinity)
                        .opacity(listHidden ? 0 : 1)
                        .allowsHitTesting(!listHidden)
                    if !listHidden { divider }
                    preview.frame(maxHeight: .infinity).frame(width: size)
                }
            }
        }
        .coordinateSpace(name: "previewSplit")
    }

    /// A thin line with a wider invisible grip, showing the resize cursor on hover.
    private var divider: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(width: below ? nil : 1, height: below ? 1 : nil)
            .overlay {
                Color.clear
                    .frame(width: below ? nil : 8, height: below ? 8 : nil)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        hovering = inside
                        updateCursor()
                    }
                    .onDisappear {
                        hovering = false
                        dragSize = nil
                        sizeAtDragStart = nil
                        updateCursor()
                    }
                    .onChange(of: dragging) {
                        if !dragging { endDrag() }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .named("previewSplit"))
                            .updating($dragging) { _, dragging, _ in dragging = true }
                            .onChanged { drag in
                                let start = sizeAtDragStart ?? previewSize
                                sizeAtDragStart = start
                                // Dragging up / left makes the preview bigger.
                                let moved = below ? drag.translation.height : drag.translation.width
                                dragSize = max(start - moved, minimumPreview)
                            }
                            .onEnded { _ in endDrag() }
                    )
            }
    }

    /// Saves the size the divider was dragged to (once per drag), and puts the cursor back.
    /// Runs when the drag ends and again when `dragging` resets (the only call if it was cancelled).
    private func endDrag() {
        if let dragSize { previewSize = dragSize }
        dragSize = nil
        sizeAtDragStart = nil
        updateCursor()
    }

    /// Shows the resize cursor while the mouse is over the divider or dragging it.
    private func updateCursor() {
        let wanted = hovering || sizeAtDragStart != nil
        if wanted && !cursorPushed {
            (below ? NSCursor.resizeUpDown : NSCursor.resizeLeftRight).push()
            cursorPushed = true
        } else if !wanted && cursorPushed {
            NSCursor.pop()
            cursorPushed = false
        }
    }
}

/// Tells us which macOS window the SwiftUI view ended up in.
private struct WindowFinder: NSViewRepresentable {
    let found: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { found(view.window) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { found(view.window) }
    }
}
