import Foundation
import Testing
@testable import TrouveCore

/// The reading shelves: their tags, the last page seen, and the order of Up next.
struct ReadingTests {
    let indexURL: URL
    let db: IndexDatabase

    init() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("trouve-reading-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        indexURL = folder.appendingPathComponent("index.sqlite")
        db = try IndexDatabase(fileURL: indexURL)
    }

    private func save(_ files: [(path: String, tags: [String])]) throws {
        try db.save(files.map {
            FileRecord(path: $0.path, name: ($0.path as NSString).lastPathComponent, kind: "PDF document", size: 1,
                       modified: 1_000, added: 1_000, pages: 300, labels: "", tags: $0.tags, content: "")
        })
    }

    private let shelves = Shelf.defaults
    private var upNext: Shelf { shelves[1] }

    @Test func shelvesComeFromTags() {
        #expect(shelves.shelf(tag: "Up next")?.id == "up-next")
        #expect(shelves.shelf(tag: "up NEXT")?.id == "up-next")       // capitals don't matter
        #expect(shelves.shelf(tag: "Reading now")?.id == "reading-now")   // the first version's tag
        #expect(shelves.shelf(tag: "Upnext") == nil)
        #expect(shelves.shelf(typed: "up-next")?.id == "up-next")       // typed on the command line
        #expect(shelves.shelf(typed: "reading now")?.id == "reading-now")
        #expect(shelves.shelf(typed: "nope") == nil)
        #expect(shelves.shelf(of: ["history", "Pile"])?.id == "pile")
        #expect(shelves.shelf(of: ["history"]) == nil)
        let custom = [Shelf(id: "x", title: "Read later", symbol: "book")]
        #expect(custom.shelf(typed: "read-later")?.id == "x")
    }

    @Test func shelvesAreSavedAndLoaded() throws {
        let url = indexURL.deletingLastPathComponent().appendingPathComponent("shelves.json")
        #expect(ShelfList.load(from: url) == Shelf.defaults)          // nothing saved yet
        let custom = Shelf.defaults + [Shelf(title: "Projects", symbol: "graduationcap")]
        try ShelfList.save(custom, to: url)
        #expect(ShelfList.load(from: url) == custom)
        // Saved before the name was the tag: the tag (which files have) becomes the name.
        try Data(#"[{"id":"x","title":"Projects","symbol":"book","tag":"read-later"},{"id":"y","title":"Pile","symbol":"tray","tag":""}]"#.utf8)
            .write(to: url)
        #expect(ShelfList.load(from: url).map(\.title) == ["read-later", "Pile"])
    }

    @Test func renamingRetagsTheFilesAndKeepsTheirOtherTags() throws {
        let folder = indexURL.deletingLastPathComponent()
        func file(_ name: String, _ tags: [String]) throws -> URL {
            let url = folder.appendingPathComponent(name)
            try Data("x".utf8).write(to: url)
            try (url as NSURL).setResourceValue(tags, forKey: .tagNamesKey)
            return url
        }
        let a = try file("a.pdf", ["novels", "reading now", "red"])
        let b = try file("b.pdf", ["Reading Now", "Currently"])   // already has the new name too
        let c = try file("c.pdf", ["novels"])
        let locked = try file("d.pdf", ["Reading Now"])
        try (locked as NSURL).setResourceValue(true, forKey: .isUserImmutableKey)
        defer { try? (locked as NSURL).setResourceValue(false, forKey: .isUserImmutableKey) }

        let result = ShelfRename.retag([a, b, c, locked], from: "Reading Now", to: "Currently")
        #expect(result.changed.map(\.path) == [a.path, b.path])
        #expect(result.failed == ["d.pdf"])
        func tags(_ url: URL) throws -> [String] { try url.resourceValues(forKeys: [.tagNamesKey]).tagNames ?? [] }
        #expect(try tags(a) == ["novels", "Currently", "red"])
        #expect(try tags(b) == ["Currently"])
        #expect(try tags(c) == ["novels"])
        #expect(try tags(locked) == ["Reading Now"])
    }

    @Test func filterFindsWholeTagsOnly() throws {
        try save([("/b/a.pdf", ["Pile"]), ("/b/b.pdf", ["pile", "x"]), ("/b/c.pdf", ["Pile of old"]), ("/b/d.pdf", [])])
        let found = try db.listFiles(inside: nil, filter: shelves[2].filter).map(\.path).sorted()
        #expect(found == ["/b/a.pdf", "/b/b.pdf"])
    }

    @Test func findsDroppedFilesHoweverTheirAccentsAreWritten() throws {
        let composed = "/b/Žofie \u{e9}.pdf"                  // é as one character
        let decomposed = composed.decomposedStringWithCanonicalMapping   // e + accent
        #expect(Array(composed.utf8) != Array(decomposed.utf8))
        try save([(composed, []), ("/b/plain.pdf", [])])
        let found = db.files(at: [URL(fileURLWithPath: decomposed), URL(fileURLWithPath: "/elsewhere/x.pdf"),
                                  URL(fileURLWithPath: "/b/plain.pdf")])
        #expect(found.map { $0?.path } == [composed, nil, "/b/plain.pdf"])
        #expect(IndexDatabase.pathForms(of: URL(fileURLWithPath: composed)).count == 2)   // both spellings
    }

    @Test func theLastPageComesWithItsPrintedLabel() throws {
        try db.save([FileRecord(path: "/b/book.pdf", name: "book.pdf", kind: "PDF document", size: 1, modified: 1_000,
                                added: 1_000, pages: 4, labels: "i\nii\n1\n2", tags: [], content: "")])
        let store = try ReadingStore(indexURL: indexURL)
        try store.setLastPage(LastPage(page: 2, pageCount: 4, date: Date()), of: "/b/book.pdf")
        #expect(try store.lastPage(of: "/b/book.pdf")?.label == "ii")
        try store.setLastPage(LastPage(page: 2, pageCount: 4, date: Date()), of: "/b/other.pdf")   // not indexed
        #expect(try store.lastPage(of: "/b/other.pdf")?.label == nil)
    }

    @Test func remembersLastPages() throws {
        let store = try ReadingStore(indexURL: indexURL)
        #expect(try store.lastPage(of: "/b/a.pdf") == nil)
        let page = LastPage(page: 214, pageCount: 838, date: Date(timeIntervalSince1970: 1_700_000_000))
        try store.setLastPage(page, of: "/b/a.pdf")
        #expect(try store.lastPage(of: "/b/a.pdf") == page)
        try store.setLastPage(LastPage(page: 215, pageCount: 838, date: page.date), of: "/b/a.pdf")
        #expect(try store.lastPage(of: "/b/a.pdf")?.page == 215)
        try store.setOrder(["/b/a.pdf"], of: "pile")
        // Renamed in Trouvé: the page and its place go with it.
        try store.move(from: "/b/a.pdf", to: "/b/renamed.pdf")
        #expect(try store.lastPage(of: "/b/a.pdf") == nil)
        #expect(try store.lastPage(of: "/b/renamed.pdf")?.page == 215)
        #expect(try store.orders()["pile"] == ["/b/renamed.pdf"])
    }

    @Test func aRenamedFolderTakesWhatIsInItAlong() throws {
        let store = try ReadingStore(indexURL: indexURL)
        let page = LastPage(page: 7, pageCount: 20, date: Date(timeIntervalSince1970: 1_700_000_000))
        for path in ["/b/Old/a.pdf", "/b/Old/deep/é.pdf", "/b/Older/c.pdf"] { try store.setLastPage(page, of: path) }
        try store.setOrder(["/b/Old/deep/é.pdf", "/b/Older/c.pdf"], of: "pile")
        try store.move(from: "/b/Old", to: "/b/Né w")
        #expect(try store.lastPage(of: "/b/Né w/a.pdf") == page)
        #expect(try store.lastPage(of: "/b/Né w/deep/é.pdf") == page)
        #expect(try store.lastPage(of: "/b/Older/c.pdf") == page)   // only starts the same
        #expect(try store.lastPage(of: "/b/Old/a.pdf") == nil)
        #expect(try store.orders()["pile"] == ["/b/Né w/deep/é.pdf", "/b/Older/c.pdf"])
        // A watched folder inside a watched folder: both are said to have moved.
        try store.move(from: "/b/Old/deep", to: "/b/Né w/deep")
        #expect(try store.lastPage(of: "/b/Né w/deep/é.pdf") == page)

        #expect(path("/b/Old", afterMoving: "/b/Old", to: "/c") == "/c")
        #expect(path("/b/Old/x/y.pdf", afterMoving: "/b/Old", to: "/c") == "/c/x/y.pdf")
        #expect(path("/b/Older/y.pdf", afterMoving: "/b/Old", to: "/c") == "/b/Older/y.pdf")
    }

    @Test func accentsAreFoundHoweverTheyAreWritten() throws {
        let store = try ReadingStore(indexURL: indexURL)
        let composed = "/b/Bront\u{EB}.pdf", decomposed = "/b/Bronte\u{308}.pdf"
        try store.setLastPage(LastPage(page: 5, pageCount: 9, date: Date()), of: composed)
        #expect(try store.lastPage(of: decomposed)?.page == 5)
        try store.move(from: decomposed, to: "/b/plain.pdf")
        #expect(try store.lastPage(of: "/b/plain.pdf")?.page == 5)
        #expect(try store.lastPage(of: composed) == nil)
    }

    @Test func savingDoesNotWaitForTheIndex() throws {
        let store = try ReadingStore(indexURL: indexURL)
        // As while the index is compacted.
        let other = try SQLiteConnection(path: indexURL.path)
        try other.execute("BEGIN IMMEDIATE")
        let start = Date()
        try store.setLastPage(LastPage(page: 2, pageCount: 9, date: Date()), of: "/b/a.pdf")
        try store.setOrder(["/b/a.pdf"], of: "pile")
        #expect(Date().timeIntervalSince(start) < 2)
        #expect(try store.lastPage(of: "/b/a.pdf")?.page == 2)
        try other.execute("ROLLBACK")
    }

    @Test func whatTheIndexKeptIsTakenOverOnce() throws {
        let old = try SQLiteConnection(path: indexURL.path)
        try old.execute("CREATE TABLE reading (path TEXT PRIMARY KEY, page INTEGER, pages INTEGER, opened REAL, up_next REAL)")
        try old.execute("CREATE TABLE shelf_order (shelf TEXT NOT NULL, path TEXT NOT NULL, position REAL NOT NULL, PRIMARY KEY (shelf, path))")
        try old.execute("INSERT INTO reading (path, page, pages, opened) VALUES ('/b/read.pdf', 4, 10, 0)")
        try old.execute("INSERT INTO shelf_order VALUES ('pile', '/b/two.pdf', 1), ('pile', '/b/one.pdf', 0)")
        // trouve-search, before Trouvé has opened the database.
        let early = try ReadingStore(readOnlyAt: indexURL)
        #expect(try early.lastPage(of: "/b/read.pdf")?.page == 4)

        var store = try ReadingStore(indexURL: indexURL)
        #expect(try store.lastPage(of: "/b/read.pdf")?.page == 4)
        #expect(try store.orders() == ["pile": ["/b/one.pdf", "/b/two.pdf"]])
        try store.setOrder([], of: "pile")
        store.close()
        store = try ReadingStore(indexURL: indexURL)
        #expect(try store.orders().isEmpty)   // not taken over again
        #expect(try ReadingStore(readOnlyAt: indexURL).orders().isEmpty)
    }

    @Test func aDamagedFileIsSetAside() throws {
        let file = ReadingStore.fileURL(beside: indexURL)
        try Data(repeating: 65, count: 4096).write(to: file)
        let store = try ReadingStore(indexURL: indexURL)
        try store.setOrder(["/b/a.pdf"], of: "pile")
        #expect(try store.orders() == ["pile": ["/b/a.pdf"]])
        #expect(FileManager.default.fileExists(atPath: indexURL.deletingLastPathComponent().appendingPathComponent("reading-damaged.sqlite").path))
    }

    @Test func eachShelfKeepsItsOrder() throws {
        let store = try ReadingStore(indexURL: indexURL)
        try store.setLastPage(LastPage(page: 3, pageCount: 9, date: Date()), of: "/b/b.pdf")
        try store.setOrder(["/b/c.pdf", "/b/a.pdf", "/b/b.pdf"], of: "up-next")
        try store.setOrder(["/b/z.pdf", "/b/y.pdf"], of: "pile")
        #expect(try store.orders() == ["up-next": ["/b/c.pdf", "/b/a.pdf", "/b/b.pdf"], "pile": ["/b/z.pdf", "/b/y.pdf"]])
        try store.setOrder(["/b/a.pdf"], of: "up-next")
        #expect(try store.orders()["up-next"] == ["/b/a.pdf"])
        #expect(try store.orders()["pile"] == ["/b/z.pdf", "/b/y.pdf"])
        #expect(try store.lastPage(of: "/b/b.pdf")?.page == 3)   // losing its place keeps its page
    }

    @Test func theFirstVersionsUpNextOrderIsKept() throws {
        // The first version had only Up next's order, in reading.up_next.
        let old = try SQLiteConnection(path: indexURL.path)
        try old.execute("CREATE TABLE reading (path TEXT PRIMARY KEY, page INTEGER, pages INTEGER, opened REAL, up_next REAL)")
        try old.execute("INSERT INTO reading (path, up_next) VALUES ('/b/two.pdf', 1), ('/b/one.pdf', 0)")
        try old.execute("INSERT INTO reading (path, page, pages, opened) VALUES ('/b/read.pdf', 4, 10, 0)")
        let store = try ReadingStore(indexURL: indexURL)
        #expect(try store.orders() == ["up-next": ["/b/one.pdf", "/b/two.pdf"]])
        #expect(try store.lastPage(of: "/b/read.pdf")?.page == 4)
    }

    @Test func listsAShelfForTheCommandLine() throws {
        try save([("/b/zeta.pdf", ["Up next"]), ("/b/alpha.pdf", ["Up next"]), ("/b/mid.pdf", ["Up next"]),
                  ("/b/other.pdf", ["Pile"])])
        let store = try ReadingStore(indexURL: indexURL)
        try store.setOrder(["/b/mid.pdf", "/b/zeta.pdf"], of: upNext.id)
        try store.setOrder(["/b/mid.pdf"], of: "pile")   // another shelf's order doesn't count
        try store.setLastPage(LastPage(page: 12, pageCount: 300, date: Date()), of: "/b/zeta.pdf")

        let reader = try ReadingStore(readOnlyAt: indexURL)
        let entries = try reader.entries(on: upNext)
        // Placed ones in their order, then the rest (tagged in Finder) by name.
        #expect(entries.map(\.path) == ["/b/mid.pdf", "/b/zeta.pdf", "/b/alpha.pdf"])
        #expect(entries[1].lastPage?.page == 12)
        #expect(try reader.entries(on: shelves[2]).map(\.path) == ["/b/other.pdf"])
        #expect(try reader.entries(on: upNext, inside: ["/elsewhere"]).isEmpty)
    }

    @Test func readOnlyStoreWithoutTheTable() throws {
        try save([("/b/a.pdf", ["Shelf"])])   // an index from before the shelves
        let reader = try ReadingStore(readOnlyAt: indexURL)
        #expect(try reader.orders().isEmpty)
        #expect(try reader.lastPages(of: ["/b/a.pdf"]).isEmpty)
        #expect(try reader.entries(on: shelves[3]).map(\.path) == ["/b/a.pdf"])
    }
}

struct PageLabelTests {
    @Test func aLabelIsShownOnlyWhenItIsNotThePageNumber() {
        #expect(LastPage.label(of: 2, in: "i\nii\n1\n2") == "ii")
        #expect(LastPage.label(of: 4, in: "i\nii\n1\n2") == "2")
        #expect(LastPage.label(of: 3, in: "1\n2\n3") == nil)
        #expect(LastPage.label(of: 9, in: "1\n2\n3") == nil)
        #expect(LastPage.label(of: 1, in: "") == nil)
        #expect(LastPage.label(of: 1, in: nil) == nil)
    }
}
