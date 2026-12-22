import Testing
@testable import TrouveCore

/// Keeping linked shelves and BookOrbit collections in step. The pile is linked to
/// collection 1, up next to collection 2.
struct EbookShelfSyncTests {
    private var file: EbookShelfFile = {
        var file = EbookShelfFile()
        file.links = ["pile": 1, "up-next": 2]
        file.seen = ["pile": [], "up-next": []]
        file.server = "https://books.example"
        return file
    }()

    private func book(_ id: Int, on shelf: String) -> ShelvedBook {
        ShelvedBook(bookID: id, fileID: nil, format: "EPUB", shelf: shelf, title: "Book \(id)", authors: [], hasCover: false)
    }

    private func shelf(of id: Int, in file: EbookShelfFile) -> [String] {
        file.books.filter { $0.bookID == id }.map(\.shelf)
    }

    /// One `sync` of one shelf, with BookOrbit accepting everything.
    /// `meanwhile` happens after BookOrbit has read the collection and before its answer arrives.
    private func sync(_ file: inout EbookShelfFile, _ shelf: String, collection: inout Set<Int>,
                      meanwhile: (inout EbookShelfFile, inout Set<Int>) -> Void = { _, _ in }) {
        guard let start = file.startSync(of: shelf) else { return }
        let fetched = collection.sorted().map { book($0, on: shelf) }
        meanwhile(&file, &collection)
        guard file.isCurrent(start) else { return }
        let comparison = file.takeIn(fetched, since: start)
        let added = file.booksToAdd(comparison)
        collection.formUnion(added)
        let removed = file.booksToRemove(comparison)
        collection.subtract(removed)
        file.finish(comparison, added: added, removed: removed)
    }

    @Test mutating func theFirstComparisonMergesBothSides() {
        file.seen = [:]
        _ = file.place(1, as: book(1, on: "pile"))
        var pile: Set = [2]
        sync(&file, "pile", collection: &pile)
        #expect(pile == [1, 2])
        #expect(Set(file.books.map(\.bookID)) == [1, 2])
        #expect(file.seen["pile"] == [1, 2])
    }

    @Test mutating func changesMadeInBookOrbitComeOntoTheShelf() {
        var pile: Set = [1]
        sync(&file, "pile", collection: &pile)
        #expect(shelf(of: 1, in: file) == ["pile"])
        pile = []
        sync(&file, "pile", collection: &pile)
        #expect(file.books.isEmpty)
        #expect(file.seen["pile"] == [])
    }

    @Test mutating func aFailedPushDoesNotDropTheBook() {
        let changes = file.place(1, as: book(1, on: "pile"))
        #expect(changes == [CollectionChange(bookID: 1, shelf: "pile", collection: 1, add: true)])
        // The push fails, so it isn't noted: the next sync keeps the book and asks again.
        let comparison = file.takeIn([], since: file.startSync(of: "pile")!)
        #expect(shelf(of: 1, in: file) == ["pile"])
        #expect(file.booksToAdd(comparison) == [1])
        // That fails too: still nothing is noted.
        #expect(file.seen["pile"] == [])
    }

    @Test mutating func aFailedRemovalDoesNotBringTheBookBack() {
        var pile: Set = [1]
        sync(&file, "pile", collection: &pile)
        let result1 = file.place(1, as: nil)
        #expect(result1 == [CollectionChange(bookID: 1, shelf: "pile", collection: 1, add: false)])
        // The removal fails: BookOrbit still has the book, and `seen` still does too.
        for _ in 1...2 {
            let comparison = file.takeIn([book(1, on: "pile")], since: file.startSync(of: "pile")!)
            #expect(file.books.isEmpty)
            #expect(file.booksToRemove(comparison) == [1])
        }
        sync(&file, "pile", collection: &pile)
        #expect(pile.isEmpty)
        #expect(file.books.isEmpty)
    }

    @Test mutating func anAcceptedPushIsNoted() {
        let add = file.place(1, as: book(1, on: "pile"))[0]
        let result2 = file.noteAccepted(add)
        #expect(result2)
        let result3 = file.noteAccepted(add)
        #expect(result3)
        #expect(file.seen["pile"] == [1])
        let remove = file.place(1, as: nil)[0]
        let result4 = file.noteAccepted(remove)
        #expect(result4)
        #expect(file.seen["pile"] == [])
    }

    @Test mutating func aPushOvertakenByAnotherChangeIsNotNoted() {
        let add = file.place(1, as: book(1, on: "pile"))[0]
        _ = file.place(1, as: nil)
        let result5 = file.noteAccepted(add)
        #expect(!result5)
        _ = file.place(2, as: book(2, on: "pile"))
        file.links["pile"] = 9
        let result6 = file.noteAccepted(CollectionChange(bookID: 2, shelf: "pile", collection: 1, add: true))
        #expect(!result6)
        #expect(file.seen["pile"] == [])
    }

    @Test mutating func movingBetweenShelvesRemovesFromTheOldCollection() {
        var pile: Set = [1], upNext: Set<Int> = []
        sync(&file, "pile", collection: &pile)
        #expect(file.place(1, as: book(1, on: "up-next")) == [
            CollectionChange(bookID: 1, shelf: "pile", collection: 1, add: false),
            CollectionChange(bookID: 1, shelf: "up-next", collection: 2, add: true),
        ])
        // Both pushes fail: the next sync makes both changes.
        sync(&file, "pile", collection: &pile)
        sync(&file, "up-next", collection: &upNext)
        #expect(pile.isEmpty)
        #expect(upNext == [1])
        #expect(shelf(of: 1, in: file) == ["up-next"])
    }

    @Test mutating func unlinkedShelvesAndReplacingInPlacePushNothing() {
        let result7 = file.place(1, as: book(1, on: "shelf"))
        #expect(result7 == [])
        _ = file.place(2, as: book(2, on: "pile"))
        let result8 = file.place(2, as: book(2, on: "pile"))
        #expect(result8 == [])
        #expect(file.books.count == 2)
    }

    /// A book is on one shelf at most, so one that's in two linked collections ends up on the
    /// shelf compared last, and leaves the other collection at the sync after.
    @Test mutating func aBookInTwoCollectionsEndsUpInOne() {
        file.seen = [:]
        var pile: Set = [1], upNext: Set = [1]
        sync(&file, "pile", collection: &pile)
        sync(&file, "up-next", collection: &upNext)
        #expect(shelf(of: 1, in: file) == ["up-next"])
        for _ in 1...2 {
            sync(&file, "pile", collection: &pile)
            sync(&file, "up-next", collection: &upNext)
        }
        #expect(pile.isEmpty)
        #expect(upNext == [1])
        #expect(shelf(of: 1, in: file) == ["up-next"])
    }

    @Test mutating func anotherServerClearsTheLinks() {
        _ = file.place(1, as: book(1, on: "pile"))
        let result9 = file.use(server: "https://books.example")
        #expect(!result9)
        #expect(file.links == ["pile": 1, "up-next": 2])
        let result10 = file.use(server: "https://other.example")
        #expect(result10)
        #expect(file.links.isEmpty)
        #expect(file.seen.isEmpty)
        #expect(file.server == "https://other.example")
        #expect(shelf(of: 1, in: file) == ["pile"])   // the shelves keep their books
    }

    @Test mutating func aFileFromBeforeTheServerWasKeptKeepsItsLinks() {
        file.server = nil
        let result11 = file.use(server: "https://books.example")
        #expect(!result11)
        #expect(file.links.count == 2)
        #expect(file.server == "https://books.example")
    }

    // MARK: Links

    @Test mutating func aCollectionCanHaveOnlyOneShelf() {
        let shelves = ["pile", "up-next"]
        let refused = file.link("up-next", to: 1, shelves: shelves)
        #expect(!refused)
        #expect(file.links == ["pile": 1, "up-next": 2])
        // Again to its own, to none, and then to the one that's free now.
        let same = file.link("pile", to: 1, shelves: shelves)
        let none = file.link("pile", to: nil, shelves: shelves)
        let freed = file.link("up-next", to: 1, shelves: shelves)
        #expect(same && none && freed)
        #expect(file.links == ["up-next": 1])
        #expect(file.seen["up-next"] == nil)
    }

    @Test mutating func aRemovedShelfDoesNotHoldItsCollection() {
        _ = file.place(1, as: book(1, on: "pile"))
        let linked = file.link("up-next", to: 1, shelves: ["up-next"])
        #expect(linked)
        #expect(file.links == ["up-next": 1])
        file.unlink(["up-next"])
        #expect(file.links.isEmpty)
        #expect(shelf(of: 1, in: file) == ["pile"])   // its books are kept
    }

    /// Two shelves saved with one collection used to empty both shelves and the collection.
    @Test mutating func shelvesSharingACollectionLoseNothing() {
        file.links = ["pile": 1, "up-next": 1]
        file.seen = [:]
        _ = file.place(1, as: book(1, on: "pile"))
        _ = file.place(2, as: book(2, on: "up-next"))
        let dropped = file.dropDuplicateLinks(shelves: ["up-next", "pile"])
        #expect(dropped == ["pile"])
        var shared: Set<Int> = []
        for _ in 1...3 {
            sync(&file, "up-next", collection: &shared)
            sync(&file, "pile", collection: &shared)
        }
        #expect(shared == [2])
        #expect(shelf(of: 1, in: file) == ["pile"])
        #expect(shelf(of: 2, in: file) == ["up-next"])
    }

    // MARK: Changes during a sync

    /// This used to note the old collection's books as seen in the new one, and the next sync
    /// then took every book the new one didn't have off the shelf.
    @Test mutating func linkingElsewhereDuringASyncKeepsTheShelf() {
        file.seen = [:]
        for id in 1...3 { _ = file.place(id, as: book(id, on: "pile")) }
        var old: Set = [7], new: Set = [3]
        sync(&file, "pile", collection: &old) { file, _ in
            _ = file.link("pile", to: 9, shelves: ["pile", "up-next"])
        }
        #expect(file.seen["pile"] == nil)
        sync(&file, "pile", collection: &new)
        #expect(Set(file.books.map(\.bookID)) == [1, 2, 3])
        #expect(new == [1, 2, 3])
        #expect(old == [7])
    }

    @Test mutating func aBookPlacedDuringTheFetchStays() {
        var pile: Set<Int> = []
        sync(&file, "pile", collection: &pile) { file, collection in
            for change in file.place(1, as: ShelvedBook(bookID: 1, fileID: nil, format: "", shelf: "pile", title: "", authors: [], hasCover: false)) {
                collection.insert(change.bookID)
                _ = file.noteAccepted(change)
            }
        }
        #expect(shelf(of: 1, in: file) == ["pile"])
        #expect(pile == [1])
    }

    @Test mutating func aBookTakenOffDuringTheFetchStaysOff() {
        var pile: Set = [1]
        sync(&file, "pile", collection: &pile)
        sync(&file, "pile", collection: &pile) { file, collection in
            for change in file.place(1, as: nil) {
                collection.remove(change.bookID)
                _ = file.noteAccepted(change)
            }
        }
        #expect(file.books.isEmpty)
        #expect(pile.isEmpty)
    }

    /// Put on the shelf while the sync was sending its changes, and the push failed.
    @Test mutating func aBookNotAcceptedDuringTheSyncIsNotNoted() {
        let comparison = file.takeIn([], since: file.startSync(of: "pile")!)
        _ = file.place(1, as: book(1, on: "pile"))
        file.finish(comparison, added: [], removed: [])
        #expect(file.seen["pile"] == [])
        var pile: Set<Int> = []
        sync(&file, "pile", collection: &pile)
        #expect(shelf(of: 1, in: file) == ["pile"])
        #expect(pile == [1])
    }
}
