import AppKit
import Observation

/// Your BookOrbit server as the app sees it: the settings, the lists for the sidebar, and the
/// books of lists you've opened. The same for every window and database.
@MainActor @Observable
final class BookOrbit {
    static let shared = BookOrbit()

    /// Where double-click (and ↩) opens a book.
    enum OpenIn: String, CaseIterable, Identifiable {
        case readest, bookOrbitReader
        var id: String { rawValue }
        var title: String {
            switch self {
            case .readest: return "Readest"
            case .bookOrbitReader: return "BookOrbit page (browser)"
            }
        }
    }

    var server = UserDefaults.standard.string(forKey: DefaultsKey.bookOrbitServer) ?? "" {
        didSet { UserDefaults.standard.set(server, forKey: DefaultsKey.bookOrbitServer) }
    }
    /// Kept in the keychain, never in the settings file.
    var apiKey = BookOrbitKeychain.read() {
        didSet { if apiKey != oldValue { BookOrbitKeychain.save(apiKey) } }
    }
    var openIn = OpenIn(rawValue: UserDefaults.standard.string(forKey: DefaultsKey.bookOrbitOpenIn) ?? "") ?? .readest {
        didSet { UserDefaults.standard.set(openIn.rawValue, forKey: DefaultsKey.bookOrbitOpenIn) }
    }

    /// Libraries you don't want in Trouvé: hidden from the sidebar, and their books from every list.
    var excludedLibraries: Set<Int> = Set(UserDefaults.standard.array(forKey: DefaultsKey.bookOrbitExcludedLibraries) as? [Int] ?? []) {
        didSet { UserDefaults.standard.set(Array(excludedLibraries).sorted(), forKey: DefaultsKey.bookOrbitExcludedLibraries) }
    }

    /// The sidebar's BookOrbit lists, in BookOrbit's order.
    private(set) var lists: [BookOrbitList] = []
    /// Books of the lists opened since the lists were last fetched.
    private(set) var books: [BookOrbitList.ID: [BookOrbitBook]] = [:]
    private(set) var loading: Set<BookOrbitList.ID> = []
    private(set) var refreshing = false
    /// What went wrong last (shown in Settings and over the covers).
    private(set) var problem: String?
    /// Why a book couldn't be opened (shown as an alert in the window).
    var openProblem: String?
    private(set) var lastRefresh: Date?

    /// Set up enough to try: the sidebar shows the BookOrbit section.
    var isSetUp: Bool { !server.trimmingCharacters(in: .whitespaces).isEmpty && !apiKey.isEmpty }

    private init() {
        if isSetUp { Task { await refresh() } }
    }

    /// What a book dragged out of a BookOrbit list carries: this, then the book ids, comma-separated.
    nonisolated static let dragPrefix = "trouve-bookorbit-books:"

    /// A book of any list fetched so far.
    func book(id: Int) -> BookOrbitBook? {
        for list in books.values { if let book = list.first(where: { $0.id == id }) { return book } }
        return nil
    }

    /// A problem found elsewhere (the shelves' collection links), shown where this one is.
    func report(_ message: String?) { problem = message }

    func client() throws -> BookOrbitClient {
        try BookOrbitClient(server: server, apiKey: apiKey)
    }

    /// The order of the sidebar's groups (Libraries, Smart Scopes, Collections), as you put them.
    var kindOrder: [BookOrbitList.Kind] = {
        let saved = (UserDefaults.standard.stringArray(forKey: DefaultsKey.bookOrbitKindOrder) ?? []).compactMap(BookOrbitList.Kind.init(rawValue:))
        return saved + BookOrbitList.Kind.allCases.filter { !saved.contains($0) }
    }() {
        didSet { UserDefaults.standard.set(kindOrder.map(\.rawValue), forKey: DefaultsKey.bookOrbitKindOrder) }
    }

    /// Groups folded up in the sidebar.
    var foldedKinds: Set<BookOrbitList.Kind> = Set((UserDefaults.standard.stringArray(forKey: DefaultsKey.bookOrbitFoldedKinds) ?? [])
        .compactMap(BookOrbitList.Kind.init(rawValue:))) {
        didSet { UserDefaults.standard.set(foldedKinds.map(\.rawValue).sorted(), forKey: DefaultsKey.bookOrbitFoldedKinds) }
    }

    func moveKind(_ kind: BookOrbitList.Kind, by offset: Int) {
        guard let from = kindOrder.firstIndex(of: kind) else { return }
        let to = from + offset
        guard kindOrder.indices.contains(to) else { return }
        kindOrder.swapAt(from, to)
    }

    nonisolated static let groupDragPrefix = "trouve-bookorbit-group:"

    /// A group dropped on another takes its place: below it if it came from above, else above.
    func moveKind(_ dragged: BookOrbitList.Kind, before target: BookOrbitList.Kind) {
        guard dragged != target, let from = kindOrder.firstIndex(of: dragged),
              let to = kindOrder.firstIndex(of: target) else { return }
        var order = kindOrder
        order.remove(at: from)
        let at = order.firstIndex(of: target)!
        order.insert(dragged, at: from < to ? at + 1 : at)
        kindOrder = order
    }

    /// The lists the sidebar shows, in order (folded groups show none).
    var visibleLists: [BookOrbitList] {
        kindOrder.filter { !foldedKinds.contains($0) }.flatMap { lists(of: $0) }
    }

    /// Every library on the server, left out ones too (for Settings).
    var allLibraries: [BookOrbitList] { lists.filter { $0.id.kind == .library } }

    func lists(of kind: BookOrbitList.Kind) -> [BookOrbitList] {
        lists.filter { $0.id.kind == kind && !($0.id.kind == .library && excludedLibraries.contains($0.id.number)) }
    }

    /// A list's books without those from left-out libraries.
    func shownBooks(_ id: BookOrbitList.ID) -> [BookOrbitBook]? {
        books[id]?.filter { $0.libraryID.map { !excludedLibraries.contains($0) } ?? true }
    }

    func list(_ id: BookOrbitList.ID) -> BookOrbitList? {
        lists.first { $0.id == id }
    }

    /// Fetches the lists again and forgets the books (they're fetched again when shown).
    func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        do {
            let api = try client()
            let fetched = try await api.lists()
            lists = fetched
            books = [:]
            problem = nil
            lastRefresh = Date()
            await EbookShelves.shared.sync()
            await refreshCatalog(using: api, libraries: fetched.filter { $0.id.kind == .library })
        } catch {
            problem = Self.describe(error)
        }
    }

    /// Fetches every library's books (a few hundred are a couple of requests) and keeps them, so
    /// searches find books that aren't on a shelf. The libraries' lists are filled in too.
    /// If any library can't be read, the catalog from before stays.
    private func refreshCatalog(using api: BookOrbitClient, libraries: [BookOrbitList]) async {
        var all: [Int: BookOrbitBook] = [:]
        var perLibrary: [BookOrbitList.ID: [BookOrbitBook]] = [:]
        for library in libraries {
            guard let fetched = try? await api.books(in: library.id) else { return }
            perLibrary[library.id] = fetched
            for book in fetched { all[book.id] = book }
        }
        for (id, fetched) in perLibrary where books[id] == nil { books[id] = fetched }
        EbookShelves.shared.updateCatalog(Array(all.values), server: api.server.absoluteString.lowercased())
    }

    /// The books of a list, fetched if they aren't here yet.
    func loadBooks(_ id: BookOrbitList.ID) async {
        guard books[id] == nil, !loading.contains(id) else { return }
        loading.insert(id)
        defer { loading.remove(id) }
        do {
            books[id] = try await client().books(in: id)
            problem = nil
        } catch {
            problem = Self.describe(error)
        }
    }

    // MARK: Covers

    @ObservationIgnored private var covers: [Int: NSImage] = [:]
    @ObservationIgnored private var coverTasks: [Int: Task<Data?, Never>] = [:]

    /// A book's cover thumbnail, from memory, the disk cache or the server.
    func cover(for book: BookOrbitBook) async -> NSImage? {
        guard book.hasCover else { return nil }
        if let image = covers[book.id] { return image }
        let task: Task<Data?, Never>
        if let running = coverTasks[book.id] {
            task = running
        } else {
            let file = Self.coverFolder.appending(path: "\(book.id).jpg")
            let api = try? client()
            task = Task.detached(priority: .utility) {
                if let cached = try? Data(contentsOf: file) { return cached }
                guard let fetched = try? await api?.thumbnail(of: book.id) else { return nil }
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? fetched.write(to: file, options: .atomic)
                return fetched
            }
            coverTasks[book.id] = task
        }
        let data = await task.value
        coverTasks[book.id] = nil
        guard let image = data.flatMap(NSImage.init(data:)) else { return nil }
        covers[book.id] = image
        return image
    }

    /// ~/Library/Caches/local.trouve.app/BookOrbit Covers (macOS may empty it; they're fetched again).
    private static let coverFolder: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appending(path: "local.trouve.app/BookOrbit Covers", directoryHint: .isDirectory)
    }()


    // MARK: Opening

    /// What the open button says for an ebook.
    var openTitle: String { openIn == .readest ? "Open in Readest" : "Open in BookOrbit" }

    /// Opens a book where Settings says (double-click, ↩).
    func open(_ book: BookOrbitBook) {
        switch openIn {
        case .readest: openInReadest(book)
        case .bookOrbitReader: showInBookOrbit(book)
        }
    }

    /// Opens the book in Readest. A book Readest already has opens by its readest:// link. Any other
    /// is downloaded and given to Readest, which imports it into its
    /// library (as "Open With" does). If Readest isn't
    /// installed, the book's BookOrbit page opens instead.
    func openInReadest(_ book: BookOrbitBook) {
        guard preparing[book.id] == nil else { return }   // already downloading it
        guard let file = book.readingFile else { return showInBookOrbit(book) }
        guard let link = URL(string: "readest://book/00"),
              let app = NSWorkspace.shared.urlForApplication(toOpen: link) else { return showInBookOrbit(book) }
        preparing[book.id] = (0, 0)
        Task {
            defer { preparing[book.id] = nil }
            var bookFound = false
            do {
                let api = try client()
                EbookShelves.shared.markGone(book.id, false)
                let (file, hash) = try await api.currentFile(bookID: book.id, file: file)
                bookFound = true
                if Self.readestHas(hash), let url = URL(string: "readest://book/\(hash)") {
                    let configuration = NSWorkspace.OpenConfiguration()
                    configuration.activates = true
                    _ = try? await NSWorkspace.shared.open(url, configuration: configuration)
                    await Self.bringToFront(app)
                } else {
                    try await sendToReadest(book, file: file, api: api, app: app)
                }
            } catch {
                if case BookOrbitError.refused(404) = error, !bookFound {
                    EbookShelves.shared.markGone(book.id)
                    openProblem = "BookOrbit no longer has “\(book.title)”. It stays on the shelf, dimmed."
                } else {
                    openProblem = Self.describe(error)
                }
            }
        }
    }

    /// Books being downloaded for Readest, with (bytes so far, total bytes or 0), for the footer's progress bar.
    private(set) var preparing: [Int: (done: Int64, total: Int64)] = [:]

    /// Whether Readest has the book itself: an imported book's file sits in Books/<fingerprint> in
    /// Readest's data folder. A folder holding only config.json, cover.png or nav.json is a book
    /// Readest merely opened from elsewhere (or one only in its cloud), so it's handed over again.
    private static func readestHas(_ hash: String) -> Bool {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let folder = support.appending(path: "com.bilingify.readest/Readest/Books/\(hash)", directoryHint: .isDirectory)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.contains { BookOrbitBook.ebookFormats.contains(($0 as NSString).pathExtension.lowercased()) }
    }

    /// Deletes books given to Readest more than a week ago (Readest keeps its own copy).
    nonisolated static func removeOldDownloads() {
        DispatchQueue.global(qos: .utility).async {
            let fileManager = FileManager.default
            let cutoff = Date().addingTimeInterval(-7 * 24 * 3600)
            let folders = (try? fileManager.contentsOfDirectory(at: bookFolder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for folder in folders {
                let date = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let date, date < cutoff { try? fileManager.removeItem(at: folder) }
            }
        }
    }

    private func sendToReadest(_ book: BookOrbitBook, file: BookOrbitBook.File, api: BookOrbitClient, app: URL) async throws {
        let folder = Self.bookFolder.appending(path: "\(book.id)-\(file.id)", directoryHint: .isDirectory)
        let id = book.id
        let local = try await api.download(fileID: file.id, into: folder) { done, total in
            Task { @MainActor in
                if self.preparing[id] != nil { self.preparing[id] = (done, total) }
            }
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        _ = try await NSWorkspace.shared.open([local], withApplicationAt: app, configuration: configuration)
        await Self.bringToFront(app)
    }

    /// Readest opens a book in the background when it's already running (or while it launches),
    /// so after the open, bring it forward once the book has loaded.
    private static func bringToFront(_ app: URL) async {
        for delay in [0.3, 1.0] {   // again later: Readest may take focus back while it loads
            try? await Task.sleep(for: .seconds(delay))
            NSWorkspace.shared.runningApplications
                .first { $0.bundleURL == app }?
                .activate(options: [.activateAllWindows])
        }
    }

    /// ~/Library/Caches/local.trouve.app/BookOrbit Books: only what Readest was given. Readest keeps its own
    /// copy, so macOS may empty this.
    nonisolated private static let bookFolder: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appending(path: "local.trouve.app/BookOrbit Books", directoryHint: .isDirectory)
    }()

    /// The book's page on the BookOrbit website.
    func showInBookOrbit(_ book: BookOrbitBook) {
        guard let api = try? client() else { return }
        NSWorkspace.shared.open(api.bookPage(bookID: book.id))
    }

    private static func describe(_ error: Error) -> String {
        if let error = error as? URLError {
            switch error.code {
            case .appTransportSecurityRequiresSecureConnection:
                return "macOS only allows plain http:// on the local network (like books.local or 192.168.…). Use https:// for this server."
            case .cannotFindHost, .cannotConnectToHost, .timedOut, .notConnectedToInternet, .networkConnectionLost:
                return "Can't reach BookOrbit at that address (\(error.localizedDescription))"
            default: break
            }
        }
        return error.localizedDescription
    }
}
