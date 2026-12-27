import Foundation
import PDFKit
import Testing
@testable import TrouveCore

/// New PDFs made of some of a PDF's pages, and outlines read, added and changed.
struct PDFExtractTests {
    let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("trouve-extract-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    // MARK: Test PDFs

    private func write(_ objects: [String], trailer: String = "", to name: String) throws -> URL {
        var out = "%PDF-1.4\n"
        var lines = "0000000000 65535 f \n"
        for (index, body) in objects.enumerated() {
            lines += String(format: "%010d 00000 n \n", out.utf8.count)
            out += "\(index + 1) 0 obj\n\(body)\nendobj\n"
        }
        let xref = out.utf8.count
        out += "xref\n0 \(objects.count + 1)\n\(lines)trailer\n<< /Size \(objects.count + 1) /Root 1 0 R \(trailer)>>\nstartxref\n\(xref)\n%%EOF\n"
        let url = folder.appendingPathComponent(name)
        try Data(out.utf8).write(to: url)
        return url
    }

    /// Four pages (objects 3 to 6) labelled i, ii, 99, 100. The box and the resources are on the
    /// page tree, and list both pictures for every page. Page 1 has links to pages 3 (by name)
    /// and 4 and to the web; page 3 a highlight with its pop-up.
    private func book(outline: Bool = true) throws -> URL {
        func content(_ text: String) -> String {
            "<< /Length \(text.utf8.count) >>\nstream\n\(text)\nendstream"
        }
        func picture(_ fill: String) -> String {
            "<< /Type /XObject /Subtype /Image /Width 100 /Height 50 /BitsPerComponent 8 /ColorSpace /DeviceGray /Length 5000 >>\nstream\n"
                + String(repeating: fill, count: 5000) + "\nendstream"
        }
        return try write([
            "<< /Type /Catalog /Pages 2 0 R /PageLabels << /Nums [0 << /S /r >> 2 << /S /D /St 99 >>] >> "
                + "/Names << /Dests << /Names [(three) [5 0 R /XYZ 0 700 0]] >> >> \(outline ? "/Outlines 20 0 R " : "")>>",
            "<< /Type /Pages /Kids [3 0 R 4 0 R 5 0 R 6 0 R] /Count 4 /MediaBox [0 0 600 800] "
                + "/Resources << /Font << /F1 11 0 R >> /XObject << /ImA 12 0 R /ImB 13 0 R >> >> >>",
            "<< /Type /Page /Parent 2 0 R /Contents 7 0 R /Annots [14 0 R 15 0 R 16 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /Contents 8 0 R >>",
            "<< /Type /Page /Parent 2 0 R /Contents 9 0 R /Annots [17 0 R 18 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /Contents 10 0 R >>",
            content("BT /F1 12 Tf 72 700 Td (Preface) Tj ET q 90 0 0 30 0 0 cm /ImA Do Q"),
            content("BT /F1 12 Tf 72 700 Td (More preface) Tj ET"),
            content("BT /F1 12 Tf 72 700 Td (Chapter one) Tj ET q 90 0 0 30 0 0 cm /ImB Do Q"),
            content("BT /F1 12 Tf 72 700 Td (The end of one, then two) Tj ET"),
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            picture("A"), picture("B"),
            "<< /Type /Annot /Subtype /Link /Rect [0 0 9 9] /Dest (three) >>",
            "<< /Type /Annot /Subtype /Link /Rect [0 0 9 9] /A << /S /GoTo /D [6 0 R /Fit] >> >>",
            "<< /Type /Annot /Subtype /Link /Rect [0 0 9 9] /A << /S /URI /URI (https://example.com/) >> >>",
            "<< /Type /Annot /Subtype /Highlight /Rect [72 700 99 712] /QuadPoints [72 712 99 712 72 700 99 700] /C [1 1 0] /Popup 18 0 R /P 5 0 R >>",
            "<< /Type /Annot /Subtype /Popup /Rect [0 0 9 9] /Parent 17 0 R >>",
            "null",
            "<< /Type /Outlines /First 21 0 R /Last 24 0 R /Count 3 >>",
            // "Emma’s “Preface”" with PDF's own curly quotes; then one with a section inside; then a web link.
            "<< /Title (Emma\\220s \\215Preface\\216) /Parent 20 0 R /Next 22 0 R /Dest [3 0 R /Fit] >>",
            "<< /Title (One) /Parent 20 0 R /Prev 21 0 R /Next 24 0 R /First 23 0 R /Last 23 0 R /Count -1 /Dest (three) /F 2 >>",
            "<< /Title (Two) /Parent 22 0 R /Dest [6 0 R /XYZ 0 300 0] >>",
            "<< /Title (Web) /Parent 20 0 R /Prev 22 0 R /A << /S /URI /URI (https://example.com/) >> >>",
        ], to: "book.pdf")
    }

    private func structure(_ url: URL) throws -> PDFStructure { try PDFStructure(bytes: [UInt8](Data(contentsOf: url))) }

    // MARK: New PDFs

    @Test func savesPagesWithoutMarks() throws {
        let url = try book()
        let original = try Data(contentsOf: url)
        let new = folder.appendingPathComponent("part.pdf")
        try PDFExtract.save([2, 3], of: url, to: new, withoutMarks: true)

        #expect(try Data(contentsOf: url) == original)
        let document = try #require(PDFDocument(url: new))
        #expect(document.pageCount == 2)
        #expect(document.page(at: 0)?.string?.contains("Chapter one") == true)
        #expect(document.page(at: 0)?.annotations.isEmpty == true)
        #expect((0..<2).map { document.page(at: $0)?.label } == ["99", "100"])
        #expect(document.page(at: 0)?.bounds(for: .mediaBox).size == CGSize(width: 600, height: 800))
        #expect(try structure(new).outline().map(\.title) == ["One", "Two"])
        #expect(try structure(new).outline().map(\.level) == [0, 1])
        #expect(try structure(new).outline().map(\.page) == [0, 1])
        // Only the picture that's used, though every page lists both.
        let text = String(decoding: try Data(contentsOf: new), as: UTF8.self)
        #expect(text.contains("BBBBB") && !text.contains("AAAAA"))
    }

    @Test func keepsMarksWhenAsked() throws {
        let new = folder.appendingPathComponent("marked.pdf")
        try PDFExtract.save([2], of: book(), to: new, withoutMarks: false)
        let page = try structure(new)
        let marks = try page.annotations(onPage: 0).map { try #require(try page.object($0.number, $0.generation).dictionary) }
        #expect(marks.compactMap { $0["Subtype"]?.name } == ["Highlight", "Popup"])
        // The two still belong together, and to the new page.
        #expect(marks[0]["Popup"] == .reference(try page.annotations(onPage: 0)[1].number, 0))
        #expect(marks[0]["P"] == .reference(page.pages[0].number, 0))
    }

    @Test func linksGoToThePagesThatCame() throws {
        let new = folder.appendingPathComponent("links.pdf")
        try PDFExtract.save([0, 2], of: book(), to: new, withoutMarks: true)
        let part = try structure(new)
        let links = try part.annotations(onPage: 0).map { try #require(try part.object($0.number, $0.generation).dictionary) }
        // To page 3, which came, and to the web; the one to page 4 is gone.
        #expect(links.count == 2)
        #expect(links[0]["Dest"]?.array?.first == .reference(part.pages[1].number, 0))
        #expect(links[1]["A"] != nil)
    }

    @Test func neverReplacesAFile() throws {
        let there = folder.appendingPathComponent("there.pdf")
        try Data("mine".utf8).write(to: there)
        #expect(throws: PDFUpdate.Problem.self) { try PDFExtract.save([0], of: book(), to: there, withoutMarks: true) }
        #expect(try Data(contentsOf: there) == Data("mine".utf8))
    }

    @Test func labelsFollowTheirPages() {
        let ranges = [PageLabelRange(start: 0, style: .romanLower), PageLabelRange(start: 10, prefix: "A-", firstNumber: 5)]
        let pages = [1, 2, 10, 11, 14]
        let all = PageLabelRange.labels(ranges, pageCount: 20)
        #expect(PageLabelRange.labels(PDFExtract.labels(ranges, for: pages), pageCount: 5) == pages.map { all[$0] })
        #expect(PDFExtract.labels([], for: pages) == [])
        let blank = [PageLabelRange(start: 0, style: .none, prefix: "Cover")]
        #expect(PDFExtract.labels(blank, for: [2, 3]) == blank)
    }

    @Test func findsTypedPages() {
        let labels = ["i", "ii", "1", "2", "3", "4"]
        #expect(PDFExtract.range(from: "II", to: "2", labels: labels) == 1...3)
        #expect(PDFExtract.range(from: "1", to: " 4 ", labels: labels) == 2...5)
        #expect(PDFExtract.range(from: "2", to: "6", labels: labels) == 3...5)   // no page is labelled 6: the sixth
        #expect(PDFExtract.range(from: "4", to: "1", labels: labels) == nil)
        #expect(PDFExtract.range(from: "", to: "1", labels: labels) == nil)
        #expect(PDFExtract.range(from: "7", to: "9", labels: labels) == nil)
    }

    @Test func namesThatAMacTakes() {
        #expect(PDFExtract.name("Walden", part: "Reading") == "Walden - Reading")
        #expect(PDFExtract.name("Walden", part: "Either/Or: a note") == "Walden - Either-Or- a note")
        #expect(PDFExtract.name("Walden", part: "  ") == "Walden")
    }

    // MARK: Outlines

    @Test func readsAnOutline() throws {
        let entries = try structure(book()).outline()
        #expect(entries == [
            OutlineEntry(title: "Emma’s “Preface”", page: 0), OutlineEntry(title: "One", page: 2),
            OutlineEntry(title: "Two", page: 3, level: 1), OutlineEntry(title: "Web", page: nil),
        ])
        #expect(try structure(book(outline: false)).outline() == [])
    }

    @Test func chaptersEndWhereTheNextStarts() throws {
        let url = try book()
        let chapters = try structure(url).chapters(in: try #require(PDFDocument(url: url)))
        #expect(chapters == [
            PDFChapter(title: "Emma’s “Preface”", level: 0, pages: 0..<2), PDFChapter(title: "One", level: 0, pages: 2..<4),
            PDFChapter(title: "Two", level: 1, pages: 3..<4),
        ])
        // The page is in both chapters when it's shared, but never past the last page.
        #expect(try structure(url).chapters { _, _ in true }.map(\.pages) == [0..<3, 2..<4, 3..<4])
    }

    private func isShared(_ title: String, _ rows: [(String, Double)], earlier: [String] = [], later: [String] = []) -> Bool {
        ChapterEnds.isShared(nextTitle: title, rows: rows.map { ChapterEnds.Row(text: $0.0, top: $0.1) }, earlier: earlier, later: later)
    }

    @Test func aPageWithTextAboveTheHeadingIsShared() {
        #expect(isShared("Chapter 2. Sounds", [("the end of the first.", 0.1), ("CHAPTER 2", 0.5), ("Sounds", 0.55), ("But while", 0.6)]))
        #expect(isShared("Sounds", [("40 WALDEN", 0.05), ("the end of the first.", 0.1), ("2. Sounds", 0.5)]))
        // A heading on two lines, and one line of text at the very top.
        #expect(isShared("Where I Lived, and What I Lived For", [("one last line.", 0.1), ("Where I Lived,", 0.3), ("and What I Lived For", 0.34)]))
        // The running head has the title too.
        #expect(isShared("Sounds", [("Sounds", 0.05), ("the end of the first.", 0.1), ("Sounds", 0.5), ("But while", 0.6)]))
        // Only the running head says the title.
        #expect(isShared("Sounds", [("10 Sounds", 0.09), ("the middle of it.", 0.12)], earlier: ["Sounds 9"]))
        // Not found: can't tell.
        #expect(isShared("Sounds", [("Something else", 0.3)]))
        #expect(isShared("Sounds", []))
    }

    @Test func aPageThatOpensWithTheHeadingIsNot() {
        #expect(!isShared("Sounds", [("Sounds", 0.2), ("But while", 0.3)]))
        #expect(!isShared("Chapter 2: Sounds", [("41", 0.04), ("Chapter 2", 0.2), ("SOUNDS", 0.25), ("But while", 0.3)]))
        #expect(!isShared("Sounds", [("WALDEN 41", 0.05), ("II", 0.2), ("Sounds", 0.25)]))
        #expect(!isShared("Sounds", [("Walden", 0.05), ("Sounds", 0.25)], earlier: ["Walden 39", "40 Walden"]))
        #expect(!isShared("Sounds", [("Sounds", 0.2), ("But while", 0.3), ("Sounds 41", 0.96)]))
    }

    /// A printed heading can say more than the outline's entry, over several lines.
    @Test func aHeadingThatSaysMoreThanItsEntry() {
        let title = "Notes on the Ponds in Winter"
        #expect(!isShared(title, [("Notes on the Ponds", 0.1), ("in Winter (1854)1", 0.14), ("But while", 0.3)]))
        #expect(isShared(title, [("the end of the first.", 0.1), ("Notes on the Ponds", 0.5), ("in Winter1", 0.54)]))
        #expect(!isShared("One Two Three Four Five", [("One", 0.2), ("Two", 0.24), ("Three", 0.28), ("Four", 0.32), ("Five", 0.36)]))
        // A numbered heading at the very top; the next page's running head says it too.
        #expect(!isShared("Sounds", [("2 Sounds", 0.09), ("But while", 0.2)], later: ["Sounds 41"]))
        // A footnote's number stuck to the heading.
        #expect(!isShared("2. Sounds", [("CHAPTER 2", 0.2), ("sounds1", 0.25), ("But while", 0.3)]))
        #expect(!isShared("Sounds", [("“Sounds”12", 0.2), ("But while", 0.3)]))
        // One line that only starts with the title may be a running head: can't tell.
        #expect(isShared(title, [("Notes on the Ponds in Winter 41", 0.1), ("the end of the first.", 0.15)]))
    }

    @Test func addsChangesAndRemovesAnOutline() throws {
        let url = try book(outline: false)
        let original = try Data(contentsOf: url)
        var entries = [OutlineEntry(title: "Préface – 序", page: 0), OutlineEntry(title: "Deeper", page: 1, level: 1), OutlineEntry(title: "One", page: 2)]
        try PDFUpdate.apply(.setOutline(entries), to: url)
        #expect(try Data(contentsOf: url).starts(with: original))
        #expect(try structure(url).outline() == entries)
        let document = try #require(PDFDocument(url: url)), root = try #require(document.outlineRoot)
        #expect(root.numberOfChildren == 2 && root.child(at: 0)?.numberOfChildren == 1)
        #expect(root.child(at: 0)?.label == "Préface – 序")
        #expect(root.child(at: 1)?.destination?.page.map(document.index(for:)) == 2)

        entries.remove(at: 1)
        entries[1].page = 3
        try PDFUpdate.apply(.setOutline(entries), to: url)
        #expect(try structure(url).outline() == entries)
        try PDFUpdate.apply(.setOutline([]), to: url)
        #expect(try structure(url).outline() == [])
        #expect(try Data(contentsOf: url).starts(with: original))
    }

    @Test func leavesOtherEntriesAsTheyWere() throws {
        let url = try book()
        var entries = try structure(url).outline()
        entries[0].title = "Preface"
        try PDFUpdate.apply(.setOutline(entries), to: url)
        let after = try structure(url).outline()
        #expect(after == entries)
        #expect(after[1].original?.dictionary["F"] == .int(2))                       // bold
        #expect(after[1].original?.dictionary["Dest"]?.text == "three")
        #expect(after[1].original?.dictionary["Count"] == .int(-1))                  // still closed
        #expect(after[3].original?.dictionary["A"] != nil)                           // the web link
    }

    @Test func refusesAnOutlineThatDoesntFit() throws {
        let url = try book()
        let original = try Data(contentsOf: url)
        for entries in [[OutlineEntry(title: "A", page: 9)], [OutlineEntry(title: "A", page: 0, level: 1)],
                        [OutlineEntry(title: "A", page: 0), OutlineEntry(title: "B", page: 0, level: 2)]] {
            #expect(throws: PDFUpdate.Problem.self) { try PDFUpdate.apply(.setOutline(entries), to: url) }
        }
        #expect(try Data(contentsOf: url) == original)
    }

    @Test func movesEntriesWithThoseUnderThem() {
        #expect(OutlineEntry.levels([0, 0, 1, 0], moving: 1, by: 1) == [0, 1, 2, 0])
        #expect(OutlineEntry.levels([0, 1, 2, 0], moving: 1, by: -1) == [0, 0, 1, 0])
        #expect(OutlineEntry.levels([0, 1], moving: 0, by: 1) == nil)
        #expect(OutlineEntry.levels([0, 1], moving: 1, by: 1) == nil)
        #expect(OutlineEntry.levels([0, 1], moving: 0, by: -1) == nil)
        #expect(OutlineEntry.levels([0, 1, 2, 0], removing: 0) == [0, 1, 0])
        #expect(OutlineEntry.levels([0], removing: 0) == [])
    }
}
