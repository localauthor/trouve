import AppKit
import PDFKit
import Quartz
import TrouveCore

/// Keyboard actions: moving through the folder tree, folding, and moving between panes.
extension WindowState {
    /// Which pane the keyboard is in right now.
    func currentPane() -> Pane {
        if nsWindow?.firstResponder is NSText { return .search }   // typing in the search box
        // Clicked into a PDF: keys like Space and arrows belong to the PDF.
        var view = nsWindow?.firstResponder as? NSView
        while let current = view {
            if current is PDFView { return .preview }
            view = current.superview
        }
        return focusedPane == .sidebar ? .sidebar : .list
    }

    /// Esc (clear the search) and ↓ (into the list) while typing in the search box.
    /// Returns false for other keys, or when the keyboard is in another text field.
    func handleSearchBoxKey(_ event: NSEvent) -> Bool {
        guard let field = searchField, let editor = field.currentEditor(),
              nsWindow?.firstResponder === editor,
              event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return false }
        switch event.keyCode {
        case 53:   // Esc
            searchText = ""
            return true
        case 125:  // ↓
            if selection.isEmpty, let first = displayed.first { selection = [first.id] }
            requestFocus(.list)
            return true
        default:
            return false
        }
    }

    /// The next / previous file keys (⌃N / ⌃P) scroll the preview instead once you've clicked
    /// into it, and always in Reading View, where the file list is hidden. Returns false if
    /// `shortcut` isn't one of them, or the keyboard is somewhere they mean something else.
    func handlePreviewScrollKey(_ shortcut: Shortcut, from pane: Pane) -> Bool {
        let down: Bool
        if preferences.shortcuts(for: .nextFile).contains(shortcut) { down = true }
        else if preferences.shortcuts(for: .previousFile).contains(shortcut) { down = false }
        else { return false }
        if !previewHasKeyboard {
            guard readingView else { return false }
            switch pane {
            case .sidebar where sidebarShown: return false   // there they move through the folders
            case .search: return false                       // a text field keeps its keys
            default: break
            }
        }
        previewScrollView?.scrollByLines(down: down)
        return true   // even with nothing to scroll: never change files from here
    }

    /// Whether you've clicked into the PDF, the text or Quick Look.
    private var previewHasKeyboard: Bool {
        let responder = nsWindow?.firstResponder
        if let text = textFind.textView, text === responder { return true }
        var view = responder as? NSView
        while let current = view {
            if current is PDFView || current is QLPreviewView { return true }
            view = current.superview
        }
        return false
    }

    /// What scrolls in the preview: the PDF, the text, or Quick Look's own view if it has one.
    private var previewScrollView: NSScrollView? {
        // The find models keep their views weakly, so one that's gone from the window doesn't count.
        if let pdf = pdfFind.pdfView, pdf.window != nil { return pdf.documentView?.enclosingScrollView }
        if let text = textFind.textView, text.window != nil { return text.enclosingScrollView }
        func find<View: NSView>(_ type: View.Type, in view: NSView) -> View? {
            if let match = view as? View { return match }
            return view.subviews.lazy.compactMap { find(type, in: $0) }.first
        }
        guard let content = nsWindow?.contentView,
              let quickLook = find(QLPreviewView.self, in: content) else { return nil }
        return find(NSScrollView.self, in: quickLook)
    }

    /// Runs a keyboard action. Returns false if it doesn't apply right now
    /// (the key press then does whatever it normally does).
    func perform(_ action: ShortcutAction, from pane: Pane) -> Bool {
        switch action {
        case .folderDown, .nextFolder:
            moveFolderSelection(by: 1)
        case .folderUp, .previousFolder:
            moveFolderSelection(by: -1)
        case .unfold:
            unfoldSelectedFolder()
        case .fold:
            foldSelectedFolder()
        case .unfoldAll:
            guard let path = selectedFolderPath else { return true }
            session.tree.expandAll(under: path)
            session.refreshTree()
        case .foldAll:
            guard let path = selectedFolderPath else { return true }
            session.tree.collapseAll(under: path)
            session.refreshTree()
        case .parentFolder:
            goToParentFolder()
        case .allFiles:
            selectSidebar(.allFiles)
        case .focusSidebar:
            requestFocus(.sidebar)
        case .focusList:
            requestFocus(.list)
        case .nextPane, .previousPane:
            let order: [Pane] = [.sidebar, .list, .search]
            let index = order.firstIndex(of: pane) ?? 0
            let step = action == .nextPane ? 1 : order.count - 1
            requestFocus(order[(index + step) % order.count])
        case .nextFile:
            stepFileList(down: true)
        case .previousFile:
            stepFileList(down: false)
        case .quickLook:
            guard !selection.isEmpty else { return false }
            toggleQuickLook()
        case .rename:
            guard selection.count == 1 else { return false }
            beginRename(selection)
        case .trash:
            guard !selection.isEmpty else { return false }
            moveToTrash(selection)
        case .toggleSidebar, .showInfo, .readingView:
            return false   // menu items (see AppCommands)
        }
        return true
    }

    /// Moves the file selection up (-1) or down (+1) the list (used while Quick Look is open).
    func moveSelection(by offset: Int) {
        guard !displayed.isEmpty else { return }
        let current = displayed.firstIndex { selection.contains($0.id) } ?? -1
        let next = min(max(current + offset, 0), displayed.count - 1)
        selection = [displayed[next].id]
    }

    /// ⌃N / ⌃P in the file list: passed on to the list as ↓ / ↑, so it moves and
    /// scrolls exactly as it does with the arrow keys.
    private func stepFileList(down: Bool) {
        let arrow = down ? "\u{F701}" : "\u{F700}"
        if let window = nsWindow,
           let table = window.firstResponder as? NSTableView,
           let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function],
                                        timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: window.windowNumber, context: nil,
                                        characters: arrow, charactersIgnoringModifiers: arrow,
                                        isARepeat: false, keyCode: down ? 125 : 126) {
            table.keyDown(with: event)
        } else {
            moveSelection(by: down ? 1 : -1)
        }
    }

    /// ⌘F: the search box. When the keyboard is in the preview (you clicked into the PDF or
    /// text), the find box above it. In Reading View, where the results wouldn't show, also the
    /// find box; if the preview has none, Reading View ends and it's the search box again.
    func findOrSearch() {
        if !readingView {
            if keyboardInPreview && previewHasFindBox { findBoxRequest += 1 } else { requestFocus(.search) }
            return
        }
        if previewHasFindBox {
            findBoxRequest += 1
        } else {
            showSearchBox()
        }
    }

    /// Whether the keyboard is in the PDF, the text preview or the find box above them.
    private var keyboardInPreview: Bool {
        if findBoxFocused { return true }
        guard let responder = nsWindow?.firstResponder else { return false }
        return currentPane() == .preview || (textFind.textView.map { $0 === responder } ?? false)
    }

    /// ⌘L: the search box, always, also from the preview. In Reading View it
    /// ends that and searches All Folders.
    func goToSearchBox() {
        guard readingView else { return requestFocus(.search) }
        endReadingView(searching: .all)
    }

    /// ⌥⌘F: the search box, searching every database. Ends Reading View, which hides the results.
    func searchAllDatabases() {
        if readingView { return endReadingView(searching: .allDatabases) }
        scope = .allDatabases
        requestFocus(.search)
    }

    private func endReadingView(searching newScope: SearchScope) {
        // A BookOrbit list covers the files, so the results wouldn't show.
        if selectedBookOrbitList != nil { selectSidebar(.allFiles) }
        if scope != newScope { scope = newScope }   // setting it reads the list again, so only if it changes
        showSearchBox()
    }

    /// Ends Reading View, then puts the keyboard in the search box once the window has updated
    /// (the list and the full toolbar are back).
    private func showSearchBox() {
        if readingView { readingView = false }
        DispatchQueue.main.async { self.requestFocus(.search) }
    }

    /// Whether PreviewPane shows a find box: over a PDF, and over other files shown as text.
    private var previewHasFindBox: Bool {
        guard selectedBookOrbitList == nil, let item = selectedItem,
              !item.isFolder, !EbookShelves.isEbook(item),
              !FileContents.isOnlineOnly(item.url) else { return false }   // a Download button instead
        return item.url.pathExtension.lowercased() == "pdf" || preferences.previewAsText
    }

    func requestFocus(_ pane: Pane) {
        endRename(commit: true)   // you went elsewhere
        if pane != .search { typing = nil }   // moving the keyboard on purpose
        focusRequest = FocusRequest(pane: pane, serial: focusRequest.serial + 1)
    }

    /// The sidebar items in the order they appear on screen.
    var sidebarOrder: [SidebarItem] {
        [.allFiles] + SidebarSection.order(from: session.sectionOrder).flatMap { session.sidebarItems(in: $0) }
    }

    /// The tree row of the selected folder, if it's visible.
    var selectedRow: SidebarRow? {
        guard let path = selectedFolderPath else { return nil }
        return session.folderRows.first { $0.path == path }
    }

    func moveFolderSelection(by offset: Int) {
        let order = sidebarOrder
        let current = order.firstIndex(of: sidebarAnchor) ?? 0
        let next = min(max(current + offset, 0), order.count - 1)
        selectSidebar(order[next])
    }

    /// → : unfold the folder; if it's already unfolded, step into its first subfolder.
    func unfoldSelectedFolder() {
        guard let row = selectedRow, row.hasChildren else { return }
        if row.isExpanded {
            if let first = session.tree.children(of: row.path).first { selectSidebar(.folder(first)) }
        } else {
            session.tree.setExpanded(row.path, true)
            session.refreshTree()
        }
    }

    /// ← : fold the folder; if it's already folded (or has no subfolders), go to its parent.
    func foldSelectedFolder() {
        guard let row = selectedRow else { return }
        if row.isExpanded {
            session.tree.setExpanded(row.path, false)
            session.refreshTree()
        } else if !row.isRoot {
            selectSidebar(.folder(row.parentPath))
        }
    }

    func goToParentFolder() {
        guard let path = selectedFolderPath, !session.folders.contains(where: { $0.path == path }) else { return }
        selectSidebar(.folder((path as NSString).deletingLastPathComponent))
    }

    /// Clicking a folder's triangle. Folding a folder that contains selected subfolders
    /// selects the folder itself instead (its file list includes theirs).
    func toggleExpanded(_ row: SidebarRow) {
        if row.isExpanded {
            session.tree.setExpanded(row.path, false)
            let hidden = sidebarSelection.filter { item in
                if case .folder(let path) = item { return path.hasPrefix(row.path + "/") }
                return false
            }
            if !hidden.isEmpty {
                sidebarSelection = sidebarSelection.subtracting(hidden).union([.folder(row.path)])
            }
        } else {
            session.tree.setExpanded(row.path, true)
        }
        session.refreshTree()
    }
}
