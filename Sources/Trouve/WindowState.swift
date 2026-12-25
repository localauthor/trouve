import AppKit
import Observation
import Quartz
import SwiftUI
import TrouveCore
import os

/// What one window shows of a database: what's selected, what the list shows, the search,
/// and the sheets it has open. The views only display this state and call its methods.
/// (Keyboard actions are in WindowState+Navigation.swift, file actions in WindowState+Files.swift.)
@MainActor @Observable
final class WindowState {
    enum SearchScope: String, CaseIterable, Identifiable {
        case all = "All Folders"
        case current = "This Folder"
        /// Every database, open or not (see CrossSearch).
        case allDatabases = "All Databases"
        var id: String { rawValue }
    }

    /// The places the keyboard can be. (`preview` = clicked into a PDF.)
    enum Pane: Hashable { case sidebar, list, search, preview }

    /// A request to move the keyboard focus (the serial number makes repeats count).
    struct FocusRequest: Equatable {
        var pane: Pane?
        var serial = 0
    }

    /// The database this window shows (see `show(_:)`).
    private(set) var session: DatabaseSession
    /// Settings shared by every window (recent searches, layout, shortcuts).
    let preferences: AppPreferences

    // MARK: - State shown in the window

    /// What's selected in the sidebar. Several folders can be selected with ⌘-click or ⇧-click;
    /// the file list then shows the files of all of them.
    var sidebarSelection: Set<SidebarItem> = [.allFiles] { didSet { sidebarSelectionChanged(from: oldValue) } }
    /// The one selected item the keyboard moves from (the one clicked last).
    @ObservationIgnored private(set) var sidebarAnchor: SidebarItem = .allFiles
    var searchText = "" { didSet { searchTextChanged(from: oldValue) } }
    var scope: SearchScope = .all {
        didSet {
            if !scopeSetByApp { scopeBeforeSidebarClick = nil }   // you chose it: it stays
            reload()
        }
    }
    /// Where the search looked before a click in the sidebar changed that (see
    /// `searchFollowsSidebar`); it goes back to this when the search is cleared.
    @ObservationIgnored private var scopeBeforeSidebarClick: SearchScope?
    @ObservationIgnored private var scopeSetByApp = false
    /// Saved when you click a column header (see FileListSort.swift), but not while searching
    /// (results sort by best match) or when a smart item like Recently Added sets it.
    var sortOrder = FileListSort.saved() {
        didSet {
            if !isSearching && !sortSetByApp { FileListSort.save(sortOrder) }
            reload()
        }
    }
    /// True while the app sets the sort itself (a smart item, or ending a search), so that isn't saved.
    @ObservationIgnored private var sortSetByApp = false
    var displayed: [FileItem] = [] {    // the list, sorted
        // Whenever the list changes while you type in the search box, the table updates and
        // SwiftUI may hand it the keyboard (it still thinks the list had it, from your last click).
        // So note the cursor now, and put it back afterwards if the table took the keyboard.
        didSet { keepTypingAfterUpdate() }
    }
    /// The file list's identity. Bumped when the list changes so much in one go that
    /// rebuilding the table is far cheaper than SwiftUI's row-by-row diff (which takes
    /// seconds when thousands of rows leave at once).
    private(set) var tableGeneration = 0
    var selection = Set<Int64>() { didSet { selectionChanged() } }
    private(set) var searchProblem: String?
    /// The search matched more files than the list shows (see `IndexDatabase.listLimit`).
    private(set) var searchWasCut = false
    /// The file whose name is being edited (see InlineRename.swift).
    var renaming: Renaming?
    /// The table behind the list, to scroll to a name being edited.
    @ObservationIgnored weak var listTable: NSTableView?
    /// The New Database or Manage Databases sheet, when it's open.
    var databaseSheet: DatabaseSheet?
    var tagEditTarget: TagEdit?
    var savedSearchNaming: SavedSearchNaming?
    /// The smart folder being made (new id) or changed, shown as a sheet.
    var smartFolderEditing: SmartFolder?
    /// Files dropped on the list while no single folder is selected: ask where they go.
    var fileDropRequest: FileDropRequest?
    var errorMessage: String?
    var focusRequest = FocusRequest()
    /// Bumped to put the cursor in the find box above the preview (⌘F in Reading View, or in the preview).
    var findBoxRequest = 0
    /// The keyboard is in the find box above the preview (set by FindBar).
    @ObservationIgnored var findBoxFocused = false
    /// Saves the comment being typed in the details (set by CommentField), for quitting.
    @ObservationIgnored var saveComment: (() -> Void)?
    /// Reading View with the sidebar brought back (⌃⌥S there); the list and details stay hidden.
    var readingSidebarShown = false
    /// Reading View with the file's details brought back (⌃⌥I there).
    var readingInfoShown = false
    /// Whether the details are on screen, and the switch for them (in Reading View it's separate,
    /// so the setting for the normal view stays as it was).
    var infoShown: Bool {
        get { readingView ? readingInfoShown : preferences.showInfo }
        set { if readingView { readingInfoShown = newValue } else { preferences.showInfo = newValue } }
    }
    /// Whether the sidebar is on screen right now (for the menu's wording).
    var sidebarShown: Bool { readingView ? readingSidebarShown : !sidebarHidden }
    /// Reading View: only the preview shows (no sidebar, list or details). Each window has its
    /// own, and it's never remembered: Trouvé always opens in the normal view.
    var readingView = false
    /// The sidebar is hidden (View ▸ Hide Sidebar, ⌃⌥S). Reading View hides it separately.
    var sidebarHidden = false
    /// Back and Forward between the files you looked at (see WindowState+History.swift).
    var fileHistory = FileHistory()
    /// The file Back or Forward is going to, until it's selected.
    @ObservationIgnored var historyTarget: String?
    /// The target was set by quick search: selecting it is a new visit, not a step back or forward.
    @ObservationIgnored var historyTargetIsVisit = false

    /// Which pane has the keyboard (kept up to date by ContentView).
    @ObservationIgnored var focusedPane: Pane?
    /// This window's NSWindow (so keyboard shortcuts only act there).
    @ObservationIgnored weak var nsWindow: NSWindow? {
        didSet { if nsWindow !== oldValue { watchFirstResponder(); watchToolbarSize() } }
    }
    /// Where you last typed (see SearchTypingGuard.swift).
    @ObservationIgnored var typing: Typing?
    @ObservationIgnored var firstResponderObservation: NSKeyValueObservation?
    /// The search box's field in the toolbar (see SearchField), for the keys it takes.
    @ObservationIgnored weak var searchField: NSSearchField?
    /// Brings the search box back from the toolbar's » menu (see ToolbarOverflow.swift).
    @ObservationIgnored var windowResizeObserver: NSObjectProtocol?
    @ObservationIgnored var toolbarRefresh: DispatchWorkItem?

    // MARK: - Machinery

    /// Finding the search words inside the PDF in the preview.
    @ObservationIgnored let pdfFind = PDFFindModel()
    /// The same for a file shown as text (see TextPreview.swift).
    @ObservationIgnored let textFind = TextFindModel()
    @ObservationIgnored var itemsByID: [Int64: FileItem] = [:]
    /// Goes up when the selected file's details change while it stays selected (see `setItems`).
    private var selectedItemChanges = 0
    @ObservationIgnored var pendingRecent: DispatchWorkItem?
    @ObservationIgnored var lastRecentAt = Date.distantPast
    /// The last hit counts (by path) and the search they're for, so a reload of the same search
    /// (indexing, sorting by Hits) has them at once, before they're counted again.
    @ObservationIgnored private var hitCounts: (words: String, byPath: [String: Int]) = ("", [:])
    @ObservationIgnored private var listGeneration = 0          // used to ignore out-of-date results
    @ObservationIgnored private var hitCounting: Task<Void, Never>?   // see countHits
    @ObservationIgnored private var pendingReload: DispatchWorkItem?
    /// The folder: search walking the disk now, if any.
    @ObservationIgnored private var folderWalk: FolderWalk?
    /// For results of an "All Databases" search: where each one came from (they have ids of their own).
    @ObservationIgnored private var crossOrigins: [Int64: [CrossSearch.Origin]] = [:]
    /// The file that was selected when a BookOrbit list covered the files, to select it again
    /// when they're back.
    @ObservationIgnored private var coveredPath: String?
    @ObservationIgnored private var sortBeforeSearch: [KeyPathComparator<FileItem>] = []

    init(session: DatabaseSession, preferences: AppPreferences) {
        self.session = session
        self.preferences = preferences
        session.addObserver(self)
    }

    /// Called once the database has started: shows what was selected last time.
    func start() {
        restoreSidebarSelection()
        reload()
    }

    /// Shows another database (already started) in this window, as if it had just opened:
    /// its last selection, no search, an empty list until it's read.
    func show(_ other: DatabaseSession) {
        guard other !== session else { return }
        session.removeObserver(self)
        session = other
        other.addObserver(self)
        // Close what belonged to the old database, and forget its files.
        renaming = nil
        tagEditTarget = nil
        savedSearchNaming = nil
        smartFolderEditing = nil
        fileDropRequest = nil
        pendingReload?.cancel()
        pendingReload = nil
        pendingRecent?.cancel()
        searchText = ""
        scope = .all
        selection = []
        coveredPath = nil
        fileHistory = FileHistory()   // its files are in the other database
        historyTarget = nil
        itemsByID = [:]
        replaceDisplayed(with: [])
        tableGeneration += 1
        restoreSidebarSelection()
        reload()
    }

    // MARK: - Derived values

    var isSearching: Bool { !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// The anchor folder (a watched folder or one of its subfolders), if a folder is the anchor.
    var selectedFolderPath: String? {
        guard sidebarSelection.contains(sidebarAnchor), case .folder(let path) = sidebarAnchor else { return nil }
        return path
    }

    /// All selected folders, or nil for "every file" (All Files selected, or nothing selected).
    var selectedFolderPaths: [String]? {
        if sidebarSelection.isEmpty || sidebarSelection.contains(.allFiles) { return nil }
        let paths = sidebarSelection.compactMap { item -> String? in
            if case .folder(let path) = item { return path }
            return nil
        }
        return paths.isEmpty ? nil : paths.sorted()
    }

    /// Puts back a sidebar selection (Back and Forward between files).
    func restoreSidebar(_ items: Set<SidebarItem>, anchor: SidebarItem) {
        sidebarAnchor = anchor
        sidebarSelection = items
        sidebarAnchor = anchor
    }

    /// Selects exactly one sidebar item.
    func selectSidebar(_ item: SidebarItem) {
        sidebarAnchor = item
        sidebarSelection = [item]
        searchFollowsSidebar()
    }

    /// You picked something in the sidebar (a click, or the arrow keys).
    func sidebarPicked(_ items: Set<SidebarItem>) {
        guard items != sidebarSelection else { return }
        sidebarSelection = items
        searchFollowsSidebar()
    }

    /// During a search, picking a folder (or a smart folder or tag) searches there, and picking
    /// All Files searches all folders, so the list always matches what's highlighted.
    private func searchFollowsSidebar() {
        guard isSearching, selectedBookOrbitList == nil else { return }
        let wanted: SearchScope = selectedFolderPaths != nil || selectedSmartItem != nil ? .current : .all
        guard scope != wanted else { return }
        let before = scopeBeforeSidebarClick ?? scope
        setScope(wanted)
        scopeBeforeSidebarClick = before
    }

    private func setScope(_ new: SearchScope) {
        scopeSetByApp = true
        scope = new
        scopeSetByApp = false
    }

    /// The BookOrbit list being shown instead of files, if any.
    var selectedBookOrbitList: BookOrbitList.ID? {
        guard session.showsBookOrbit, sidebarSelection.contains(sidebarAnchor),
              case .bookOrbit(let id) = sidebarAnchor else { return nil }
        return id
    }

    var title: String {
        if let id = selectedBookOrbitList { return BookOrbit.shared.list(id)?.name ?? "BookOrbit" }
        // A search that looks everywhere, whatever is selected in the sidebar.
        if isSearching && scope == .allDatabases { return "All Databases" }
        if isSearching && scope == .all { return "All Folders" }
        if let item = selectedSmartItem, let name = session.smartTitle(item) { return name }
        guard let paths = selectedFolderPaths else { return "All Files" }
        return paths.count == 1 ? (paths[0] as NSString).lastPathComponent : "\(paths.count) Folders"
    }

    /// The single selected file (nil if none or several are selected).
    var selectedItem: FileItem? {
        _ = selectedItemChanges   // `itemsByID` isn't observed, so views watch this instead
        guard selection.count == 1, let id = selection.first else { return nil }
        return itemsByID[id]
    }

    /// Replaces the items after a reload, or when you change tags. If the selected file's own
    /// details changed (its text has been read, say), the preview and details are told; excerpts
    /// and hits don't count.
    func setItems(_ new: [Int64: FileItem]) {
        func plain(_ item: FileItem?) -> FileItem? {
            guard var item else { return nil }
            item.snippet = nil
            item.hits = nil
            return item
        }
        let id = selection.count == 1 ? selection.first : nil
        let changed = id.map { plain(itemsByID[$0]) != plain(new[$0]) } ?? false
        itemsByID = new
        if changed { selectedItemChanges += 1 }
    }

    /// Selected files in list order.
    var selectedItems: [FileItem] {
        displayed.filter { selection.contains($0.id) }
    }

    // MARK: - Loading the list

    /// Re-reads the list from the index (in the background) and sorts it.
    func reload() {
        pendingReload?.cancel()
        pendingReload = nil

        let searching = isSearching
        let text = searchText
        if searching && scope == .allDatabases {
            searchAllDatabases(text, generation: startListing())
            return
        }
        crossOrigins = [:]
        // Searching "All Folders" ignores what's selected in the sidebar, smart folders included.
        let everywhere = searching && scope == .all
        let folders = everywhere ? nil : selectedFolderPaths
        // A smart folder limits the list (and "This Folder" searches) to its files.
        let smart = everywhere ? nil : selectedSmartItem
        let smartFolder = everywhere ? nil : selectedSmartFolder
        let filter = smart.flatMap { session.smartFilter(for: $0) }
        // Your own smart folder can have search words too: they're searched for along with
        // what's typed in the search box.
        let ownWords = smartFolder?.words.trimmingCharacters(in: .whitespaces) ?? ""
        let words = [ownWords, searching ? text : ""].filter { !$0.isEmpty }.joined(separator: " ")
        let order = sortOrder
        let db = session.db
        // folder: lists folders from disk instead of searching the index.
        let folderWords: String? = {
            guard let parsed = try? QueryParser.filters(from: words), parsed.filters.wantsFolders else { return nil }
            return parsed.rest
        }()
        let watched = session.folders.map(\.path)
        let excluded = session.excludedFolders
        let knownHits = !words.isEmpty && hitCounts.words == words ? hitCounts.byPath : nil

        // Walking the disk can take longer than the time between reloads while indexing: let a
        // walk for the same list finish (starting over each time, it never would), then repeat it.
        let walk = folderWords.map { FolderWalk(words: $0, folders: folders, watched: watched, excluded: excluded, order: order) }
        if let walk, let running = folderWalk, running.isSame(as: walk) {
            running.repeats = true
            return
        }
        let generation = startListing()
        folderWalk = walk
        let cancelled = walk?.cancelled

        DispatchQueue.global(qos: .userInitiated).async {
            var items: [FileItem] = []
            var problem: String?
            var wasCut = false
            do {
                if let folderWords {
                    items = FolderSearch.find(folderWords, watched: watched, inside: folders, excluded: excluded,
                                              isCancelled: { cancelled?.withLock { $0 } ?? false })
                } else if !words.isEmpty {
                    items = try db.search(typed: words, inside: folders, filter: filter, limit: IndexDatabase.listLimit + 1)
                    wasCut = IndexDatabase.cutToListLimit(&items, typed: words)
                } else {
                    items = try db.listFiles(inside: folders, filter: filter)
                }
            } catch let error as QueryParser.Problem {
                problem = error.message
            } catch {
                problem = "Search problem: \(error.localizedDescription)"
            }
            if let knownHits { Self.setHits(of: &items, from: knownHits) }
            // An empty sort order means "keep the relevance order from the search".
            let sorted = order.isEmpty ? items : items.sorted(using: order)
            let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

            DispatchQueue.main.async {
                guard generation == self.listGeneration else { return }   // a newer reload started
                self.folderWalk = nil
                if walk?.repeats == true { self.scheduleReload(after: 1) }
                // BookOrbit ebooks on the shelf shown, or matching an All Folders search.
                var sorted = sorted
                var byID = byID
                let ebooks = folderWords != nil ? [] : self.ebookRows(searching: searching, everywhere: everywhere, words: words)
                if !ebooks.isEmpty {
                    // In a search, books with every word in the title come first.
                    let query = searching ? EbookQuery(typed: words) : nil
                    let titleMatches = ebooks.filter { query?.titleHasEveryWord($0.name) ?? false }
                    let first = Set(titleMatches.map(\.id))
                    sorted = titleMatches + sorted + ebooks.filter { !first.contains($0.id) }
                    if !order.isEmpty { sorted.sort(using: order) }
                    for item in ebooks { byID[item.id] = item }
                }
                self.setItems(byID)
                // Reloads come every second while indexing; only redraw when something changed.
                if self.displayed != sorted { self.replaceDisplayed(with: sorted) }
                if self.searchProblem != problem { self.searchProblem = problem }
                if self.searchWasCut != wasCut { self.searchWasCut = wasCut }
                let stillThere = self.selection.filter { byID[$0] != nil }
                if stillThere != self.selection { self.selection = stillThere }
                self.selectHistoryTarget(in: sorted)
                if !words.isEmpty && folderWords == nil {
                    self.loadSnippets(for: sorted, words: words, generation: generation)
                    self.loadHitCounts(for: sorted, words: words)
                }
            }
        }
    }

    /// A new list is being read: results of the ones before are ignored, and a folder: search
    /// still walking the disk stops, as does counting hits. Returns the new list's number.
    private func startListing() -> Int {
        folderWalk?.cancelled.withLock { $0 = true }
        folderWalk = nil
        hitCounting?.cancel()
        hitCounting = nil
        listGeneration += 1
        return listGeneration
    }

    /// The ebooks to list along with the files: a shelf's own (when it's shown), or those
    /// matching an All Folders search by title or author.
    private func ebookRows(searching: Bool, everywhere: Bool, words: String) -> [FileItem] {
        guard session.showsBookOrbit else { return [] }
        if let shelf = shownShelf { return EbookShelves.shared.items(on: shelf, order: session.order(of: shelf)) }
        if searching && everywhere { return EbookShelves.shared.items(matching: words) }
        return []
    }

    /// Shows a new list. Small changes (indexing, snippets, trash) are diffed so the scroll
    /// position stays; big ones give the table a fresh identity instead.
    func replaceDisplayed(with new: [FileItem]) {
        if Self.isBigChange(from: displayed, to: new) {
            // SwiftUI can still think the list has the keyboard while you type in the toolbar's
            // search box (it doesn't see that field get it), so ask AppKit as well.
            let hadFocus = focusedPane == .list && nsWindow?.firstResponder is NSTableView
            tableGeneration += 1
            displayed = new
            // The rebuilt table is a new view, so it doesn't have the keyboard yet.
            if hadFocus { DispatchQueue.main.async { self.requestFocus(.list) } }
        } else {
            displayed = new
        }
    }

    /// Puts the keyboard back in the search box, with the cursor where it was, if the
    /// rebuilt table took it while you were typing.
    private func keepTypingAfterUpdate() {
        guard let range = searchField?.currentEditor()?.selectedRange else { return }
        let serial = focusRequest.serial
        // After SwiftUI has updated the table (it does that at the end of this run loop pass).
        DispatchQueue.main.async { [weak self] in
            guard let self, self.focusRequest.serial == serial else { return }   // you moved the keyboard yourself
            self.keepTyping(at: range)
        }
    }

    private func keepTyping(at range: NSRange) {
        guard let field = searchField, let window = field.window, field.currentEditor() == nil,
              window.firstResponder is NSTableView || window.firstResponder === window else { return }
        window.makeFirstResponder(field)
        let length = field.stringValue.utf16.count
        field.currentEditor()?.selectedRange = NSRange(location: min(range.location, length),
                                                       length: min(range.length, length - min(range.location, length)))
    }

    /// Whether going from `old` to `new` removes many rows, replaces most of the list, or
    /// reorders a long one (sorting): SwiftUI's diff moves rows one by one, which took seconds
    /// for a couple of thousand rows (a hang).
    nonisolated static func isBigChange(from old: [FileItem], to new: [FileItem]) -> Bool {
        guard old.count > 500 || new.count > 500 else { return false }
        let newIDs = Set(new.map(\.id))
        let kept = old.reduce(0) { newIDs.contains($1.id) ? $0 + 1 : $0 }
        let removed = old.count - kept
        let added = new.count - kept
        if removed > 500 || (removed + added > 1000 && kept * 2 < max(old.count, new.count)) { return true }
        // Same files in a different order?
        let oldIDs = Set(old.map(\.id))
        return !old.lazy.map(\.id).filter(newIDs.contains).elementsEqual(new.lazy.map(\.id).filter(oldIDs.contains))
    }

    /// Adds the text excerpts (with the search words highlighted) under the first results,
    /// after the list is already showing.
    /// Searches every database for `text` ("All Databases"): open ones through their sessions,
    /// the others by opening their index read-only for the search (they're not indexed).
    /// Smart folders and selected folders don't apply.
    private func searchAllDatabases(_ text: String, generation: Int) {
        let model = AppModel.shared
        let sources = model.databases.map { location in
            (location: location, name: model.displayName(of: location), open: model.openDatabase(location))
        }
        let library = model.library
        let order = sortOrder
        let knownHits = hitCounts.words == text ? hitCounts.byPath : nil
        DispatchQueue.global(qos: .userInitiated).async {
            var opened: [IndexDatabase] = []
            let searchable = sources.compactMap { source -> CrossSearch.Source? in
                if let db = source.open { return CrossSearch.Source(key: source.location.name, name: source.name, db: db) }
                guard let db = library.openForSearch(source.location) else { return nil }   // no index yet
                opened.append(db)
                return CrossSearch.Source(key: source.location.name, name: source.name, db: db)
            }
            var result = CrossSearch.Result(items: [], origins: [:])
            var problem: String?
            var wasCut = false
            do {
                result = try CrossSearch.search(typed: text, in: searchable, limit: IndexDatabase.listLimit + 1)
                // Merged results always have the limit, also those of type:, after: and before: alone.
                wasCut = result.items.count > IndexDatabase.listLimit
                if wasCut { result.items.removeSubrange(IndexDatabase.listLimit...) }
            } catch let error as QueryParser.Problem {
                problem = error.message
            } catch {
                problem = "Search problem: \(error.localizedDescription)"
            }
            for db in opened { db.close() }
            // With only one database there's nothing to tell apart: no labels.
            if searchable.count < 2 {
                for index in result.items.indices { result.items[index].databases = [] }
            }
            if let knownHits { Self.setHits(of: &result.items, from: knownHits) }
            let sorted = order.isEmpty ? result.items : result.items.sorted(using: order)
            let byID = Dictionary(result.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            DispatchQueue.main.async {
                guard generation == self.listGeneration else { return }   // a newer reload started
                self.crossOrigins = result.origins
                self.setItems(byID)
                if self.displayed != sorted { self.replaceDisplayed(with: sorted) }
                if self.searchProblem != problem { self.searchProblem = problem }
                if self.searchWasCut != wasCut { self.searchWasCut = wasCut }
                let stillThere = self.selection.filter { byID[$0] != nil }
                if stillThere != self.selection { self.selection = stillThere }
                self.selectHistoryTarget(in: sorted)
                self.loadCrossSnippets(for: sorted, words: text, generation: generation)
                self.loadCrossHitCounts(for: sorted, words: text)
            }
        }
    }

    /// The excerpts for an "All Databases" search, each read from the database it matched in.
    private func loadCrossSnippets(for items: [FileItem], words: String, generation: Int) {
        guard preferences.showSearchExcerpts else { return }   // not shown: don't read the files
        let terms = QueryParser.highlightTerms(from: words)
        let near = QueryParser.nearGroups(from: words)
        let wanted = items.prefix(60).compactMap { item in crossOrigins[item.id]?.first.map { (item.id, $0) } }
        guard !wanted.isEmpty, !terms.isEmpty else { return }
        let model = AppModel.shared
        let keys = Set(wanted.map(\.1.key))
        let locations = model.databases.filter { keys.contains($0.name) }
        let open = Dictionary(uniqueKeysWithValues: locations.compactMap { location in
            model.openDatabase(location).map { (location.name, $0) }
        })
        let library = model.library
        DispatchQueue.global(qos: .userInitiated).async {
            var snippets: [Int64: AttributedString] = [:]
            for location in locations {
                let here = wanted.filter { $0.1.key == location.name }
                let db = open[location.name] ?? library.openForSearch(location)
                guard let db else { continue }
                let found = db.snippets(for: here.map(\.1.id), terms: terms, near: near)
                for (newID, origin) in here { snippets[newID] = found[origin.id] }
                if open[location.name] == nil { db.close() }
            }
            DispatchQueue.main.async {
                guard generation == self.listGeneration, !snippets.isEmpty else { return }
                self.displayed = self.displayed.map { item in
                    guard let snippet = snippets[item.id] else { return item }
                    var item = item
                    item.snippet = snippet
                    return item
                }
                for (id, snippet) in snippets { self.itemsByID[id]?.snippet = snippet }
            }
        }
    }

    private func loadSnippets(for items: [FileItem], words: String, generation: Int) {
        guard preferences.showSearchExcerpts else { return }   // not shown: don't read the files
        let ids = items.prefix(60).map(\.id)
        let terms = QueryParser.highlightTerms(from: words)
        let near = QueryParser.nearGroups(from: words)
        guard !ids.isEmpty, !terms.isEmpty else { return }
        let db = session.db
        DispatchQueue.global(qos: .userInitiated).async {
            let snippets = db.snippets(for: ids, terms: terms, near: near)
            DispatchQueue.main.async {
                guard generation == self.listGeneration, !snippets.isEmpty else { return }
                self.displayed = self.displayed.map { item in
                    guard let snippet = snippets[item.id] else { return item }
                    var item = item
                    item.snippet = snippet
                    return item
                }
                for (id, snippet) in snippets { self.itemsByID[id]?.snippet = snippet }
            }
        }
    }

    // MARK: - Hit counts

    /// Counts how many times the search words occur in each result's text (the Hits column).
    private func loadHitCounts(for items: [FileItem], words: String) {
        let ids = Set(items.map(\.id))
        guard !ids.isEmpty else { return }
        let db = session.db
        countHits(words: words) { db.hitCounts(for: ids, typed: words, shouldStop: { Task.isCancelled }) }
    }

    /// The hit counts for an "All Databases" search, each from the database the file matched in.
    private func loadCrossHitCounts(for items: [FileItem], words: String) {
        let wanted = items.compactMap { item in crossOrigins[item.id]?.first.map { (item.id, $0) } }
        guard !wanted.isEmpty else { return }
        let model = AppModel.shared
        let keys = Set(wanted.map(\.1.key))
        let locations = model.databases.filter { keys.contains($0.name) }
        let open = Dictionary(uniqueKeysWithValues: locations.compactMap { location in
            model.openDatabase(location).map { (location.name, $0) }
        })
        let library = model.library
        countHits(words: words) {
            var counts: [Int64: Int] = [:]
            for location in locations where !Task.isCancelled {
                let here = wanted.filter { $0.1.key == location.name }
                let db = open[location.name] ?? library.openForSearch(location)
                guard let db else { continue }
                let found = db.hitCounts(for: Set(here.map(\.1.id)), typed: words, shouldStop: { Task.isCancelled })
                for (newID, origin) in here { counts[newID] = found[origin.id] }
                if open[location.name] == nil { db.close() }
            }
            return counts
        }
    }

    /// Runs `count` in the background, then shows what it found, unless another list is read
    /// first (`startListing` cancels it). Counting a common word takes seconds, so it waits
    /// until typing pauses.
    private func countHits(words: String, _ count: @escaping @Sendable () -> [Int64: Int]) {
        hitCounting?.cancel()
        hitCounting = Task(priority: .utility) { [weak self] in
            try? await Task.sleep(for: .seconds(0.4))
            guard !Task.isCancelled else { return }
            let counts = await Self.inBackground(count)
            guard !Task.isCancelled else { return }
            self?.showHitCounts(counts, words: words)
        }
    }

    /// Off the main thread, in the same task (so cancelling it reaches `work`).
    nonisolated private static func inBackground<T: Sendable>(_ work: @Sendable () -> T) async -> T { work() }

    /// Puts the counts (by id) in the list, and re-sorts it if it's sorted by hits.
    private func showHitCounts(_ counts: [Int64: Int], words: String) {
        var byPath: [String: Int] = [:]
        for item in displayed { byPath[item.path] = counts[item.id] ?? 0 }
        hitCounts = (words, byPath)
        var updated = displayed
        Self.setHits(of: &updated, from: byPath)
        if sortOrder.contains(where: { $0.keyPath == \FileItem.hitsSortKey as PartialKeyPath<FileItem> }) { updated.sort(using: sortOrder) }
        for id in Array(itemsByID.keys) { itemsByID[id]?.hits = counts[id] ?? 0 }
        if updated != displayed { displayed = updated }
    }

    /// Sets each item's hit count from `byPath` (0 when it's not there).
    nonisolated private static func setHits(of items: inout [FileItem], from byPath: [String: Int]) {
        for index in items.indices { items[index].hits = byPath[items[index].path] ?? 0 }
    }

    /// Reloads a little later, combining many quick changes (typing, indexing) into one reload.
    private func scheduleReload(after delay: TimeInterval) {
        guard pendingReload == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.pendingReload = nil
            self?.reload()
        }
        pendingReload = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func searchTextChanged(from oldValue: String) {
        let wasSearching = !oldValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if isSearching && !wasSearching {
            // Starting a search: show best matches first.
            sortBeforeSearch = sortOrder
            sortOrder = []
        } else if !isSearching && wasSearching {
            // Search cleared: go back to the sort you had before.
            sortSetByApp = true
            sortOrder = sortBeforeSearch.isEmpty ? FileListSort.saved() : sortBeforeSearch
            sortSetByApp = false
            // The next search looks where searches did before you clicked in the sidebar.
            if let before = scopeBeforeSidebarClick {
                scopeBeforeSidebarClick = nil
                setScope(before)
            }
        }
        pendingReload?.cancel()
        pendingReload = nil
        scheduleReload(after: 0.15)
        pdfFind.nearGroups = QueryParser.nearGroups(from: searchText)
        textFind.nearGroups = pdfFind.nearGroups
        pdfFind.searchTerms = QueryParser.highlightTerms(from: searchText)
        textFind.searchTerms = pdfFind.searchTerms
        noteSearchForRecents()
    }

    private func sidebarSelectionChanged(from oldValue: Set<SidebarItem>) {
        guard oldValue != sidebarSelection else { return }
        // The item just clicked becomes the anchor for keyboard moves.
        if let added = sidebarSelection.subtracting(oldValue).first {
            sidebarAnchor = added
        } else if !sidebarSelection.contains(sidebarAnchor) {
            sidebarAnchor = sidebarSelection.first ?? .allFiles
        }
        // A smart item or BookOrbit list is shown on its own, never together with folders.
        if (selectedSmartItem != nil || selectedBookOrbitList != nil) && sidebarSelection.count > 1 {
            sidebarSelection = [sidebarAnchor]
            return
        }
        if selectedBookOrbitList != nil {
            // The list covers the files. None may stay selected there: ⌘⌫, ↩, the File menu
            // and so on would act on a file you can't see.
            if !selection.isEmpty {
                coveredPath = selectedItem?.path
                selection = []
            }
        } else if let path = coveredPath {
            coveredPath = nil
            // (Unless Back is on its way to another file. If it isn't in the list shown next,
            // `reload` drops it again.)
            if historyTarget == nil, let item = displayed.first(where: { $0.path == path }) { selection = [item.id] }
        }
        if !isSearching {
            switch sidebarAnchor {
            case .recentlyAdded:
                sortSetByApp = true
                sortOrder = [KeyPathComparator(\FileItem.added, order: .reverse)]
                sortSetByApp = false
            case .recentlyModified:
                sortSetByApp = true
                sortOrder = [KeyPathComparator(\FileItem.modified, order: .reverse)]
                sortSetByApp = false
            default: break
            }
        }
        let paths = selectedFolderPaths ?? []
        session.settings.update { $0.sidebarSelectionPaths = paths }
        reload()
    }

    private func selectionChanged() {
        // Something else got selected (not by a click, which renames first): leave the name as it was.
        if let renaming, selection != [renaming.item.id] { endRename(commit: false) }
        // Nor can one be selected while a BookOrbit list covers them (↓ in the search box, ⌃N).
        if selectedBookOrbitList != nil && !selection.isEmpty {
            selection = []
            return
        }
        noteVisit()
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible {
            QLPreviewPanel.shared().reloadData()
        }
    }

    // MARK: - Sidebar selection and the folder tree

    /// If a selected folder was deleted or renamed, selects the closest folder that still exists.
    private func checkSelectedFolders() {
        let folders = session.folders
        let checked = Set(sidebarSelection.map { item -> SidebarItem in
            guard case .folder(var path) = item, !FileManager.default.fileExists(atPath: path) else { return item }
            while !folders.contains(where: { $0.path == path }) && path.count > 1
                    && !FileManager.default.fileExists(atPath: path) {
                path = (path as NSString).deletingLastPathComponent
            }
            return session.isInsideWatchedFolder(path) ? .folder(path) : .allFiles
        })
        if checked != sidebarSelection { sidebarSelection = checked }
    }

    /// The window closed. SwiftUI may keep this state alive a while longer, so it lets go of
    /// its file list now.
    func windowDidClose() {
        saveComment?()
        saveComment = nil   // it holds on to this window's views
        pendingReload?.cancel()
        pendingReload = nil
        pendingRecent?.cancel()
        pendingRecent = nil
        _ = startListing()   // results still being read are ignored
        selection = []
        itemsByID = [:]
        replaceDisplayed(with: [])
    }

    /// Selects the folders used last time (else All Files), unfolding their parents so they're visible.
    private func restoreSidebarSelection() {
        let paths = session.settings.current.sidebarSelectionPaths
            .filter { session.isInsideWatchedFolder($0) && FileManager.default.fileExists(atPath: $0) }
        guard let first = paths.first else {
            selectSidebar(.allFiles)
            return
        }
        for path in paths { session.revealInTree(path) }
        sidebarAnchor = .folder(first)
        sidebarSelection = Set(paths.map { .folder($0) })
    }
}

// MARK: - Changes in the database

extension WindowState: SessionObserver {
    func session(_ session: DatabaseSession, posted event: SessionEvent) {
        switch event {
        case .indexChanged(let delay):
            scheduleReload(after: delay)
        case .treeChanged:
            checkSelectedFolders()
        case .folderRemoved:
            let remaining = sidebarSelection.filter { item in
                if case .folder(let path) = item { return session.isInsideWatchedFolder(path) }
                return true
            }
            sidebarSelection = remaining.isEmpty ? [.allFiles] : remaining
        case .smartFoldersChanged:
            // A deleted smart folder that's showing gives way to All Files.
            let deletedShowing = sidebarSelection.contains { item in
                guard case .smart(let id) = item else { return false }
                return !session.smartFolders.contains { $0.id == id }
            }
            if deletedShowing { selectSidebar(.allFiles) }
        case .recentDaysChanged:
            reload()
        case .bookOrbitShownChanged:
            // A BookOrbit list that's showing gives way to All Files.
            let showingList = sidebarSelection.contains { item in
                if case .bookOrbit = item { return true }
                return false
            }
            if !session.showsBookOrbit && showingList { selectSidebar(.allFiles) }
            reload()
        }
    }
}

/// A folder: search walking the disk in the background: what it's for, so the same one isn't
/// started again, and how to stop it.
@MainActor
private final class FolderWalk {
    let words: String
    let folders: [String]?
    let watched: [String]
    let excluded: [String]
    let order: [KeyPathComparator<FileItem>]
    /// Read by the walk, on its own thread.
    let cancelled = OSAllocatedUnfairLock(initialState: false)
    /// The list was asked for again meanwhile: read it once more afterwards.
    var repeats = false

    init(words: String, folders: [String]?, watched: [String], excluded: [String], order: [KeyPathComparator<FileItem>]) {
        self.words = words
        self.folders = folders
        self.watched = watched
        self.excluded = excluded
        self.order = order
    }

    func isSame(as other: FolderWalk) -> Bool {
        words == other.words && folders == other.folders && watched == other.watched
            && excluded == other.excluded && order == other.order
    }
}
