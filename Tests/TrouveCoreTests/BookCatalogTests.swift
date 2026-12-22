import Foundation
import Testing
@testable import TrouveCore

@Suite struct BookCatalogTests {
    @Test func savesAndLoadsEveryField() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("catalog-\(UUID().uuidString)/bookorbit-catalog.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var catalog = BookCatalog()
        catalog.server = "http://books.local:6060"
        catalog.fetched = Date(timeIntervalSince1970: 1_800_000_000)
        catalog.books = [CatalogBook(bookID: 7, fileID: 9, format: "EPUB", title: "Emma: A Novel",
                                     authors: ["Jane Austen"], hasCover: true, libraryID: 2,
                                     added: Date(timeIntervalSince1970: 1_700_000_000),
                                     modified: Date(timeIntervalSince1970: 1_700_000_500))]
        try catalog.save(to: url)
        #expect(BookCatalog.load(from: url) == catalog)
    }

    @Test func aMissingOrBrokenFileIsAnEmptyCatalog() throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("nope-\(UUID().uuidString).json")
        #expect(BookCatalog.load(from: missing).books.isEmpty)
        let broken = FileManager.default.temporaryDirectory.appendingPathComponent("broken-\(UUID().uuidString).json")
        try Data("not json".utf8).write(to: broken)
        defer { try? FileManager.default.removeItem(at: broken) }
        #expect(BookCatalog.load(from: broken).books.isEmpty)
    }

    // MARK: Shelved books brought up to date

    private func inLibrary(_ id: Int, file: Int?, title: String, authors: [String]) -> CatalogBook {
        CatalogBook(bookID: id, fileID: file, format: "PDF", title: title, authors: authors, hasCover: true,
                    libraryID: 1, added: .distantPast, modified: .distantPast)
    }

    private func shelf(title: String = "Emma", authors: [String] = ["Jane Austen"]) -> EbookShelfFile {
        var file = EbookShelfFile()
        file.books = [ShelvedBook(bookID: 7, fileID: 9, format: "EPUB", shelf: "pile", title: title, authors: authors, hasCover: false)]
        return file
    }

    @Test func aReplacedFileIsFollowed() {
        var file = shelf()
        let placed = file.books[0].placed
        let changed = file.refresh(from: [inLibrary(7, file: 12, title: "Emma", authors: ["Jane Austen"])])
        #expect(changed)
        #expect(file.books[0].fileID == 12)
        #expect(file.books[0].format == "PDF")
        #expect(file.books[0].shelf == "pile")
        #expect(file.books[0].placed == placed)
        let again = file.refresh(from: [inLibrary(7, file: 12, title: "Emma", authors: ["Jane Austen"])])
        #expect(!again)
    }

    @Test func aCorrectedTitleOrAuthorIsFollowed() {
        var file = shelf()
        _ = file.refresh(from: [inLibrary(7, file: 9, title: "Emma: A Novel", authors: ["Jane Austen"])])
        #expect(file.books[0].title == "Emma: A Novel")
        _ = file.refresh(from: [inLibrary(7, file: 9, title: "Emma: A Novel", authors: ["Austen, Jane"])])
        #expect(file.books[0].authors == ["Austen, Jane"])
    }

    @Test func anotherBookWithTheSameNumberChangesNothing() {
        var file = shelf()
        let other = file.refresh(from: [inLibrary(7, file: 12, title: "Dracula", authors: ["Bram Stoker"])])
        #expect(!other)
        let missing = file.refresh(from: [])
        #expect(!missing)
        #expect(file.books[0].fileID == 9)
        // No authors on either side isn't a match.
        file = shelf(authors: [])
        let nameless = file.refresh(from: [inLibrary(7, file: 12, title: "Dracula", authors: [])])
        #expect(!nameless)
    }
}
