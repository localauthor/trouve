import Foundation

extension WindowState {
    /// Shows a search in this window, as quick search hands it over: All Files, All Folders, the
    /// text in the search box, and `path` selected once the list has been read (the preview
    /// then opens at the first match). With no path, the list is left to the search.
    func showSearch(_ text: String, selecting path: String?) {
        readingView = false
        selectSidebar(.allFiles)
        scope = .all
        historyTarget = path
        historyTargetIsVisit = path != nil   // recorded in Back and Forward, unlike their own steps
        searchText = text
        requestFocus(path == nil ? .search : .list)
    }
}
