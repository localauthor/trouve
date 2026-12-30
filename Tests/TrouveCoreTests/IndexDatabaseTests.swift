import Foundation
import Testing
@testable import TrouveCore

/// A fresh index in its own temporary folder, removed when the test is done.
final class TemporaryIndex {
    let folder: URL
    let fileURL: URL
    let db: IndexDatabase

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("TrouveCoreTests-\(UUID().uuidString)", isDirectory: true)
        fileURL = folder.appendingPathComponent("index.sqlite")
        db = try IndexDatabase(fileURL: fileURL)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }
}

private func record(_ path: String, content: String = "", tags: [String] = [], modified: Double = 1_000,
                    labels: String? = "", pages: Int = 0) -> FileRecord {
    FileRecord(path: path, name: (path as NSString).lastPathComponent, kind: "Document", size: 1,
               modified: modified, added: modified, pages: pages, labels: labels, tags: tags, content: content)
}

@Suite struct IndexDatabaseTests {
    private func paths(_ items: [FileItem]) -> [String] { items.map(\.path) }
    private func allPaths(_ db: IndexDatabase) throws -> Set<String> { Set(paths(try db.listFiles(inside: nil))) }

    // MARK: Saving

    @Test func saveAndList() throws {
        let index = try TemporaryIndex()
        try index.db.save([record("/docs/a.txt", content: "hello", tags: ["one", "two"])])
        let items = try index.db.listFiles(inside: nil)
        #expect(items.count == 1)
        #expect(items.first?.name == "a.txt")
        #expect(items.first?.tags == ["one", "two"])
        #expect(try index.db.stamp(for: "/docs/a.txt") == FileStamp(modified: 1_000, size: 1, tags: "one\ntwo"))
        #expect(try index.db.stamp(for: "/docs/missing.txt") == nil)
    }

    // MARK: Files that can't be read

    private func unread(_ path: String, _ reason: UnreadReason, modified: Double = 1_000, tags: [String] = []) -> FileRecord {
        var file = record(path, tags: tags, modified: modified)
        file.unread = reason
        return file
    }

    @Test func renamedFileKeepsItsEntry() throws {
        let index = try TemporaryIndex()
        try index.db.save([record("/c/draft.txt", content: "pond")])
        let before = try index.db.listFiles(inside: nil).map(\.id)
        try index.db.move(from: "/c/draft.txt", to: "/c/walden.txt")
        let after = try index.db.listFiles(inside: nil)
        #expect(after.map(\.id) == before)
        #expect(after.map(\.name) == ["walden.txt"])
        #expect(paths(try index.db.search(typed: "walden pond ", inside: nil)) == ["/c/walden.txt"])
        #expect(try index.db.search(typed: "draft ", inside: nil).isEmpty)
    }

    /// A file that's gone is reported with its accents as the program that renamed or deleted it
    /// wrote them, which can differ from the index (the walker gives the spelling on disk).
    @Test func deletedFileIsForgottenHoweverItsAccentsAreWritten() throws {
        let composed = "Si\u{E2}n", decomposed = "Sia\u{302}n"
        for (indexed, reported) in [
            ("/c/\(decomposed).pdf", "/c/\(composed).pdf"),
            ("/c/\(composed).pdf", "/c/\(decomposed).pdf"),
            ("/c/\(composed)/\(decomposed).pdf", "/c/\(composed)/\(composed).pdf"),   // written both ways in one path
        ] {
            #expect(!indexed.utf8.elementsEqual(reported.utf8))
            let index = try TemporaryIndex()
            try index.db.save([record(indexed, content: "pond"), record("/c/Sian.pdf", content: "pond")])
            try index.db.delete(paths: [reported])
            #expect(try allPaths(index.db) == ["/c/Sian.pdf"])
            #expect(paths(try index.db.search(typed: "pond ", inside: nil)) == ["/c/Sian.pdf"])
        }
    }

    @Test func deletedFolderIsForgottenHoweverItsAccentsAreWritten() throws {
        let index = try TemporaryIndex()
        try index.db.save([record("/c/Cafe\u{301}/a.pdf", content: "pond"), record("/c/Cafe\u{301}/deep/b.pdf"),
                           record("/c/Cafe\u{301} 2/c.pdf", content: "pond"), record("/c/Cafe/d.pdf")])
        try index.db.deleteFiles(inside: "/c/Caf\u{E9}")
        #expect(try allPaths(index.db) == ["/c/Cafe\u{301} 2/c.pdf", "/c/Cafe/d.pdf"])
        #expect(paths(try index.db.search(typed: "pond ", inside: nil)) == ["/c/Cafe\u{301} 2/c.pdf"])
    }

    @Test func unreadFileIsListedAndNeverLooksUpToDate() throws {
        let index = try TemporaryIndex()
        try index.db.save([unread("/c/walden.pdf", .onlineOnly, tags: ["pond"])])
        #expect(paths(try index.db.search(typed: "walden ", inside: nil)) == ["/c/walden.pdf"])
        #expect(try index.db.stamp(for: "/c/walden.pdf")?.modified != 1_000)
        #expect(try index.db.unreadPaths() == ["/c/walden.pdf"])
        #expect(try index.db.textState(ofPath: "/c/walden.pdf")?.unread == .onlineOnly)

        // Downloaded, and read.
        try index.db.save([record("/c/walden.pdf", content: "simplify", tags: ["pond"])])
        #expect(try index.db.unreadPaths().isEmpty)
        #expect(try index.db.stamp(for: "/c/walden.pdf")?.modified == 1_000)
        #expect(try index.db.textState(ofPath: "/c/walden.pdf") == TextState(unread: nil, hasText: true, mostlyMissing: true, modified: 1_000))
    }

    @Test func listedFirstThenFoundUnread() throws {
        // The indexer lists a new file with its date a millisecond off before trying to read it.
        let index = try TemporaryIndex()
        try index.db.save([record("/c/a.pdf", modified: 1_000 - 0.001)])
        try index.db.save([unread("/c/a.pdf", .failed)])
        #expect(try index.db.textState(ofPath: "/c/a.pdf")?.unread == .failed)
        #expect(try index.db.stamp(for: "/c/a.pdf")?.modified != 1_000)
    }

    @Test func unreadFileKeepsItsText() throws {
        let index = try TemporaryIndex()
        try index.db.save([record("/c/a.txt", content: "simplify", modified: 1_000)])

        // Only its tags changed: the text is still right.
        try index.db.save([unread("/c/a.txt", .onlineOnly, tags: ["pond"])])
        #expect(paths(try index.db.search(typed: "simplify ", inside: nil)) == ["/c/a.txt"])
        #expect(paths(try index.db.search(typed: "tag:pond ", inside: nil)) == ["/c/a.txt"])
        #expect(try index.db.stamp(for: "/c/a.txt") == FileStamp(modified: 1_000, size: 1, tags: "pond"))
        #expect(try index.db.unreadPaths().isEmpty)

        // Changed on another computer: the old text stays, until the new one can be read.
        try index.db.save([unread("/c/a.txt", .onlineOnly, modified: 2_000)])
        #expect(paths(try index.db.search(typed: "simplify ", inside: nil)) == ["/c/a.txt"])
        #expect(try index.db.unreadPaths() == ["/c/a.txt"])
        #expect(try index.db.stamp(for: "/c/a.txt")?.modified != 2_000)
    }

    @Test func scannedPDFHasNoText() throws {
        let index = try TemporaryIndex()
        try index.db.save([record("/c/scan.pdf", content: "\u{C}\n \u{C}"), record("/c/book.pdf", content: "\u{C}one\u{C}")])
        #expect(try index.db.textState(ofPath: "/c/scan.pdf")?.hasText == false)
        #expect(try index.db.textState(ofPath: "/c/book.pdf")?.hasText == true)
        #expect(try index.db.textState(ofPath: "/c/missing.pdf") == nil)
    }

    // MARK: PDFs without text (scans)

    private let page = String(repeating: "Whenever it is a damp, drizzly November in my soul. ", count: 10)
    private let notice = "This content downloaded from 128.97.27.21 on Mon, 14 Oct 2013\nAll use subject to JSTOR Terms and Conditions"

    @Test func tellsScansFromText() {
        func missing(_ pages: [String]) -> Bool { PageText.isMostlyMissing(in: pages.joined(separator: "\u{C}")) }
        #expect(missing([""]))
        #expect(missing(Array(repeating: "", count: 9)))
        #expect(missing([page] + Array(repeating: notice, count: 9)))       // a cover sheet, then a scan
        #expect(missing([page, page, page] + Array(repeating: "12", count: 7)))
        #expect(!missing([page, page, page, page] + Array(repeating: "12", count: 6)))
        #expect(!missing([page]))
        #expect(!missing(Array(repeating: page + notice, count: 9)))        // text, and a notice
        #expect(!missing(["", ""] + Array(repeating: page, count: 9)))
        #expect(!missing([String(repeating: "Ž", count: 60)]))
        #expect(missing([String(repeating: "Ž", count: 59)]))
    }

    private func textless(_ db: IndexDatabase) throws -> Set<String> {
        Set(paths(try db.listFiles(inside: nil, filter: IndexDatabase.textlessFilter)))
    }

    @Test func listsPDFsWithoutText() throws {
        let index = try TemporaryIndex()
        try index.db.save([record("/c/scan.PDF", content: "\u{C}\u{C}"), record("/c/jstor.pdf", content: page + "\u{C}\u{C}\u{C}"),
                           record("/c/book.pdf", content: page), record("/c/photo.jpg"), record("/c/new.pdf", labels: nil),
                           unread("/c/cloud.pdf", .onlineOnly)])
        #expect(try textless(index.db) == ["/c/scan.PDF", "/c/jstor.pdf"])
        #expect(try index.db.textState(ofPath: "/c/jstor.pdf") == TextState(unread: nil, hasText: true, mostlyMissing: true, modified: 1_000))

        // Text recognition adds the text: it leaves the list.
        try index.db.save([record("/c/scan.PDF", content: page, modified: 2_000)])
        #expect(try textless(index.db) == ["/c/jstor.pdf"])
    }

    @Test func findsScansInAnOlderIndex() throws {
        let index = try TemporaryIndex()
        try index.db.save([record("/c/scan.pdf", content: "\u{C}", pages: 2), record("/c/book.pdf", content: page, pages: 1),
                           record("/c/cut.pdf", content: page, pages: 2), record("/c/broken.pdf"), record("/c/a.txt")])
        index.db.close()
        let old = try SQLiteConnection(path: index.fileURL.path)
        try old.execute("ALTER TABLE files DROP COLUMN textless")
        old.close()

        let db = try IndexDatabase(fileURL: index.fileURL)
        #expect(try textless(db).isEmpty)
        #expect(try db.fillInTextless() == (done: 4, cutOff: 1))
        #expect(try textless(db) == ["/c/scan.pdf", "/c/broken.pdf"])
        #expect(try db.stamp(for: "/c/cut.pdf")?.modified != 1_000)   // read again by the next scan
        #expect(try db.stamp(for: "/c/book.pdf")?.modified == 1_000)
        #expect(try db.fillInTextless() == (done: 0, cutOff: 0))      // only once
    }

    /// Quitting partway must not lose track of the PDFs already marked.
    @Test func saysBeforeMarkingCutOffPDFs() throws {
        let index = try TemporaryIndex()
        try index.db.save((0..<150).map { record("/c/\($0).pdf", content: page, pages: $0 == 50 ? 2 : 1) })
        index.db.close()
        let old = try SQLiteConnection(path: index.fileURL.path)
        try old.execute("UPDATE files SET textless = NULL")
        old.close()

        let db = try IndexDatabase(fileURL: index.fileURL)
        var modifiedWhenTold: [Double?] = []
        var batches = 0
        let first = try db.fillInTextless(willMark: { modifiedWhenTold.append(try? db.stamp(for: "/c/50.pdf")?.modified) },
                                          shouldStop: { batches += 1; return batches > 1 })
        #expect(first == (done: 100, cutOff: 1))
        #expect(modifiedWhenTold == [1_000])   // once, and not marked yet
        #expect(try db.stamp(for: "/c/50.pdf")?.modified != 1_000)
        #expect(try db.fillInTextless() == (done: 50, cutOff: 0))
    }

    @Test func textAfterANullCharacterIsKept() throws {
        let index = try TemporaryIndex()
        try index.db.save([record("/c/jstor.pdf", content: "cover\0\u{C}walden\0pond", pages: 2)])
        #expect(paths(try index.db.search(typed: "walden pond ", inside: nil)) == ["/c/jstor.pdf"])
        #expect(try index.db.fillInTextless() == (done: 0, cutOff: 0))
    }

    @Test func fileThatCannotBeOpened() throws {
        let index = try TemporaryIndex()
        let file = index.folder.appendingPathComponent("empty.txt")
        #expect(FileContents.unreadReason(for: file) == .failed)   // it isn't there
        try Data().write(to: file)
        #expect(FileContents.unreadReason(for: file) == nil)       // empty, but it opens
        #expect(FileContents.unreadReason(for: index.folder) == nil)
    }

    @Test func finderCommentsAreSearchedAndKept() throws {
        let index = try TemporaryIndex()
        var withComment = record("/docs/a.txt", content: "body", tags: ["kept"])
        withComment.comment = "on Walden Pond"
        try index.db.save([withComment, record("/docs/b.txt", content: "other")])
        #expect(paths(try index.db.search(typed: "walden ", inside: nil)) == ["/docs/a.txt"])
        #expect(paths(try index.db.search(typed: "comment:walden ", inside: nil)) == ["/docs/a.txt"])
        #expect(try index.db.search(typed: "tag:walden ", inside: nil).isEmpty)   // tags only
        #expect(try index.db.stamp(for: "/docs/a.txt")?.comment == "on Walden Pond")

        // Changing the tags keeps the comment, and the other way round.
        try index.db.updateTags(path: "/docs/a.txt", tags: ["new"])
        #expect(paths(try index.db.search(typed: "walden ", inside: nil)) == ["/docs/a.txt"])
        try index.db.updateComments([(path: "/docs/b.txt", comment: "Middlemarch")])
        #expect(paths(try index.db.search(typed: "middlemarch ", inside: nil)) == ["/docs/b.txt"])
        try index.db.updateComments([(path: "/docs/a.txt", comment: "")])
        #expect(try index.db.search(typed: "walden ", inside: nil).isEmpty)
        #expect(paths(try index.db.search(typed: "tag:new ", inside: nil)) == ["/docs/a.txt"])
    }

    @Test func olderIndexGetsItsCommentColumn() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("TrouveCoreTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fileURL = folder.appendingPathComponent("index.sqlite")
        // An index as made before comments: its text table has four columns.
        do {
            let old = try SQLiteConnection(path: fileURL.path)
            try old.execute("""
                CREATE TABLE files (id INTEGER PRIMARY KEY, path TEXT NOT NULL UNIQUE, name TEXT NOT NULL,
                    kind TEXT NOT NULL, size INTEGER NOT NULL, modified REAL NOT NULL, tags TEXT NOT NULL DEFAULT '')
                """)
            try old.execute("CREATE VIRTUAL TABLE fts USING fts5(name, path, tags, content, tokenize = 'unicode61 remove_diacritics 2')")
            try old.execute("INSERT INTO files (id, path, name, kind, size, modified, tags) VALUES (1, '/docs/a.txt', 'a.txt', 'Text', 1, 1000, 'kept')")
            try old.execute("INSERT INTO fts (rowid, name, path, tags, content) VALUES (1, 'a.txt', '/docs/a.txt', 'kept', 'old words')")
            try old.execute("PRAGMA user_version = 1")
            old.close()
        }
        let db = try IndexDatabase(fileURL: fileURL)
        defer { db.close() }
        // Before the column is added: searching, saving and comments all still work.
        #expect(paths(try db.search(typed: "old ", inside: nil)) == ["/docs/a.txt"])
        try db.save([record("/docs/b.txt", content: "new words")])
        try db.updateComments([(path: "/docs/a.txt", comment: "on Walden")])
        #expect(paths(try db.search(typed: "words ", inside: nil)).sorted() == ["/docs/a.txt", "/docs/b.txt"])

        #expect(try db.addCommentColumn())
        #expect(!(try db.addCommentColumn()))   // only once
        #expect(paths(try db.search(typed: "comment:walden ", inside: nil)) == ["/docs/a.txt"])
        #expect(paths(try db.search(typed: "tag:kept old ", inside: nil)) == ["/docs/a.txt"])
        #expect(paths(try db.search(typed: "new ", inside: nil)) == ["/docs/b.txt"])
    }

    @Test func contentByPath() throws {
        let index = try TemporaryIndex()
        try index.db.save([record("/docs/a.txt", content: "first text"), record("/docs/b.txt", content: "second text")])
        try index.db.save([record("/docs/a.txt", content: "changed text", modified: 2_000)])
        #expect(try index.db.content(ofPath: "/docs/a.txt") == "changed text")
        #expect(try index.db.content(ofPath: "/docs/b.txt") == "second text")
        #expect(try index.db.content(ofPath: "/docs/missing.txt") == "")
    }

    @Test func savingAgainReplacesTheFile() throws {
        let index = try TemporaryIndex()
        try index.db.save([record("/docs/a.txt", content: "old words")])
        try index.db.save([record("/docs/a.txt", content: "new words", modified: 2_000)])
        #expect(try index.db.listFiles(inside: nil).count == 1)
        #expect(try index.db.search(typed: "old ", inside: nil).isEmpty)
        #expect(paths(try index.db.search(typed: "new ", inside: nil)) == ["/docs/a.txt"])
        #expect(try index.db.content(of: try #require(index.db.listFiles(inside: nil).first).id) == "new words")
    }

    @Test func reopeningKeepsTheIndex() throws {
        let index = try TemporaryIndex()
        try index.db.save([record("/docs/a.txt", content: "kept")])
        let again = try IndexDatabase(fileURL: index.fileURL)
        #expect(paths(try again.search(typed: "kept ", inside: nil)) == ["/docs/a.txt"])
    }

    // MARK: Searching

    @Test func aMatchInTheNameRanksAboveOneInTheText() throws {
        let index = try TemporaryIndex()
        try index.db.save([
            record("/docs/notes.txt", content: "kafka kafka kafka wrote about kafka"),
            record("/docs/kafka.txt", content: "a letter"),
            record("/docs/other.txt", content: "nothing here"),
        ])
        #expect(paths(try index.db.search(typed: "kafka ", inside: nil)) == ["/docs/kafka.txt", "/docs/notes.txt"])
    }

    @Test func aMatchInTheTagsRanksAboveOneInTheText() throws {
        let index = try TemporaryIndex()
        try index.db.save([
            record("/docs/one.txt", content: "kafka kafka"),
            record("/docs/two.txt", content: "a letter", tags: ["kafka"]),
        ])
        #expect(paths(try index.db.search(typed: "kafka ", inside: nil)) == ["/docs/two.txt", "/docs/one.txt"])
    }

    @Test func accentsAndCaseDontMatter() throws {
        let index = try TemporaryIndex()
        try index.db.save([record("/docs/trip.txt", content: "A week in Košice")])
        #expect(paths(try index.db.search(typed: "kosice ", inside: nil)) == ["/docs/trip.txt"])
        #expect(paths(try index.db.search(typed: "KOŠICE ", inside: nil)) == ["/docs/trip.txt"])
        // A decomposed name (as macOS may store it) is found by a precomposed search.
        try index.db.save([record("/docs/Kos\u{030C}ice.txt")])
        #expect(paths(try index.db.search(typed: "name:Košice ", inside: nil)) == ["/docs/Kos\u{030C}ice.txt"])
    }

    @Test func phrasesNegationOrAndPrefixes() throws {
        let index = try TemporaryIndex()
        try index.db.save([
            record("/docs/a.txt", content: "a short story about translation", modified: 3),
            record("/docs/b.txt", content: "a story that is short, a translator's draft", modified: 2),
            record("/docs/c.txt", content: "nothing to see", modified: 1),
        ])
        #expect(paths(try index.db.search(typed: #""short story""#, inside: nil)) == ["/docs/a.txt"])
        #expect(Set(paths(try index.db.search(typed: "story -draft ", inside: nil))) == ["/docs/a.txt"])
        #expect(Set(paths(try index.db.search(typed: "translation OR translator ", inside: nil))) == ["/docs/a.txt", "/docs/b.txt"])
        #expect(Set(paths(try index.db.search(typed: "transl", inside: nil))) == ["/docs/a.txt", "/docs/b.txt"])
        #expect(try index.db.search(typed: "transl ", inside: nil).isEmpty)   // whole word only
        #expect(paths(try index.db.search(typed: "short NEAR/1 story ", inside: nil)) == ["/docs/a.txt"])
    }

    @Test func exclusionAloneListsTheOtherFilesNewestFirst() throws {
        let index = try TemporaryIndex()
        try index.db.save([
            record("/docs/old.txt", content: "keep", modified: 1),
            record("/docs/new.txt", content: "keep", modified: 3),
            record("/docs/draft.txt", content: "draft", modified: 2),
        ])
        #expect(paths(try index.db.search(typed: "-draft ", inside: nil)) == ["/docs/new.txt", "/docs/old.txt"])
    }

    @Test func filtersAloneListEveryMatchingFileNewestFirst() throws {
        let index = try TemporaryIndex()
        try index.db.save([
            record("/docs/a.pdf", modified: 1),
            record("/docs/b.PDF", modified: 3),
            record("/docs/c.epub", modified: 2),
        ])
        #expect(paths(try index.db.search(typed: "type:pdf", inside: nil, limit: 1)) == ["/docs/b.PDF", "/docs/a.pdf"])
        #expect(paths(try index.db.search(typed: "-type:pdf", inside: nil)) == ["/docs/c.epub"])
        #expect(paths(try index.db.search(typed: "after:1970-01-01 type:pdf,epub", inside: nil))
                == ["/docs/b.PDF", "/docs/c.epub", "/docs/a.pdf"])
        #expect(try index.db.search(typed: "", inside: nil).isEmpty)
    }

    @Test func cuttingToTheListLimitSaysSo() throws {
        let index = try TemporaryIndex()
        try index.db.save((1...3).map { record("/docs/\($0).pdf", content: "same") })
        func cut(_ typed: String, limit: Int) throws -> (count: Int, more: Bool) {
            var items = try index.db.search(typed: typed, inside: nil, limit: limit + 1)
            let more = IndexDatabase.cutToListLimit(&items, typed: typed, limit: limit)
            return (items.count, more)
        }
        #expect(try cut("same ", limit: 2) == (2, true))
        #expect(try cut("same ", limit: 3) == (3, false))
        #expect(try cut("type:pdf same ", limit: 2) == (2, true))
        #expect(try cut("type:pdf", limit: 2) == (3, false))   // no limit without words
    }

    @Test func limit() throws {
        let index = try TemporaryIndex()
        try index.db.save((1...5).map { record("/docs/\($0).txt", content: "same") })
        #expect(try index.db.search(typed: "same ", inside: nil, limit: 2).count == 2)
    }

    @Test func aBrokenSearchThrowsItsProblem() throws {
        let index = try TemporaryIndex()
        #expect(throws: QueryParser.Problem.self) { try index.db.search(typed: "kafka OR -draft ", inside: nil) }
    }

    // MARK: Tags

    @Test func tagSearchesAndFilters() throws {
        let index = try TemporaryIndex()
        try index.db.save([
            record("/docs/a.txt", content: "urgent mention", tags: ["work"]),
            record("/docs/b.txt", tags: ["urgent", "travel writing"]),
            record("/docs/c.txt", tags: ["travel"]),
        ])
        #expect(paths(try index.db.search(typed: "tag:urgent ", inside: nil)) == ["/docs/b.txt"])
        #expect(paths(try index.db.search(typed: #"tag:"travel writing" "#, inside: nil)) == ["/docs/b.txt"])
        #expect(Set(paths(try index.db.search(typed: "urgent -tag:urgent ", inside: nil))) == ["/docs/a.txt"])
        // The smart-folder rule "Tags include travel" matches whole tags only.
        let travel = SQLFilter(condition: "(char(10) || f.tags || char(10)) LIKE ('%' || char(10) || ? || char(10) || '%')",
                               values: ["travel"])
        #expect(paths(try index.db.listFiles(inside: nil, filter: travel)) == ["/docs/c.txt"])
        #expect(try index.db.count(filter: travel) == 1)
        #expect(try index.db.allTags() == ["travel", "travel writing", "urgent", "work"])
    }

    @Test func updateTags() throws {
        let index = try TemporaryIndex()
        try index.db.save([record("/docs/a.txt", tags: ["old"])])
        try index.db.updateTags(path: "/docs/a.txt", tags: ["new", "second"])
        try index.db.updateTags(path: "/docs/missing.txt", tags: ["ignored"])   // not indexed: nothing happens
        #expect(try index.db.search(typed: "tag:old ", inside: nil).isEmpty)
        #expect(paths(try index.db.search(typed: "tag:second ", inside: nil)) == ["/docs/a.txt"])
        #expect(try index.db.stamp(for: "/docs/a.txt")?.tags == "new\nsecond")
    }

    // MARK: Folders

    private func folderFixture() throws -> TemporaryIndex {
        let index = try TemporaryIndex()
        try index.db.save([
            "/a/b/x.txt", "/a/b/c/y.txt", "/a/bc/z.txt", "/a/b.txt", "/a/b-c/w.txt", "/a/b", "/a/B/v.txt",
        ].map { record($0, content: "word") })
        return index
    }

    @Test func deleteFilesInsideAFolderLeavesLookalikes() throws {
        let index = try folderFixture()
        try index.db.deleteFiles(inside: "/a/b")
        #expect(try allPaths(index.db) == ["/a/bc/z.txt", "/a/b.txt", "/a/b-c/w.txt", "/a/b", "/a/B/v.txt"])
        #expect(try index.db.search(typed: "word ", inside: nil).count == 5)   // gone from the text index too
    }

    @Test func deleteFilesInsideAFolderWithATrailingSlash() throws {
        let index = try folderFixture()
        try index.db.deleteFiles(inside: "/a/b/")
        #expect(try allPaths(index.db) == ["/a/bc/z.txt", "/a/b.txt", "/a/b-c/w.txt", "/a/b", "/a/B/v.txt"])
    }

    @Test func searchAndListInsideFolders() throws {
        let index = try folderFixture()
        #expect(Set(paths(try index.db.search(typed: "word ", inside: ["/a/b"]))) == ["/a/b/x.txt", "/a/b/c/y.txt"])
        #expect(Set(paths(try index.db.listFiles(inside: ["/a/b/c", "/a/bc"]))) == ["/a/b/c/y.txt", "/a/bc/z.txt"])
        // A folder inside another one: each file once.
        #expect(try index.db.listFiles(inside: ["/a/b", "/a/b/c"]).count == 2)
        #expect(Set(try index.db.stamps(inside: "/a/b").keys) == ["/a/b/x.txt", "/a/b/c/y.txt"])
        #expect(try index.db.stamps(inside: nil).count == 7)
    }

    @Test func deleteExactPaths() throws {
        let index = try folderFixture()
        try index.db.delete(paths: ["/a/b", "/a/b.txt", "/not/indexed"])
        #expect(try index.db.listFiles(inside: nil).count == 5)
        #expect(try index.db.stamp(for: "/a/b/x.txt") != nil)
    }

    @Test func deleteByExtensionAndDeleteAll() throws {
        let index = try TemporaryIndex()
        try index.db.save([record("/d/a.EPUB", content: "w"), record("/d/b.epub", content: "w"), record("/d/c.pdf", content: "w")])
        try index.db.deleteFiles(withExtension: "epub")
        #expect(try allPaths(index.db) == ["/d/c.pdf"])
        try index.db.deleteAll()
        #expect(try index.db.listFiles(inside: nil).isEmpty)
        #expect(try index.db.search(typed: "w ", inside: nil).isEmpty)
        // The tables are made again: the index still works afterwards.
        try index.db.save([record("/d/new.txt", content: "w")])
        #expect(try allPaths(index.db) == ["/d/new.txt"])
        #expect(try index.db.search(typed: "w ", inside: nil).count == 1)
    }

    @Test func markChangedShiftsTheStamp() throws {
        let index = try TemporaryIndex()
        try index.db.save([record("/d/a.pdf"), record("/d/b.txt")])
        try index.db.markChanged(withExtension: "pdf")
        #expect(try index.db.stamp(for: "/d/a.pdf")?.modified != 1_000)
        #expect(try index.db.stamp(for: "/d/b.txt")?.modified == 1_000)
    }

    // MARK: trouve-search

    @Test func readOnlyHits() throws {
        let index = try TemporaryIndex()
        try index.db.save([
            record("/d/book.pdf", content: "kafka", labels: "i\nii\n1"),
            record("/d/kafka.txt", labels: nil),
        ])
        let readOnly = try IndexDatabase(readOnlyAt: index.fileURL)
        let query = try QueryParser.query(from: "kafka ")
        let hits = try readOnly.hits(for: query, filters: QueryParser.Filters(), inside: nil, limit: 10)
        #expect(hits.map(\.path) == ["/d/kafka.txt", "/d/book.pdf"])
        #expect(hits.map(\.labels) == [nil, "i\nii\n1"])
        // The read-only index can't be changed.
        #expect(throws: (any Error).self) { try readOnly.save([record("/d/new.txt")]) }
        // Same files, same order as the app's search.
        #expect(hits.map(\.path) == paths(try index.db.search(typed: "kafka ", inside: nil)))
    }

    @Test func readOnlyHitsWithOnlyFilters() throws {
        let index = try TemporaryIndex()
        try index.db.save([record("/d/a.pdf", modified: 1), record("/d/b.pdf", modified: 2), record("/d/c.txt")])
        let readOnly = try IndexDatabase(readOnlyAt: index.fileURL)
        let (filters, _) = try QueryParser.filters(from: "type:pdf")
        #expect(try readOnly.hits(for: nil, filters: filters, inside: nil, limit: 1).map(\.path) == ["/d/b.pdf"])
    }

    @Test func readOnlyNeedsAnExistingIndex() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("no-such-\(UUID().uuidString).sqlite")
        #expect(throws: (any Error).self) { try IndexDatabase(readOnlyAt: missing) }
        #expect(!FileManager.default.fileExists(atPath: missing.path))
    }

    @Test func excerpts() throws {
        let index = try TemporaryIndex()
        let long = String(repeating: "filler ", count: 40) + "the Kafka letters " + String(repeating: "more ", count: 80)
        try index.db.save([record("/d/a.txt", content: "Kafka at the start"), record("/d/b.txt", content: long)])
        let items = try index.db.listFiles(inside: nil)
        let ids = Dictionary(uniqueKeysWithValues: items.map { ($0.path, $0.id) })
        let found = index.db.excerpts(for: Array(ids.values), terms: ["kafka"])
        let start = try #require(found[ids["/d/a.txt"]!])
        #expect(start.text == "Kafka at the start")
        #expect(!start.cutAtStart)
        let middle = try #require(found[ids["/d/b.txt"]!])
        #expect(middle.cutAtStart)
        #expect(middle.text.contains("Kafka letters"))
        #expect(middle.text.utf16.count <= 300)
        #expect(index.db.excerpts(for: Array(ids.values), terms: []).isEmpty)
    }

    // MARK: Compacting

    @Test func compactGivesEmptySpaceBack() throws {
        let index = try TemporaryIndex()
        let text = String(repeating: "lorem ipsum dolor sit amet ", count: 2_000)
        try index.db.save((0..<200).map { record("/docs/\($0).txt", content: text + "\($0)") })
        try index.db.deleteFiles(inside: "/docs")
        try index.db.save([record("/kept/a.txt", content: "still searchable")])
        let (before, after) = try index.db.compact()
        #expect(before.freeShare > 0.5)
        #expect(after.freeBytes == 0)
        #expect(after.fileBytes < before.fileBytes / 2)
        #expect(try index.db.spaceUsage() == after)
        #expect(try paths(index.db.search(typed: "searchable", inside: nil)) == ["/kept/a.txt"])
        // Writing still works afterwards.
        try index.db.save([record("/kept/b.txt", content: "more")])
        #expect(try allPaths(index.db) == ["/kept/a.txt", "/kept/b.txt"])
    }

    @Test func compactMergesTheTextIndex() throws {
        let index = try TemporaryIndex()
        // Each save is its own transaction, so FTS5 writes a new piece of its index for each.
        for n in 0..<20 {
            try index.db.save([record("/docs/\(n).txt", content: "word\(n) shared")])
        }
        let segments = { try index.db.ftsSegmentCount() }
        #expect(try segments() > 1)
        try index.db.compact()
        #expect(try segments() == 1)
        #expect(try paths(index.db.search(typed: "word7", inside: nil)) == ["/docs/7.txt"])
        #expect(try index.db.search(typed: "shared", inside: nil).count == 20)
    }

    // MARK: Hit counts

    @Test func countsHits() throws {
        let index = try TemporaryIndex()
        try index.db.save([record("/d/one.txt", content: "the white whale, the White Whale and a whaler"),
                           record("/d/two.txt", content: "a whale that is not white"),
                           record("/d/whale.txt", content: "nothing here")])
        let ids = Dictionary(uniqueKeysWithValues: try index.db.listFiles(inside: nil).map { ($0.name, $0.id) })
        let one = try #require(ids["one.txt"]), two = try #require(ids["two.txt"])
        let all = Set(ids.values)
        #expect(index.db.hitCounts(for: all, typed: "whale ") == [one: 2, two: 1])
        #expect(index.db.hitCounts(for: all, typed: "whal") == [one: 3, two: 1])   // still being typed
        #expect(index.db.hitCounts(for: all, typed: "\"white whale\"") == [one: 2])
        #expect(index.db.hitCounts(for: [two], typed: "whale ") == [two: 1])
        #expect(try IndexDatabase(readOnlyAt: index.fileURL).hitCounts(for: all, typed: "whale ") == [one: 2, two: 1])
        #expect(index.db.hitCounts(for: all, typed: "whale ", shouldStop: { true }).isEmpty)
        // New files count too, and a closed index has no counts.
        try index.db.save([record("/d/three.txt", content: "whale")])
        #expect(index.db.hitCounts(for: Set(try index.db.listFiles(inside: nil).map(\.id)), typed: "whale ").count == 3)
        index.db.close()
        #expect(index.db.hitCounts(for: all, typed: "whale ").isEmpty)
    }

    @Test func searchingDoesNotWaitForCounting() throws {
        let index = try TemporaryIndex()
        let db = index.db
        try db.save([record("/d/one.txt", content: "whale")])
        let ids = Set(try db.listFiles(inside: nil).map(\.id))
        let counting = DispatchSemaphore(value: 0), goOn = DispatchSemaphore(value: 0), searched = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            _ = db.hitCounts(for: ids, typed: "whale ", shouldStop: { counting.signal(); goOn.wait(); return true })
        }
        counting.wait()   // in the middle of a count
        DispatchQueue.global().async {
            if (try? db.search(typed: "whale ", inside: nil))?.count == 1 { searched.signal() }
        }
        #expect(searched.wait(timeout: .now() + 5) == .success)
        goOn.signal()
    }
}
