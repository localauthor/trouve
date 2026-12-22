import Foundation

// Keeping linked shelves and their BookOrbit collections in step: what to change, and when
// to note it as done. No networking here; `EbookShelves` in the app talks to BookOrbit.
//
// The rule behind all of it: a book is noted in `seen` only once BookOrbit has accepted the
// change. A change that fails is then tried again, and is never mistaken for one made in
// BookOrbit.

/// A book to add to, or remove from, the collection a shelf is linked to.
public struct CollectionChange: Equatable, Sendable {
    public var bookID: Int
    public var shelf: String
    public var collection: Int
    public var add: Bool

    public init(bookID: Int, shelf: String, collection: Int, add: Bool) {
        self.bookID = bookID
        self.shelf = shelf
        self.collection = collection
        self.add = add
    }
}

/// What a shelf's sync started from. Fetching the collection takes a while, and the shelf can
/// be changed or linked elsewhere meanwhile.
public struct ShelfSyncStart: Equatable, Sendable {
    public var shelf: String
    public var collection: Int
    var server: String?
    /// `seen` as it was before fetching: changes BookOrbit accepts during the fetch may or may
    /// not be in what it sends, so they don't count as seen yet. Nil: never compared.
    var seen: [Int]?
}

/// A linked shelf's collection as just fetched, with what was known of it before.
public struct ShelfComparison: Sendable {
    public var shelf: String
    /// The books in the collection now.
    public var collection: Set<Int>
    /// The books it held when last compared (empty the first time).
    public var seen: Set<Int>
    /// Never compared before, so both sides are merged.
    public var first: Bool
}

extension EbookShelfFile {
    /// Puts `book` on the shelf it names in place of wherever `bookID` was (nil: takes it off
    /// the shelves). Returns what linked collections have to hear of it.
    public mutating func place(_ bookID: Int, as book: ShelvedBook?) -> [CollectionChange] {
        let old = books.first { $0.bookID == bookID }?.shelf
        books.removeAll { $0.bookID == bookID }
        if let book { books.append(book) }
        guard old != book?.shelf else { return [] }
        return [(old, false), (book?.shelf, true)].compactMap { shelf, add in
            guard let shelf, let collection = links[shelf] else { return nil }
            return CollectionChange(bookID: bookID, shelf: shelf, collection: collection, add: add)
        }
    }

    /// Notes a change BookOrbit has accepted. Returns false, noting nothing, if the shelf is
    /// no longer linked to that collection or the book has moved again since.
    public mutating func noteAccepted(_ change: CollectionChange) -> Bool {
        guard links[change.shelf] == change.collection else { return false }
        let onShelf = books.contains { $0.bookID == change.bookID && $0.shelf == change.shelf }
        guard onShelf == change.add else { return false }
        if change.add {
            if !(seen[change.shelf]?.contains(change.bookID) ?? true) { seen[change.shelf]?.append(change.bookID) }
        } else {
            seen[change.shelf]?.removeAll { $0 == change.bookID }
        }
        return true
    }

    /// Collection numbers belong to one server: when `server` is another one than before, the
    /// links and what was seen are forgotten (the shelves keep their books), rather than
    /// applied to whatever collection has the same number there. Returns true if they were.
    public mutating func use(server: String) -> Bool {
        let changed = self.server != nil && self.server != server
        if changed {
            links = [:]
            seen = [:]
        }
        self.server = server
        return changed
    }

    // MARK: Links

    /// Links a shelf to a collection (nil: to none). Returns false, changing nothing, if another
    /// of `shelves` (the ids of the shelves there are) has that collection: a book is on one
    /// shelf at most, so two shelves on one collection would each take the other's books out.
    public mutating func link(_ shelfID: String, to collection: Int?, shelves: [String]) -> Bool {
        if let collection {
            let others = links.filter { $0.key != shelfID && $0.value == collection }.map(\.key)
            guard !others.contains(where: shelves.contains) else { return false }
            unlink(others)   // left from shelves that were removed
        }
        links[shelfID] = collection
        seen[shelfID] = nil   // the next comparison merges what both have
        return true
    }

    /// Forgets the links of these shelves (they were removed). Their books are kept.
    public mutating func unlink(_ shelfIDs: [String]) {
        for id in shelfIDs {
            links[id] = nil
            seen[id] = nil
        }
    }

    /// Leaves each collection with one shelf, the first of `shelves` linked to it (files saved
    /// before `link` refused a second one). Returns the shelves unlinked.
    public mutating func dropDuplicateLinks(shelves: [String]) -> [String] {
        var taken = Set<Int>()
        var dropped: [String] = []
        for id in shelves + links.keys.filter({ !shelves.contains($0) }).sorted() {
            guard let collection = links[id], !taken.insert(collection).inserted else { continue }
            dropped.append(id)
        }
        unlink(dropped)
        return dropped
    }

    // MARK: Comparing

    /// Call before fetching the shelf's collection. Nil if the shelf isn't linked.
    public func startSync(of shelfID: String) -> ShelfSyncStart? {
        links[shelfID].map { ShelfSyncStart(shelf: shelfID, collection: $0, server: server, seen: seen[shelfID]) }
    }

    /// Whether the shelf is still linked as it was at `start`. If not, what was fetched or
    /// changed says nothing about the shelf any more, and mustn't be noted.
    public func isCurrent(_ start: ShelfSyncStart) -> Bool {
        links[start.shelf] == start.collection && server == start.server
    }

    /// Brings what changed in BookOrbit onto the shelf: books added to its collection (the
    /// first time, everything there) come onto it, books removed there leave it.
    /// `fetched` is the collection's books, each as it would be shelved here.
    public mutating func takeIn(_ fetched: [ShelvedBook], since start: ShelfSyncStart) -> ShelfComparison {
        let shelfID = start.shelf
        let comparison = ShelfComparison(shelf: shelfID, collection: Set(fetched.map(\.bookID)),
                                         seen: Set(start.seen ?? []), first: start.seen == nil)
        let onShelf = bookIDs(on: shelfID)
        for book in fetched where !onShelf.contains(book.bookID) && (comparison.first || !comparison.seen.contains(book.bookID)) {
            books.removeAll { $0.bookID == book.bookID }
            books.append(book)
        }
        for id in comparison.seen.subtracting(comparison.collection) where onShelf.contains(id) {
            books.removeAll { $0.bookID == id && $0.shelf == shelfID }
        }
        return comparison
    }

    /// On the shelf but not in the collection (the first time, or put there while offline).
    public func booksToAdd(_ comparison: ShelfComparison) -> [Int] {
        books.filter {
            $0.shelf == comparison.shelf && !comparison.collection.contains($0.bookID)
                && (comparison.first || !comparison.seen.contains($0.bookID))
        }.map(\.bookID)
    }

    /// In the collection, seen before, but no longer on the shelf: taken off here (or moved to
    /// another shelf), so BookOrbit still has to hear of it.
    public func booksToRemove(_ comparison: ShelfComparison) -> [Int] {
        let shelved = bookIDs(on: comparison.shelf)
        return comparison.collection.filter { comparison.seen.contains($0) && !shelved.contains($0) }.sorted()
    }

    /// Notes what the collection holds once BookOrbit has accepted `added` and `removed`. Only
    /// that, not what's on the shelf now: a book put there meanwhile may not be accepted.
    public mutating func finish(_ comparison: ShelfComparison, added: [Int], removed: [Int]) {
        seen[comparison.shelf] = comparison.collection.union(added).subtracting(removed).sorted()
    }

    private func bookIDs(on shelfID: String) -> Set<Int> {
        Set(books.filter { $0.shelf == shelfID }.map(\.bookID))
    }
}
