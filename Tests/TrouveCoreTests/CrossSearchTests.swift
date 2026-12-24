import Foundation
import Testing
@testable import TrouveCore

/// Searching several databases at once.
struct CrossSearchTests {
    let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("trouve-cross-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func index(_ name: String, _ files: [(path: String, content: String)]) throws -> IndexDatabase {
        let db = try IndexDatabase(fileURL: folder.appendingPathComponent("\(name).sqlite"))
        try db.save(files.map {
            FileRecord(path: $0.path, name: ($0.path as NSString).lastPathComponent, kind: "Document", size: 1,
                       modified: 1_000, added: 1_000, pages: 0, labels: "", tags: [], content: $0.content)
        })
        return db
    }

    @Test func mergesBestFirstWithIDsOfTheirOwn() throws {
        let a = try index("a", [("/a/one.txt", "meridian once"), ("/a/two.txt", "nothing here")])
        let b = try index("b", [("/b/three.txt", "meridian meridian meridian meridian")])
        let result = try CrossSearch.search(typed: "meridian", in: [
            .init(key: "A", name: "Alpha", db: a), .init(key: "B", name: "Beta", db: b),
        ])
        #expect(Set(result.items.map(\.path)) == ["/a/one.txt", "/b/three.txt"])
        #expect(Set(result.items.map(\.id)).count == 2)   // the two indexes both have an id 1
        #expect(result.items.allSatisfy { $0.id > 1_000_000_000 })   // never taken for an index's own
        let first = try #require(result.items.first)
        #expect(first.path == "/b/three.txt")        // more matches, better score
        #expect(first.databases == ["Beta"])
        #expect(result.origins[first.id] == [CrossSearch.Origin(key: "B", id: 1)])
    }

    @Test func aFileInTwoDatabasesIsListedOnce() throws {
        let a = try index("a", [("/shared/paper.pdf", "bewilderment")])
        let b = try index("b", [("/other.txt", "x"), ("/shared/paper.pdf", "bewilderment")])
        let result = try CrossSearch.search(typed: "bewilderment", in: [
            .init(key: "A", name: "Alpha", db: a), .init(key: "B", name: "Beta", db: b),
        ])
        #expect(result.items.count == 1)
        #expect(result.items[0].databases == ["Alpha", "Beta"])
        #expect(Set(result.origins[result.items[0].id] ?? []) == [.init(key: "A", id: 1), .init(key: "B", id: 2)])
    }

    @Test func aFileKeepsItsIDWhenTheSearchIsDoneAgain() throws {
        let a = try index("a", [("/keep/one.txt", "meridian")])
        let b = try index("b", [("/keep/two.txt", "nothing yet")])
        let sources: [CrossSearch.Source] = [.init(key: "A", name: "Alpha", db: a), .init(key: "B", name: "Beta", db: b)]
        let before = try #require(try CrossSearch.search(typed: "meridian", in: sources).items.first)
        // A better match turns up elsewhere, and goes first.
        try b.save([FileRecord(path: "/keep/two.txt", name: "two.txt", kind: "Document", size: 1, modified: 2_000,
                               added: 1_000, pages: 0, labels: "", tags: [], content: "meridian meridian meridian")])
        let after = try CrossSearch.search(typed: "meridian", in: sources)
        #expect(after.items.map(\.path) == ["/keep/two.txt", "/keep/one.txt"])
        #expect(after.items[1].id == before.id)
        #expect(after.items[0].id != before.id)
    }

    @Test func badSearchSyntaxIsStillReported() throws {
        let a = try index("a", [("/a.txt", "x")])
        #expect(throws: (any Error).self) {
            try CrossSearch.search(typed: "kafka OR -draft ", in: [.init(key: "A", name: "Alpha", db: a)])
        }
    }

    @Test func aClosedDatabaseIsSearchedReadOnly() throws {
        let library = DatabaseLibrary(folder: folder.appendingPathComponent("Databases", isDirectory: true))
        try FileManager.default.createDirectory(at: library.folder, withIntermediateDirectories: true)
        let made = try library.create(named: "Test")
        #expect(library.openForSearch(made) == nil)   // never opened: no index yet
        do {
            let db = try IndexDatabase(fileURL: made.indexURL)
            try db.save([FileRecord(path: "/t/notes.txt", name: "notes.txt", kind: "Document", size: 1, modified: 1,
                                    added: 1, pages: 0, labels: "", tags: [], content: "zyxwvu")])
            db.close()
        }
        let readOnly = try #require(library.openForSearch(made))
        defer { readOnly.close() }
        let result = try CrossSearch.search(typed: "zyxwvu", in: [.init(key: made.name, name: "Test", db: readOnly)])
        #expect(result.items.map(\.path) == ["/t/notes.txt"])
        #expect(throws: (any Error).self) { try readOnly.delete(paths: ["/t/notes.txt"]) }   // can't write
    }

    @Test func trouveSearchHitsMergeAndKeepTheirOwnRows() throws {
        let a = try index("a", [("/x.pdf", "nothing"), ("/shared.pdf", "meridian")])
        let b = try index("b", [("/shared.pdf", "meridian meridian"), ("/only-b.txt", "meridian")])
        let query = try #require(try QueryParser.query(from: "meridian"))
        let merged = try CrossSearch.hits(for: query, filters: .init(), inside: nil, limit: 10, in: [
            .init(key: "A", name: "Alpha", db: a), .init(key: "B", name: "Beta", db: b),
        ])
        #expect(merged.map(\.item.path).sorted() == ["/only-b.txt", "/shared.pdf"])
        let shared = try #require(merged.first { $0.item.path == "/shared.pdf" })
        #expect(shared.names == ["Alpha", "Beta"])
        // Its text is read from the database it matched best in, by that database's row id.
        let best = shared.origins[0]
        #expect(best.id == shared.item.id)
        #expect(try (best.key == "A" ? a : b).content(of: best.id).contains("meridian"))
    }

    @Test func oneDatabaseKeepsItsOwnOrder() throws {
        // Equal scores: the order must be the index's own, as before databases.
        let a = try index("a", (1...30).map { ("/f\($0).txt", "same words here") })
        let query = try #require(try QueryParser.query(from: "same"))
        let alone = try a.hits(for: query, filters: .init(), inside: nil, limit: 30).map(\.path)
        let merged = try CrossSearch.hits(for: query, filters: .init(), inside: nil, limit: 30,
                                          in: [.init(key: "", name: "", db: a)]).map(\.item.path)
        #expect(merged == alone)
    }

    @Test func findsDatabasesByTheNameYouSee() throws {
        let library = DatabaseLibrary(folder: folder.appendingPathComponent("Databases", isDirectory: true))
        try FileManager.default.createDirectory(at: library.folder, withIntermediateDirectories: true)
        let main = try library.create(named: "Default")
        try library.rename(main, to: "Research Notes")
        let test = try library.create(named: "Test")
        #expect(try library.find(named: "research notes") == main)
        #expect(try library.find(named: "Default") == main)   // its folder's name works too
        #expect(try library.find(named: " TEST ") == test)
        #expect(throws: DatabaseLibrary.Problem.unknown("Nope", available: ["Research Notes", "Test"])) {
            try library.find(named: "Nope")
        }
    }
}
