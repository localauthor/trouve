import Foundation
import PDFKit
import TrouveCore

/// Back and Forward between the files you looked at (⌘[ and ⌘], and the toolbar's ‹ ›).
///
/// Each file you select is one step, with the list it was in (folders, search, scope) and,
/// for a PDF, the page you left it at. Going back selects the file again: in the list as it
/// is when the file is there, otherwise after putting back the list it was in; a PDF opens
/// at the page you left. Files you only pass through (arrowing down the list) aren't kept.
/// (Jumps inside one PDF have their own history: see PDFJumps.swift.)
struct FileHistory: Equatable {
    struct Step: Equatable {
        var path: String
        /// The list the file was in.
        var sidebar: Set<SidebarItem>
        var anchor: SidebarItem
        var searchText: String
        var scope: WindowState.SearchScope
        /// For a PDF: the page (0-based) you were on when you left it.
        var page: Int?
    }

    private(set) var steps: [Step] = []
    private(set) var index = -1
    /// When the current step was made by selecting a file (nil after Back or Forward).
    private var arrived: Date?

    /// A file shown for less than this before moving on is passed over.
    static let passingThrough: TimeInterval = 1.0
    static let limit = 200

    var canGoBack: Bool { index > 0 }
    var canGoForward: Bool { index < steps.count - 1 }
    var current: Step? { steps.indices.contains(index) ? steps[index] : nil }

    /// You selected a file: it becomes the newest step, and the steps you had gone back
    /// from are dropped (as in a browser).
    mutating func visit(_ step: Step, at now: Date = Date()) {
        if current?.path == step.path { return }
        if let arrived, index == steps.count - 1, now.timeIntervalSince(arrived) < Self.passingThrough {
            steps[index] = step   // the file before was only passed through
        } else {
            steps.removeSubrange((index + 1)...)
            steps.append(step)
            if steps.count > Self.limit { steps.removeFirst(steps.count - Self.limit) }
            index = steps.count - 1
        }
        arrived = now
    }

    /// Moves one step back (-1) or forward (+1), and returns the step to show.
    mutating func move(by offset: Int) -> Step? {
        let next = index + offset
        guard steps.indices.contains(next) else { return nil }
        index = next
        arrived = nil
        return steps[next]
    }

    /// A file was renamed: Back and Forward find it under its new name.
    mutating func rename(_ old: String, to new: String) {
        for i in steps.indices where steps[i].path == old { steps[i].path = new }
    }

    /// Notes the page of the PDF you're leaving.
    mutating func setPage(_ page: Int?, of path: String) {
        guard current?.path == path, let page else { return }
        steps[index].page = page
    }
}

extension WindowState {
    func goBack() { goInHistory(by: -1) }
    func goForward() { goInHistory(by: 1) }

    /// Called whenever the selection changes: a newly selected file becomes a step.
    func noteVisit() {
        guard let item = selectedItem else { return }
        if let target = historyTarget {
            historyTarget = nil
            let isVisit = historyTargetIsVisit
            historyTargetIsVisit = false
            if target == item.path && !isVisit { return }   // Back or Forward got there
        }
        if let current = fileHistory.current { fileHistory.setPage(pageShown(of: current.path), of: current.path) }
        fileHistory.visit(FileHistory.Step(path: item.path, sidebar: sidebarSelection, anchor: sidebarAnchor,
                                           searchText: searchText, scope: scope))
    }

    private func goInHistory(by offset: Int) {
        if let current = fileHistory.current { fileHistory.setPage(pageShown(of: current.path), of: current.path) }
        guard let step = fileHistory.move(by: offset) else { return }
        historyTarget = step.path
        historyTargetIsVisit = false
        pdfFind.placeToRestore = step.page.map { (path: step.path, page: $0) }
        if selectedBookOrbitList == nil, let item = displayed.first(where: { $0.path == step.path }) {
            selection = [item.id]
            return
        }
        // Not in the list shown now: put back the list it was in. The file is selected once
        // that list has been read (see `selectHistoryTarget`). The search first: the folder
        // change reloads at once, with the new search.
        if searchText != step.searchText { searchText = step.searchText }
        if scope != step.scope { scope = step.scope }
        if sidebarSelection != step.sidebar { restoreSidebar(step.sidebar, anchor: step.anchor) }
        for case .folder(let path) in step.sidebar { session.revealInTree(path) }
        reload()
    }

    /// After a reload: selects the file Back or Forward is going to, if it's in the list.
    func selectHistoryTarget(in items: [FileItem]) {
        guard let target = historyTarget, let item = items.first(where: { $0.path == target }) else { return }
        if selection != [item.id] { selection = [item.id] }
    }

    /// The page (0-based) the preview shows of `path`, if it's that PDF.
    private func pageShown(of path: String) -> Int? {
        guard let view = pdfFind.pdfView, let document = view.document,
              document.documentURL?.path == path, let page = view.currentPage else { return nil }
        return document.index(for: page)
    }
}
