import AppKit
import os
import PDFKit
import QuickLookThumbnailing
import SwiftUI
import TrouveCore

// Reading shelves (Reading Now, Up next, Pile, Shelf, and any you add in Settings ▸ Reading).
// A shelf is a Finder tag (see `Shelf` in TrouveCore), so a file tagged in Finder or Emacs
// shows up on it too. What tags can't hold — each shelf's order and the last page seen in a
// PDF — is kept in a file beside the index (`ReadingStore`).

/// The shelves, as set in Settings ▸ Reading: the same for every database, kept in
/// shelves.json (see `ShelfList`) so trouve-search knows them too.
@MainActor @Observable
final class ShelfSettings {
    static let shared = ShelfSettings()
    static let changed = Notification.Name("TrouveShelvesChanged")

    var shelves: [Shelf] = ShelfList.load(setAside: { file, _ in
        tellSetAside(file, what: "your shelves",
                     means: "Trouvé started with the shelves it comes with. Files keep their tags, so a shelf "
                        + "you add again with the same name has its files.")
    }) {
        didSet {
            guard shelves != oldValue else { return }
            _ = loggingFailure("save the shelves") { try ShelfList.save(shelves) }
            let removed = Set(oldValue.map(\.id)).subtracting(shelves.map(\.id))
            if !removed.isEmpty { EbookShelves.shared.shelvesRemoved(Array(removed)) }
            NotificationCenter.default.post(name: Self.changed, object: nil)
        }
    }

    /// Shelves that can hold files: not one without a name, nor one with the name of a shelf above.
    var usable: [Shelf] { Self.usable(shelves) }

    nonisolated static func usable(_ shelves: [Shelf]) -> [Shelf] {
        var result: [Shelf] = []
        for shelf in shelves where !shelf.tag.trimmingCharacters(in: .whitespaces).isEmpty
            && !result.isShelfTag(shelf.tag) {
            result.append(shelf)
        }
        return result
    }
}

extension AppModel {
    /// The indexed files with the tag `name` (a shelf's), database by database. Only these
    /// are retagged when the shelf is renamed: Trouvé doesn't change files it doesn't watch.
    func filesOnShelf(named name: String) -> [(location: DatabaseLocation, paths: [String])] {
        let filter = Shelf(title: name, symbol: "").filter
        return databases.compactMap { location in
            let open = openDatabase(location)
            guard let db = open ?? (try? IndexDatabase(readOnlyAt: location.indexURL)) else { return nil }
            defer { if open == nil { db.close() } }
            let paths = ((try? db.listFiles(inside: nil, filter: filter)) ?? []).map(\.path)
            return paths.isEmpty ? nil : (location, paths)
        }
    }

    /// Gives these files the tag `new` in place of `old` (see `filesOnShelf`), and their
    /// indexes the new tags. Returns the names of files that couldn't be changed.
    func retagShelf(_ found: [(location: DatabaseLocation, paths: [String])], from old: String, to new: String) async -> [String] {
        let urls = found.flatMap(\.paths).map { URL(fileURLWithPath: $0) }
        let result = await Task.detached(priority: .userInitiated) { ShelfRename.retag(urls, from: old, to: new) }.value
        let tags = Dictionary(result.changed.map { ($0.path, $0.tags) }, uniquingKeysWith: { first, _ in first })
        for (location, paths) in found {
            let changes = paths.compactMap { path in tags[path].map { (path, $0) } }
            guard !changes.isEmpty else { continue }
            let open = openDatabase(location)
            // A closed database's index is opened only if it's there, and never set aside or
            // remade: if it can't be opened as it is, its tags catch up when it's next opened.
            guard let db = open ?? (FileManager.default.fileExists(atPath: location.indexURL.path)
                ? try? IndexDatabase(fileURL: location.indexURL, setAsideIfDamaged: false) : nil) else { continue }
            for (path, tags) in changes { _ = loggingFailure("save a file's tags") { try db.updateTags(path: path, tags: tags) } }
            if open == nil { db.close() }
        }
        return result.failed
    }
}

extension DefaultsKey {
    /// Shelves show covers (true) or the usual list.
    static let shelfCovers = "shelfCovers"
}

extension LastPage {
    /// "p. 214 · 3 days ago" (the printed page number, if the PDF has its own); with `total`,
    /// "p. 214 of 838 · 3 days ago", or "p. xii · 12 of 838 · 3 days ago" when they differ.
    func text(total: Bool = false) -> String {
        let when = date.formatted(.relative(presentation: .named))
        guard total, pageCount > 0 else { return "p. \(label ?? String(page)) · \(when)" }
        if let label { return "p. \(label) · \(page) of \(pageCount) · \(when)" }
        return "p. \(page) of \(pageCount) · \(when)"
    }
}

/// The ids of ebooks being dragged (from a BookOrbit list or a shelf: they travel as text).
/// Returns false if the drop holds none.
func loadBookIDs(_ providers: [NSItemProvider], then use: @escaping @MainActor ([Int]) -> Void) -> Bool {
    let texts = providers.filter { $0.canLoadObject(ofClass: NSString.self) && !$0.canLoadObject(ofClass: URL.self) }
    guard !texts.isEmpty else { return false }
    let group = DispatchGroup()
    let found = OSAllocatedUnfairLock(initialState: [Int: [Int]]())
    for (index, text) in texts.enumerated() {
        group.enter()
        _ = text.loadObject(ofClass: NSString.self) { item, _ in
            if let raw = item as? String, raw.hasPrefix(BookOrbit.dragPrefix) {
                let ids = raw.dropFirst(BookOrbit.dragPrefix.count).split(separator: ",").compactMap { Int($0) }
                found.withLock { $0[index] = ids }
            }
            group.leave()
        }
    }
    group.notify(queue: .main) {
        let ids = found.withLock { $0 }.sorted { $0.key < $1.key }.flatMap(\.value)
        MainActor.assumeIsolated { if !ids.isEmpty { use(ids) } }
    }
    return true
}

/// The file URLs dropped on a view, read from the drag (as the file list does): a file
/// dragged from Trouvé's own list comes as itself, not as a copy.
///
/// Rows dragged from the file list (or covers) are file promises, and SwiftUI hands the drop
/// an empty item provider for them, so the URLs are read from the drag pasteboard instead,
/// which has them as public.file-url too. Only call this while the drop is being performed.
func loadFileURLs(_ providers: [NSItemProvider], then use: @escaping @MainActor ([URL]) -> Void) -> Bool {
    let fileProviders = providers.filter { $0.canLoadObject(ofClass: URL.self) }
    guard !fileProviders.isEmpty else {
        let dragged = NSPasteboard(name: .drag).readObjects(forClasses: [NSURL.self],
                                                            options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !dragged.isEmpty else { return false }
        MainActor.assumeIsolated { use(dragged) }
        return true
    }
    let group = DispatchGroup()
    let urls = OSAllocatedUnfairLock(initialState: [Int: URL]())   // filled in on other threads
    for (index, provider) in fileProviders.enumerated() {
        group.enter()
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            if let url, url.isFileURL { urls.withLock { $0[index] = url } }
            group.leave()
        }
    }
    group.notify(queue: .main) {
        let found = urls.withLock { $0 }.sorted { $0.key < $1.key }.map(\.value)   // in the order dragged
        MainActor.assumeIsolated { use(found) }
    }
    return true
}

// MARK: - Placing files

extension WindowState {
    /// The shelf the list shows (nil when it shows anything else, or search results).
    var shownShelf: Shelf? {
        guard !isSearching, case .tag(let tag) = selectedSmartItem else { return nil }
        return ShelfSettings.shared.usable.shelf(tag: tag)
    }

    /// The list as shown: a shelf with the files you placed first, in your order. Only files
    /// on the shelf: the list loaded before you clicked it isn't shown while the shelf loads.
    var shownFiles: [FileItem] {
        guard let shelf = shownShelf else { return displayed }
        return session.ordered(displayed.filter { $0.tags.contains(where: shelf.has(tag:)) }, on: shelf)
    }

    /// Puts these files on a shelf (nil: takes them off every shelf). The other shelves'
    /// tags come off, so a file is on one shelf at most.
    func place(_ ids: Set<Int64>, on shelf: Shelf?) {
        place(displayed.filter { ids.contains($0.id) }, on: shelf)
    }

    func place(_ items: [FileItem], on shelf: Shelf?) {
        guard !items.isEmpty else { return }
        let shelves = ShelfSettings.shared.usable
        let ebooks = items.filter(EbookShelves.isEbook)
        if !ebooks.isEmpty {
            EbookShelves.shared.move(ebooks.compactMap { ShelvedBook.bookID(fromKey: $0.path) }, to: shelf)
        }
        retag(items.filter { !EbookShelves.isEbook($0) && (shelf == nil || shelves.shelf(of: $0.tags)?.id != shelf?.id) }, shelf)
        let paths = items.map(\.path)
        for other in shelves where other.id != shelf?.id {
            session.saveOrder(session.order(of: other).filter { !paths.contains($0) }, of: other)
        }
        // A shelf you've put in order gets the new files at its end.
        if let shelf, !session.order(of: shelf).isEmpty {
            let order = session.order(of: shelf)
            session.saveOrder(order + paths.filter { !order.contains($0) }, of: shelf)
        }
    }

    /// Puts ebooks from BookOrbit's lists on a shelf (nil: takes them off), at the shelf's end.
    func place(_ books: [BookOrbitBook], on shelf: Shelf?) {
        guard !books.isEmpty else { return }
        for book in books { EbookShelves.shared.place(book, on: shelf) }
        let keys = books.map { ShelvedBook.orderKey($0.id) }
        for other in ShelfSettings.shared.usable where other.id != shelf?.id {
            session.saveOrder(session.order(of: other).filter { !keys.contains($0) }, of: other)
        }
        if let shelf, !session.order(of: shelf).isEmpty {
            let order = session.order(of: shelf)
            session.saveOrder(order + keys.filter { !order.contains($0) }, of: shelf)
        }
    }

    /// Whether every one of these files is on `shelf`.
    func allOn(_ shelf: Shelf, _ ids: Set<Int64>) -> Bool {
        let items = displayed.filter { ids.contains($0.id) }
        let shelves = ShelfSettings.shared.usable
        return !items.isEmpty && items.allSatisfy { shelves.shelf(of: $0.tags)?.id == shelf.id }
    }

    /// Files dropped on a shelf: in the sidebar, or on the list or covers showing it. On the
    /// shelf shown they go before `target`'s file (nil: at the end), which also puts that
    /// shelf in order. Files outside this database's folders are left alone, and you're told so.
    @discardableResult
    func placeFiles(at urls: [URL], on shelf: Shelf, before target: String? = nil) -> Bool {
        let urls = urls.filter(\.isFileURL)
        let found = session.db.files(at: urls)
        let items = found.compactMap { $0 }
        let outside = zip(urls, found).filter { $0.1 == nil }.map(\.0)
        explainSkipped(outside, placedOn: "put on \(shelf.title)")
        guard !items.isEmpty else { return !outside.isEmpty }
        guard shownShelf?.id == shelf.id else {
            place(items, on: shelf)
            return true
        }
        place(items, on: shelf)
        var order = shownFiles.map(\.path)
        let moving = items.map(\.path)
        order.removeAll { moving.contains($0) }
        let at = target.flatMap { order.firstIndex(of: $0) } ?? order.count
        order.insert(contentsOf: moving, at: at)
        // Ebooks hidden in this database keep their places.
        if !session.showsBookOrbit {
            order = ShelfOrder.keeping({ $0.hasPrefix("bookorbit:") }, of: session.order(of: shelf), in: order)
        }
        session.saveOrder(order, of: shelf)
        return true
    }

    /// Ebooks dropped on a shelf, from a BookOrbit list or another shelf: onto the shelf, before
    /// `target` (an order key) when it's shown in your order, else at the end.
    func placeBooks(_ ids: [Int], on shelf: Shelf, before target: String? = nil) {
        // Dragged from a window of another database: here they wouldn't show.
        guard session.showsBookOrbit else {
            errorMessage = "BookOrbit is turned off for this database (Settings ▸ BookOrbit)."
            return
        }
        let ebooks = EbookShelves.shared
        let books = ids.compactMap { BookOrbit.shared.book(id: $0) ?? ebooks.bookOrbitBook(id: $0) }
        place(books.filter { ebooks.shelved($0.id)?.shelf != shelf.id }, on: shelf)
        guard shownShelf?.id == shelf.id, !books.isEmpty else { return }
        var order = shownFiles.map(\.path)
        let moving = books.map { ShelvedBook.orderKey($0.id) }
        guard target.map({ !moving.contains($0) }) ?? true else { return }
        order.removeAll { moving.contains($0) }
        let at = target.flatMap { order.firstIndex(of: $0) } ?? order.count
        order.insert(contentsOf: moving, at: at)
        session.saveOrder(order, of: shelf)
    }

    private func retag(_ items: [FileItem], _ shelf: Shelf?) {
        guard !items.isEmpty else { return }
        let shelves = ShelfSettings.shared.usable
        rewriteTags(of: items) { current in
            var tags = current.filter { !shelves.isShelfTag($0) }
            if let shelf { tags.append(shelf.tag) }
            return tags
        }
    }

    /// Says why files dropped from outside the watched folders were left alone: Trouvé
    /// doesn't change files it doesn't watch.
    func explainSkipped(_ urls: [URL], placedOn place: String) {
        guard !urls.isEmpty else { return }
        let names = urls.count == 1 ? "“\(urls[0].lastPathComponent)” isn't" : "\(urls.count) of the files aren't"
        errorMessage = "\(names) in a folder this database watches, so \(urls.count == 1 ? "it wasn't" : "they weren't") \(place)."
    }
}

extension DatabaseSession {
    func order(of shelf: Shelf) -> [String] { shelfOrders[shelf.id] ?? [] }

    /// `items` with the ones placed on `shelf` first, in their order; the others keep theirs.
    func ordered(_ items: [FileItem], on shelf: Shelf) -> [FileItem] {
        let order = order(of: shelf)
        guard !order.isEmpty else { return items }
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        return items.enumerated()
            .sorted { (rank[$0.element.path] ?? .max, $0.offset) < (rank[$1.element.path] ?? .max, $1.offset) }
            .map(\.element)
    }

    func saveOrder(_ order: [String], of shelf: Shelf) {
        guard order != self.order(of: shelf) else { return }
        shelfOrders[shelf.id] = order.isEmpty ? nil : order
        let id = shelf.id
        readingQueue.async { [reading] in
            _ = loggingFailure("save a shelf's order") { try reading?.setOrder(order, of: id) }
        }
    }

    func lastPage(of path: String) async -> LastPage? {
        await lastPages(of: [path])[path]
    }

    func lastPages(of paths: [String]) async -> [String: LastPage] {
        guard let reading, !paths.isEmpty else { return [:] }
        return await withCheckedContinuation { done in
            readingQueue.async { done.resume(returning: (try? reading.lastPages(of: paths)) ?? [:]) }
        }
    }

    func rememberLastPage(_ page: LastPage, of path: String) {
        readingQueue.async { [reading] in
            _ = loggingFailure("save the last page") { try reading?.setLastPage(page, of: path) }
            DispatchQueue.main.async { [weak self] in self?.readingRevision += 1 }
        }
    }

    /// Trouvé renamed or moved a file or folder: its last page and places go with it, and those
    /// of everything in the folder.
    func fileMoved(from old: String, to new: String) {
        for (id, order) in shelfOrders {
            let changed = order.map { path($0, afterMoving: old, to: new) }
            if changed != order { shelfOrders[id] = changed }
        }
        readingQueue.async { [reading] in
            _ = loggingFailure("move last pages and places") { try reading?.move(from: old, to: new) }
        }
    }
}

// MARK: - Menus

/// The shelves (⌃1 … ⌃9, in order) and Take Off Reading Shelf: for the File menu and the
/// list's right-click menu.
struct ReadingMenu: View {
    let state: WindowState?
    let ids: Set<Int64>

    var body: some View {
        Menu("Reading Shelf") {
            ForEach(Array(ShelfSettings.shared.usable.enumerated()), id: \.element.id) { index, shelf in
                let toggle = Toggle(shelf.title, isOn: Binding(
                    get: { state?.allOn(shelf, ids) ?? false },
                    set: { _ in state?.place(ids, on: shelf) }))
                if index < 9 {
                    toggle.keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .control)
                } else {
                    toggle
                }
            }
            Divider()
            Button("Take Off Reading Shelf") { state?.place(ids, on: nil) }
        }
        .disabled(state == nil || ids.isEmpty)
    }
}

// MARK: - Sidebar

/// One shelf under "Reading" in the sidebar. Drop files on it to put them there.
struct ShelfSidebarRow: View {
    @Environment(WindowState.self) private var state
    let shelf: Shelf
    @State private var dropTargeted = false

    var body: some View {
        Label(shelf.title, systemImage: shelf.symbol)
            .lineLimit(1)
            .badge((state.session.smartCounts[.tag(shelf.tag)] ?? 0)
                   + (state.session.showsBookOrbit ? EbookShelves.shared.count(on: shelf) : 0))
            .listRowBackground(dropTargeted ? RoundedRectangle(cornerRadius: 5).fill(Color.accentColor.opacity(0.25)) : nil)
            // Files, or ebooks dragged from a BookOrbit list (those travel as text).
            .onDrop(of: [.fileURL, .utf8PlainText, .plainText], isTargeted: $dropTargeted) { providers in
                // From a BookOrbit list, or from another shelf.
                if loadBookIDs(providers, then: { ids in state.placeBooks(ids, on: shelf) }) { return true }
                return loadFileURLs(providers) { urls in state.placeFiles(at: urls, on: shelf) }
            }
            .help("Files tagged “\(shelf.tag)” in Finder")
    }
}

/// Covers | List, in the toolbar while a shelf is shown.
struct ShelfViewPicker: View {
    @AppStorage(DefaultsKey.shelfCovers) private var covers = true

    var body: some View {
        Picker("View", selection: $covers) {
            Label("Covers", systemImage: "square.grid.2x2").tag(true)
            Label("List", systemImage: "list.bullet").tag(false)
        }
        .pickerStyle(.segmented)
        .help("Show the shelf as covers or as a list")
    }
}

// MARK: - Covers

/// A shelf as a grid of covers: the first page of each PDF (or EPUB's cover), its name and
/// the last page you were on. Click selects (⌘ and ⇧ add), double-click opens, drag out to
/// other apps. Drag a cover onto another to put it before that one.
struct CoverGrid: View {
    @Environment(WindowState.self) private var state
    var focus: FocusState<WindowState.Pane?>.Binding
    let shelf: Shelf
    @State private var lastPages: [String: LastPage] = [:]
    @State private var width: CGFloat = 600

    private static let coverWidth: CGFloat = 120
    private static let spacing: CGFloat = 18

    private var columnCount: Int {
        max(1, Int((width - 40 + Self.spacing) / (Self.coverWidth + Self.spacing)))
    }

    var body: some View {
        let items = state.shownFiles
        ScrollViewReader { scroller in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.coverWidth, maximum: Self.coverWidth + 40),
                                             spacing: Self.spacing, alignment: .top)],
                          alignment: .leading, spacing: 22) {
                    ForEach(items) { item in
                        CoverCell(item: item, lastPage: lastPages[item.path],
                                  selected: state.selection.contains(item.id), state: state)
                            .id(item.id)
                            .onTapGesture { click(item, in: items) }
                            .contextMenu { FileMenu(state: state, ids: menuIDs(for: item)) }
                            // Out to Finder and other apps, or onto another cover to go before it.
                            .onDrag {
                                // An ebook has no file: it drags as text, onto another shelf.
                                EbookShelves.isEbook(item) ? EbookShelves.dragProvider(for: item)
                                    : NSItemProvider(contentsOf: item.url) ?? NSItemProvider(object: item.url as NSURL)
                            }
                            .onDrop(of: [.fileURL, .utf8PlainText, .plainText], isTargeted: nil) { providers in
                                if loadBookIDs(providers, then: { ids in state.placeBooks(ids, on: shelf, before: item.path) }) { return true }
                                return loadFileURLs(providers) { urls in state.placeFiles(at: urls, on: shelf, before: item.path) }
                            }
                    }
                }
                .padding(20)
            }
            .onChange(of: state.renaming?.item.id) {
                if let id = state.renaming?.item.id { scroller.scrollTo(id) }
            }
            .onChange(of: state.selection) {
                if let id = state.selection.first, state.selection.count == 1 { scroller.scrollTo(id) }
            }
        }
        .overlay {
            if items.isEmpty {
                ContentUnavailableView("Nothing on \(shelf.title)", systemImage: shelf.symbol,
                                       description: Text("Drop files here, or right-click files ▸ Reading Shelf."))
            }
        }
        .background(GeometryReader { space in
            Color.clear
                .onAppear { width = space.size.width }
                .onChange(of: space.size.width) { width = space.size.width }
        })
        // Dropped on the empty space: onto the shelf, at its end.
        .onDrop(of: [.fileURL, .utf8PlainText, .plainText], isTargeted: nil) { providers in
            if loadBookIDs(providers, then: { ids in state.placeBooks(ids, on: shelf) }) { return true }
            return loadFileURLs(providers) { urls in state.placeFiles(at: urls, on: shelf) }
        }
        .contentShape(Rectangle())
        .onTapGesture { state.selection = [] }
        .focusable()
        .focusEffectDisabled()
        .focused(focus, equals: .list)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            if state.isTypingName { return .ignored }
            switch press.key {
            case .leftArrow: state.moveSelection(within: items, by: -1)
            case .rightArrow: state.moveSelection(within: items, by: 1)
            case .upArrow: state.moveSelection(within: items, by: -columnCount)
            default: state.moveSelection(within: items, by: columnCount)
            }
            return .handled
        }
        .task(id: LastPagesKey(paths: items.map(\.path), revision: state.session.readingRevision)) {
            lastPages = await state.session.lastPages(of: items.map(\.path))
        }
    }

    private struct LastPagesKey: Equatable {
        let paths: [String]
        let revision: Int
    }

    /// The files a right-click acts on: the selection if it was clicked on, else just this one.
    private func menuIDs(for item: FileItem) -> Set<Int64> {
        state.selection.contains(item.id) ? state.selection : [item.id]
    }

    private func click(_ item: FileItem, in items: [FileItem]) {
        if state.renaming?.item.id == item.id { return }   // a click in its name
        focus.wrappedValue = .list
        let event = NSApp.currentEvent
        if event?.clickCount == 2 {
            state.open([item.id])
            return
        }
        let flags = event?.modifierFlags ?? []
        if flags.contains(.command) {
            if state.selection.contains(item.id) { state.selection.remove(item.id) } else { state.selection.insert(item.id) }
        } else if flags.contains(.shift), let anchor = items.firstIndex(where: { state.selection.contains($0.id) }),
                  let clicked = items.firstIndex(of: item) {
            state.selection = Set(items[min(anchor, clicked)...max(anchor, clicked)].map(\.id))
        } else {
            state.selection = [item.id]
        }
    }
}

extension WindowState {
    /// Moves the selection `offset` places along `items` (the covers, in the order shown).
    func moveSelection(within items: [FileItem], by offset: Int) {
        guard !items.isEmpty else { return }
        guard let current = items.firstIndex(where: { selection.contains($0.id) }) else {
            selection = [items[0].id]
            return
        }
        let next = current + offset
        guard items.indices.contains(next) else { return }
        selection = [items[next].id]
    }
}

/// The right-click menu of files, in the list and in the cover grid: open and find them, then
/// organize them, then what's inside a PDF, then the Trash.
struct FileMenu: View {
    let state: WindowState
    let ids: Set<Int64>
    /// In the list, which can also rename a file and show it in the sidebar.
    var inList = false

    var body: some View {
        if state.onlyEbooks(ids) {
            Button(BookOrbit.shared.openTitle) { state.open(ids) }
            Divider()
            ReadingMenu(state: state, ids: ids)
        } else {
            Button("Open") { state.open(ids) }
            Button("Quick Look") { state.selection = ids; state.toggleQuickLook() }
            Button("Reveal in Finder") { state.revealInFinder(ids) }
            if inList {
                Button("Reveal in Sidebar") { state.revealInSidebar(ids) }
                    .disabled(ids.count != 1)
            }
            Divider()
            if inList {
                Button("Rename…") { state.beginRename(ids) }
                    .disabled(ids.count != 1)
            }
            if !state.onlyFolders(ids) { Button("Tags…") { state.beginEditingTags(ids) } }
            ReadingMenu(state: state, ids: ids)
            if state.hasPDF(ids) {
                Divider()
                Button("Copy Highlights and Notes") { state.copyHighlights(ids) }
                if ids.count == 1, let url = state.fileURLs(ids).first {
                    Button("Save Pages as New PDF…") { PDFToolPanel.shared.savePages(of: url) }
                    Button("Edit Outline…") { PDFToolPanel.shared.editOutline(of: url) }
                    Button("Edit Page Labels…") { PDFToolPanel.shared.editPageLabels(of: url) }
                }
            }
            QuickActionsMenu(urls: state.fileURLs(ids))
            Divider()
            Button("Move to Trash") { state.moveToTrash(ids) }
        }
    }
}

/// One cover, with the file's name and last page underneath.
private struct CoverCell: View {
    let item: FileItem
    let lastPage: LastPage?
    let selected: Bool
    let state: WindowState
    @State private var cover: NSImage?

    private var isEbook: Bool { EbookShelves.isEbook(item) }
    private var gone: Bool { ShelvedBook.bookID(fromKey: item.path).map(EbookShelves.shared.isGone) ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack {
                // A cover made before is there on the first frame; one being made has a blank page.
                if isEbook {
                    if let cover {
                        Image(nsImage: cover)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                            .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                    } else {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(.quaternary)
                            .aspectRatio(0.75, contentMode: .fit)
                            .overlay { Image(systemName: "book.closed").foregroundStyle(.secondary) }
                    }
                } else if let cover = cover ?? CoverCache.shared.cached(for: item) {
                    Image(nsImage: cover)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                        .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                } else if CoverCache.hasCover(item) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(.quaternary)
                        .aspectRatio(0.75, contentMode: .fit)
                } else {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: item.path))
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 64, height: 64)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 160, alignment: .bottom)
            .padding(4)
            .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.accentColor.opacity(0.25) : .clear))
            if let edit = state.renaming, edit.item.id == item.id {
                RenameField(edit: edit, state: state)
            } else {
                Text(isEbook ? item.name : item.url.deletingPathExtension().lastPathComponent)
                    .font(.callout)
                    .lineLimit(2)
                    .foregroundStyle(selected ? Color.accentColor : .primary)
            }
            Text(isEbook ? EbookShelves.shared.byline(of: item) : (lastPage?.text() ?? " "))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .contentShape(Rectangle())
        .opacity(isEbook && gone ? 0.45 : 1)
        .help(isEbook ? (gone ? "BookOrbit no longer has this book" : "In BookOrbit") : item.path)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .task(id: CoverCache.Key(path: item.path, modified: item.modified)) {
            if let book = EbookShelves.shared.bookOrbitBook(item) {
                cover = await BookOrbit.shared.cover(for: book)
            } else {
                cover = await CoverCache.shared.cover(for: item)
            }
        }
    }
}

/// Covers, made by Quick Look off the main thread and kept while the app runs.
/// Only PDFs and EPUBs get one; other files show their icon.
@MainActor
final class CoverCache {
    static let shared = CoverCache()

    struct Key: Hashable {
        let path: String
        let modified: Date
    }

    private var covers: [Key: NSImage] = [:]
    /// Covers being made, so a cover asked for twice (the shelf shown again quickly) is made once.
    private var making: [Key: Task<CGImage?, Never>] = [:]
    private static let kinds: Set<String> = ["pdf", "epub"]

    /// Whether Quick Look makes a cover for this kind of file (PDF, EPUB).
    static func hasCover(_ item: FileItem) -> Bool { kinds.contains(item.url.pathExtension.lowercased()) }

    /// The cover if it's been made already.
    func cached(for item: FileItem) -> NSImage? {
        covers[Key(path: item.path, modified: item.modified)]
    }

    func cover(for item: FileItem) async -> NSImage? {
        guard Self.hasCover(item) else { return nil }
        let key = Key(path: item.path, modified: item.modified)
        if let cover = covers[key] { return cover }
        let task: Task<CGImage?, Never>
        if let running = making[key] {
            task = running
        } else {
            // Not cancelled with the cover that asked: another may be waiting, and it's kept anyway.
            let url = item.url
            task = Task { await Self.thumbnail(of: url) }
            making[key] = task
        }
        let image = await task.value
        making[key] = nil
        if let cover = covers[key] { return cover }   // the other waiter got there first
        guard let image else { return nil }
        let cover = NSImage(cgImage: image, size: NSSize(width: image.width / 2, height: image.height / 2))
        if covers.count > 500 { covers.removeAll() }   // a rough limit: covers are cheap to make again
        covers[key] = cover
        return cover
    }

    /// Quick Look calls back on its own queue, so this must not be on the main actor: a
    /// main-actor callback there is a crash (Swift checks where it runs).
    /// None for an online-only file: making one would download it.
    nonisolated private static func thumbnail(of url: URL) async -> CGImage? {
        if FileContents.isOnlineOnly(url) { return nil }
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 240, height: 320),
                                                   scale: 2, representationTypes: .thumbnail)
        return await withCheckedContinuation { (done: CheckedContinuation<CGImage?, Never>) in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { @Sendable thumbnail, _ in
                done.resume(returning: thumbnail?.cgImage)
            }
        }
    }
}

// MARK: - Last page

/// Remembers the page shown in the preview's PDF, and turns to it when the PDF is shown
/// again. While you search, the preview jumps to matches: those pages aren't remembered,
/// and a search match wins over the last page.
@MainActor
final class PageTracker: NSObject {
    private weak var view: PDFView?
    private var session: DatabaseSession?
    private var find: PDFFindModel?
    private var path: String?
    /// False while a PDF is opening, so its first page isn't taken for where you are.
    private var tracking = false
    /// The page remembered last (so turning back to it isn't saved again).
    private var remembered: Int?
    private var pending: DispatchWorkItem?

    func watch(_ view: PDFView) {
        self.view = view
        NotificationCenter.default.addObserver(self, selector: #selector(pageChanged), name: .PDFViewPageChanged, object: view)
    }

    /// A new PDF is in the view: turn to its last page.
    func show(_ document: PDFDocument?, known: (document: PDFDocument, page: LastPage?)?,
              session: DatabaseSession, find: PDFFindModel) {
        pending?.cancel()
        tracking = false
        remembered = nil
        self.session = session
        self.find = find
        path = document?.documentURL?.path
        guard let document, let path else { return }
        // Back or Forward between files: the page you left it at.
        if let place = find.placeToRestore, place.path == path {   // PDFFindModel forgets it
            remembered = nil
            if let page = document.page(at: min(place.page, document.pageCount - 1)) { view?.go(to: page) }
            DispatchQueue.main.async { if self.view?.document === document { self.tracking = true } }
            return
        }
        // In the same pass as the document is set, so only that page is ever drawn.
        if let known {
            turn(to: known.page, of: document, find: find)
            return
        }
        Task {
            let last = await session.lastPage(of: path)
            guard view?.document === document else { return }   // another PDF by now
            turn(to: last, of: document, find: find)
        }
    }

    private func turn(to last: LastPage?, of document: PDFDocument, find: PDFFindModel) {
        guard let view else { return }
        remembered = last?.page
        if let last, last.page > 1, find.terms.isEmpty,
           let page = document.page(at: min(last.page, document.pageCount) - 1) {
            view.go(to: page)
        }
        // After the turn's own notification.
        DispatchQueue.main.async { if view.document === document { self.tracking = true } }
    }

    /// PDFKit posts this on the main thread, but nothing promises it: hop there to be safe.
    @objc nonisolated private func pageChanged() {
        Task { @MainActor in self.pageDidChange() }
    }

    private func pageDidChange() {
        guard tracking, find?.terms.isEmpty ?? true else { return }
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.save() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    private func save() {
        guard let view, let document = view.document, let page = view.currentPage,
              let path, document.documentURL?.path == path, let session else { return }
        let number = document.index(for: page) + 1
        guard number != remembered else { return }
        remembered = number
        session.rememberLastPage(LastPage(page: number, pageCount: document.pageCount, date: Date()), of: path)
    }
}
