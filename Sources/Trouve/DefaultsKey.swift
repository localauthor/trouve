/// Every UserDefaults key the app uses, in one place. The strings must never change:
/// existing settings depend on them.
enum DefaultsKey {
    static let expandedFolders = "expandedFolders"
    static let recentSearches = "recentSearches"
    static let tagsExpanded = "tagsExpanded"
    static let recentDays = "recentDays"
    static let previewBelow = "previewBelow"
    static let showInfo = "showInfo"
    static let previewAsText = "previewAsText"
    /// Markdown or Org, for Copy Highlights and Notes.
    static let highlightCopyFormat = "highlightCopyFormat"
    static let showSearchExcerpts = "showSearchExcerpts"
    static let epubTextIndexed = "epubTextIndexed"
    static let sidebarSelectionPaths = "sidebarSelectionPaths"
    static let watchedFolders = "watchedFolders"
    static let excludedFolders = "excludedFolders"
    static let shortcuts = "shortcuts"
    static let previewWidth = "previewWidth"
    static let previewHeight = "previewHeight"
    static let savedSearches = "savedSearches"
    static let smartFolders = "smartFolders"
    static let tagSectionExpanded = "tagSectionExpanded"
    static let smartFolderOrder = "smartFolderOrder"
    static let filesNotRead = "filesNotRead"
    static let filesSuspected = "filesSuspected"
    static let pdfPageBreaks = "pdfPageBreaks"
    static let sidebarSectionOrder = "sidebarSectionOrder"
    static let bookOrbitServer = "bookOrbitServer"
    static let bookOrbitOpenIn = "bookOrbitOpenIn"
    static let bookOrbitAsList = "bookOrbitAsList"
    static let bookOrbitExcludedLibraries = "bookOrbitExcludedLibraries"
    static let bookOrbitKindOrder = "bookOrbitKindOrder"
    static let bookOrbitFoldedKinds = "bookOrbitFoldedKinds"
    static let fileListColumns = "fileListColumns"
    static let fileListColumnWidths = "fileListColumnWidths"
    static let fileListSort = "fileListSort"
    /// The name of the database open last (see AppModel).
    static let currentDatabase = "currentDatabase"
    /// The databases that had windows when Trouvé last quit (see AppModel).
    static let openDatabases = "openDatabases"
    /// Which key opens the quick search panel (see QuickSearch.swift).
    static let quickSearchKey = "quickSearchKey"
}
