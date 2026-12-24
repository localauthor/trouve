import Foundation
import TrouveCore

/// BookOrbit ebooks on the reading shelves. An ebook has no file to tag, so Trouvé keeps which
/// shelf it's on in bookorbit-shelf.json (see `EbookShelfFile`) and its place in the shelf's
/// order in each database, under the key `bookorbit:<id>`. On a shelf it is a stand-in
/// `FileItem` (negative id, path `bookorbit:<id>`), so lists, covers and order work as for files.
///
/// A shelf can be linked to a BookOrbit collection (Settings ▸ Reading), both ways: what you
/// put on the shelf goes into the collection, and what is added to or removed from the
/// collection in BookOrbit follows. Statuses (reading, read…) are never used.
@MainActor @Observable
final class EbookShelves {
    static let shared = EbookShelves()
    static let changed = Notification.Name("TrouveEbookShelvesChanged")

    private(set) var file = EbookShelfFile.load(setAside: { file, _ in
        tellSetAside(file, what: "which ebooks are on your shelves",
                     means: "The ebooks are off their shelves, and no shelf is linked to a BookOrbit collection. "
                        + "Nothing changed in BookOrbit.")
    })
    /// Every book of the BookOrbit libraries as last fetched (see `BookCatalog`).
    private(set) var catalog = BookCatalog.load()
    /// Why the last push to BookOrbit failed (a read-only key, say).
    private(set) var problem: String?
    @ObservationIgnored private var syncing = false
    @ObservationIgnored private var syncAgain = false

    /// Books BookOrbit said it doesn't have (when opening one), until the app quits or it opens again.
    private(set) var gone: Set<Int> = []
    func isGone(_ bookID: Int) -> Bool { gone.contains(bookID) }
    func markGone(_ bookID: Int, _ isGone: Bool = true) {
        if isGone { gone.insert(bookID) } else { gone.remove(bookID) }
    }

    private func save() {
        try? file.save()
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    // MARK: - Asking

    nonisolated static func isEbook(_ item: FileItem) -> Bool { item.path.hasPrefix("bookorbit:") }

    func shelved(_ bookID: Int) -> ShelvedBook? { file.books.first { $0.bookID == bookID } }

    func count(on shelf: Shelf) -> Int { file.books.lazy.filter { $0.shelf == shelf.id }.count }

    /// The shelf's ebooks as list rows, in `order`.
    func items(on shelf: Shelf, order: [String]) -> [FileItem] {
        file.books(on: shelf.id, order: order).map { Self.item(for: $0, shelf: shelf) }
    }

    /// Ebooks matching an All Folders search (see `EbookQuery` for what's understood): those on
    /// a shelf, and the rest of the library from the catalog.
    func items(matching words: String) -> [FileItem] {
        guard let query = EbookQuery(typed: words) else { return [] }
        func matches(_ title: String, _ authorLine: String) -> Bool {
            query.matches(title: title, authors: [authorLine])
        }
        let shelves = ShelfSettings.shared.usable
        var found: [FileItem] = []
        var shelved = Set<Int>()
        var shelfless: [ShelvedBook] = []   // their shelf was removed in Settings
        for book in file.books {
            guard let shelf = shelves.first(where: { $0.id == book.shelf }) else { shelfless.append(book); continue }
            shelved.insert(book.bookID)
            if matches(book.title, book.authors.joined(separator: " ")) { found.append(Self.item(for: book, shelf: shelf)) }
        }
        // The rest of the library: books not on a shelf.
        let library = currentCatalogBooks
        let left = BookOrbit.shared.excludedLibraries
        for book in library where !shelved.contains(book.bookID) && !(book.libraryID.map(left.contains) ?? false)
            && matches(book.title, book.authors.joined(separator: " ")) {
            found.append(Self.item(for: book))
        }
        // Books of a removed shelf that the library as last fetched doesn't have.
        let inLibrary = Set(library.map(\.bookID))
        for book in shelfless where !inLibrary.contains(book.bookID)
            && matches(book.title, book.authors.joined(separator: " ")) {
            found.append(Self.item(for: book, shelf: nil))
        }
        return found
    }

    /// The catalog's books, unless they came from another server than the one set up now.
    private var currentCatalogBooks: [CatalogBook] {
        guard let api = try? BookOrbit.shared.client(),
              catalog.server == api.server.absoluteString.lowercased() else { return [] }
        return catalog.books
    }

    /// Keeps the library as just fetched, brings the shelved books' details up to date with it,
    /// and notes which of them BookOrbit no longer has.
    func updateCatalog(_ books: [BookOrbitBook], server: String) {
        var fresh = BookCatalog()
        fresh.server = server
        fresh.fetched = Date()
        fresh.books = books.map {
            CatalogBook(bookID: $0.id, fileID: $0.readingFile?.id, format: $0.formatName, title: $0.title,
                        authors: $0.authors, hasCover: $0.hasCover, libraryID: $0.libraryID,
                        added: $0.added, modified: $0.modified)
        }
        .sorted { $0.bookID < $1.bookID }
        let missing = Set(file.books.map(\.bookID)).subtracting(fresh.books.map(\.bookID))
        let before = catalog.books, wasGone = gone
        catalog = fresh
        gone = missing
        try? fresh.save()
        if file.refresh(from: fresh.books) {
            save()   // tells the lists too
        } else if before != fresh.books || wasGone != missing {
            NotificationCenter.default.post(name: Self.changed, object: nil)
        }
    }

    /// A library book that isn't on a shelf, as a list row.
    private static func item(for book: CatalogBook) -> FileItem {
        FileItem(id: -Int64(book.bookID), path: ShelvedBook.orderKey(book.bookID), name: book.title,
                 kind: "BookOrbit ebook", size: 0, modified: book.modified, added: book.added, pages: 0, tags: [])
    }

    private static func item(for book: ShelvedBook, shelf: Shelf?) -> FileItem {
        FileItem(id: -Int64(book.bookID), path: book.orderKey, name: book.title, kind: "BookOrbit ebook",
                 size: 0, modified: book.placed, added: book.placed, pages: 0, tags: shelf.map { [$0.tag] } ?? [])
    }

    /// What dragging a shelved ebook carries: the same text as a book dragged out of a BookOrbit
    /// list, so the sidebar's shelves take it (an ebook has no file to drag).
    static func dragProvider(for item: FileItem) -> NSItemProvider {
        guard let id = ShelvedBook.bookID(fromKey: item.path) else { return NSItemProvider() }
        return NSItemProvider(object: (BookOrbit.dragPrefix + String(id)) as NSString)
    }

    /// "Author · EPUB" under a cover.
    func byline(of item: FileItem) -> String {
        guard let id = ShelvedBook.bookID(fromKey: item.path), let book = bookOrbitBook(id: id) else { return " " }
        return ([book.authorLine, book.formatName].filter { !$0.isEmpty }).joined(separator: " · ")
    }

    /// The book as BookOrbit's code knows it (to open it).
    func bookOrbitBook(_ item: FileItem) -> BookOrbitBook? {
        ShelvedBook.bookID(fromKey: item.path).flatMap(bookOrbitBook(id:))
    }

    /// A book from a shelf, or else from the library catalog.
    func bookOrbitBook(id: Int) -> BookOrbitBook? {
        if let book = shelved(id) {
            return BookOrbitBook(id: id, title: book.title, authors: book.authors, hasCover: book.hasCover,
                                 files: book.fileID.map { [.init(id: $0, format: book.format.lowercased(), role: "primary")] } ?? [],
                                 libraryID: nil, added: book.placed, modified: book.placed)
        }
        guard let book = catalog.books.first(where: { $0.bookID == id }) else { return nil }
        return BookOrbitBook(id: id, title: book.title, authors: book.authors, hasCover: book.hasCover,
                             files: book.fileID.map { [.init(id: $0, format: book.format.lowercased(), role: "primary")] } ?? [],
                             libraryID: book.libraryID, added: book.added, modified: book.modified)
    }

    // MARK: - Placing

    /// Puts a book on a shelf (nil: takes it off). Returns the shelf it was on before.
    @discardableResult
    func place(_ book: BookOrbitBook, on shelf: Shelf?) -> Shelf? {
        let before = shelved(book.id)
        push(file.place(book.id, as: shelf.map { Self.shelved(book, on: $0.id) }))
        save()
        return before.flatMap { old in ShelfSettings.shared.usable.first { $0.id == old.shelf } }
    }

    /// Moves ebooks (by id) to a shelf or off the shelves, from the list.
    func move(_ bookIDs: [Int], to shelf: Shelf?) {
        for id in bookIDs {
            // A book from the library that isn't on a shelf yet is put on one.
            guard let book = shelved(id) ?? shelf.flatMap({ shelf in
                bookOrbitBook(id: id).map { Self.shelved($0, on: shelf.id) }
            }) else { continue }
            push(file.place(id, as: shelf.map {
                var moved = book
                moved.shelf = $0.id
                return moved
            }))
        }
        save()
    }

    private static func shelved(_ book: BookOrbitBook, on shelfID: String) -> ShelvedBook {
        ShelvedBook(bookID: book.id, fileID: book.readingFile?.id, format: book.formatName,
                    shelf: shelfID, title: book.title, authors: book.authors, hasCover: book.hasCover)
    }

    // MARK: - Collections

    /// The BookOrbit collection a shelf is linked to.
    func collection(of shelf: Shelf) -> Int? { file.links[shelf.id] }

    /// The shelf (another than this one) already linked to a collection: only one can be.
    func otherShelf(than shelfID: String, linkedTo collection: Int) -> Shelf? {
        ShelfSettings.shared.shelves.first { $0.id != shelfID && file.links[$0.id] == collection }
    }

    func link(_ shelfID: String, to collection: Int?) {
        // A server changed since the last sync: the other links belong to the old one.
        if let api = try? BookOrbit.shared.client(), file.use(server: api.server.absoluteString.lowercased()) {
            problem = Self.serverChanged
        }
        guard file.link(shelfID, to: collection, shelves: ShelfSettings.shared.shelves.map(\.id)) else {
            problem = "Another shelf is already linked to that collection."
            return
        }
        save()
        Task { await sync() }
    }

    /// Shelves removed in Settings are no longer linked. Their ebooks are kept, as files keep
    /// their tag: they're found as books on no shelf, and are back if the shelf is restored.
    func shelvesRemoved(_ shelfIDs: [String]) {
        file.unlink(shelfIDs)
        save()
    }

    private static let serverChanged = "The BookOrbit server changed, so the shelves' collection links were cleared. Link them again in Settings ▸ Reading."

    private static func pushProblem(_ error: Error) -> String {
        "Couldn't change the BookOrbit collection: \(error.localizedDescription) Keeping a shelf in step with a collection needs an API key with “Read and write” access."
    }

    /// Tells BookOrbit about books that moved between shelves (when they're linked). A push that
    /// fails (offline, a read-only key) is retried by the next `sync` (see `noteAccepted`).
    private func push(_ changes: [CollectionChange]) {
        for change in changes {
            Task {
                do {
                    try await BookOrbit.shared.client().collection(change.collection, books: [change.bookID], add: change.add)
                    problem = nil
                    if file.noteAccepted(change) { try? file.save() }
                } catch {
                    problem = Self.pushProblem(error)
                }
            }
        }
    }

    /// Compares each linked shelf with its collection. Books added to the collection in
    /// BookOrbit come onto the shelf; books removed there leave it; books put on the shelf
    /// since last time go into the collection. The first time, both sides are merged.
    ///
    /// One runs at a time. Asked for during another (a shelf linked meanwhile), it runs after it.
    func sync() async {
        guard !syncing else { syncAgain = true; return }
        syncing = true
        defer { syncing = false }
        repeat {
            syncAgain = false
            await syncOnce()
        } while syncAgain
    }

    private func syncOnce() async {
        guard BookOrbit.shared.isSetUp, let api = try? BookOrbit.shared.client() else { return }
        let before = file
        if file.use(server: api.server.absoluteString.lowercased()) {
            problem = Self.serverChanged
        }
        let unlinked = file.dropDuplicateLinks(shelves: ShelfSettings.shared.shelves.map(\.id))
        for shelf in ShelfSettings.shared.usable {
            guard let start = file.startSync(of: shelf.id) else { continue }
            await sync(shelf, from: start, using: api)
        }
        let names = ShelfSettings.shared.shelves.filter { unlinked.contains($0.id) }.map { "“\($0.title)”" }
        if !names.isEmpty {
            problem = "Two shelves can't share a BookOrbit collection, so \(names.joined(separator: ", ")) was unlinked."
        }
        if file != before { save() }
    }

    /// Syncs one shelf. Whenever BookOrbit has answered, the shelf may have been linked to
    /// another collection meanwhile: then this stops, and the sync that asked for follows.
    private func sync(_ shelf: Shelf, from start: ShelfSyncStart, using api: BookOrbitClient) async {
        let books: [BookOrbitBook]
        // The whole collection, or nothing: a book that's missing from it comes off the shelf.
        do { books = try await api.books(in: .init(kind: .collection, number: start.collection), wholeOnly: true) } catch {
            problem = "Couldn't read the BookOrbit collection: \(error.localizedDescription)"
            return
        }
        guard file.isCurrent(start) else { return }
        let comparison = file.takeIn(books.map { Self.shelved($0, on: shelf.id) }, since: start)
        do {
            let added = file.booksToAdd(comparison)
            if !added.isEmpty {
                try await api.collection(start.collection, books: added, add: true)
                problem = nil
                guard file.isCurrent(start) else { return }
            }
            let removed = file.booksToRemove(comparison)
            if !removed.isEmpty {
                try await api.collection(start.collection, books: removed, add: false)
                problem = nil
                guard file.isCurrent(start) else { return }
            }
            file.finish(comparison, added: added, removed: removed)
        } catch {
            problem = Self.pushProblem(error)
        }
    }
}
