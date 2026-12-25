import AppKit
import Foundation
import PDFKit
import Testing
@testable import TrouveCore

/// Highlights and notes appended to PDFs (incremental updates), and the files refused.
struct PDFUpdateTests {
    let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("trouve-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    // MARK: Test PDFs

    /// Two pages with text, written by Core Graphics (a classic xref table).
    private func classicPDF() throws -> URL {
        let url = folder.appendingPathComponent("classic.pdf")
        var box = CGRect(x: 0, y: 0, width: 400, height: 500)
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        for text in ["Call me Ishmael. Some years ago, never mind how long precisely.", "It is a way I have of driving off the spleen."] {
            context.beginPDFPage(nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 12)]))
            context.textPosition = CGPoint(x: 20, y: 450)
            CTLineDraw(line, context)
            context.endPDFPage()
        }
        context.closePDF()
        return url
    }

    /// One page, with the catalog, page tree and page in a compressed object stream, and a
    /// compressed xref stream with a PNG predictor, as Acrobat and Word write them.
    private func streamPDF() throws -> URL {
        var out = Array("%PDF-1.5\n%\u{e2}\u{e3}\u{cf}\u{d3}\n".utf8)
        var offsets: [Int: Int] = [:]
        func object(_ number: Int, _ body: [UInt8]) {
            offsets[number] = out.count
            out += Array("\(number) 0 obj\n".utf8) + body + Array("\nendobj\n".utf8)
        }
        func stream(_ dictionary: String, _ data: [UInt8]) -> [UInt8] {
            Array("<< \(dictionary) /Length \(data.count) >>\nstream\n".utf8) + data + Array("\nendstream".utf8)
        }
        let content = Array("BT /F1 12 Tf 20 450 Td (Call me Ishmael. Some years ago.) Tj ET".utf8)
        object(4, stream("", content))
        object(5, Array("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>".utf8))
        let inStream = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 500] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
        ]
        var header = "", body = ""
        for (index, text) in inStream.enumerated() {
            header += "\(index + 1) \(body.utf8.count) "
            body += text + "\n"
        }
        let objstm = Array((header + "\n").utf8) + Array(body.utf8)
        object(6, stream("/Type /ObjStm /N 3 /First \(header.utf8.count + 1) /Filter /FlateDecode", try deflate(objstm)))
        // The xref stream: rows of type (1), offset (4), generation/index (2), each with a PNG "Up" filter.
        let xrefOffset = out.count
        var rows: [[UInt8]] = [[0, 0, 0, 0, 0, 0xFF, 0xFF]]
        for number in 1...3 { rows.append([2, 0, 0, 0, 6, 0, UInt8(number - 1)]) }
        for number in 4...6 { rows.append([1] + be(offsets[number]!, 4) + [0, 0]) }
        rows.append([1] + be(xrefOffset, 4) + [0, 0])
        var filtered: [UInt8] = []
        var previous = [UInt8](repeating: 0, count: 7)
        for row in rows {
            filtered.append(2)
            filtered += zip(row, previous).map { $0 &- $1 }
            previous = row
        }
        object(7, stream("/Type /XRef /Size 8 /W [1 4 2] /Root 1 0 R /Filter /FlateDecode /DecodeParms << /Columns 7 /Predictor 12 >>",
                         try deflate(filtered)))
        out += Array("startxref\n\(xrefOffset)\n%%EOF\n".utf8)
        let url = folder.appendingPathComponent("streams.pdf")
        try Data(out).write(to: url)
        return url
    }

    private func be(_ value: Int, _ width: Int) -> [UInt8] { (0..<width).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }

    private func deflate(_ bytes: [UInt8]) throws -> [UInt8] {
        let raw = [UInt8](try (Data(bytes) as NSData).compressed(using: .zlib) as Data)
        var a: UInt32 = 1, b: UInt32 = 0
        for byte in bytes { a = (a + UInt32(byte)) % 65521; b = (b + a) % 65521 }
        return [0x78, 0x9C] + raw + be(Int(b << 16 | a), 4)
    }

    private func lines(_ document: PDFDocument, _ text: String, page: Int = 0) throws -> [CGRect] {
        let selection = try #require(document.findString(text, withOptions: []).first)
        let page = try #require(document.page(at: page))
        return selection.selectionsByLine().map { $0.bounds(for: page) }
    }

    private func marks(_ url: URL, page: Int = 0) throws -> [PDFAnnotation] {
        try #require(PDFDocument(url: url)?.page(at: page)).annotations
    }

    // MARK: Tests

    @Test func readsBothKindsOfXref() throws {
        let classic = try PDFStructure(bytes: [UInt8](Data(contentsOf: try classicPDF())))
        #expect(!classic.newestIsStream && classic.pages.count == 2)
        let streams = try PDFStructure(bytes: [UInt8](Data(contentsOf: try streamPDF())))
        #expect(streams.newestIsStream && streams.pages.count == 1)
        #expect(try streams.page(0)["MediaBox"] == .array([.int(0), .int(0), .int(400), .int(500)]))
    }

    @Test(arguments: [false, true]) func addsEditsAndRemovesMarks(streams: Bool) throws {
        let url = streams ? try streamPDF() : try classicPDF()
        let original = try Data(contentsOf: url)
        try (url as NSURL).setResourceValue(["Reading Now"], forKey: .tagNamesKey)
        let created = Date(timeIntervalSince1970: 1_500_000_000)
        try (url as NSURL).setResourceValue(created, forKey: .creationDateKey)
        let backups = PDFBackups(folder: folder.appendingPathComponent("Backups"))

        let text = try lines(try #require(PDFDocument(url: url)), "Ishmael")
        try PDFUpdate.apply(.addHighlight(page: 0, lines: text, color: [1, 0.86, 0.2], author: "Grant", name: UUID().uuidString), to: url, backups: backups)
        let afterOne = try Data(contentsOf: url)
        #expect(afterOne.starts(with: original))                           // nothing rewritten
        #expect(afterOne.count - original.count < 2_000)                   // a few hundred bytes added
        var highlight = try #require(try marks(url).first { $0.type == "Highlight" })
        #expect(highlight.quadrilateralPoints?.count == 4)
        let id = PDFMarkID(subtype: "Highlight", rect: highlight.bounds,
                           uniqueName: highlight.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/NM")) as? String)
        #expect(id.uniqueName != nil)

        try PDFUpdate.apply(.setText(page: 0, mark: id, text: "Ishmael — Genesis 16 ✓"), to: url, backups: backups)
        highlight = try #require(try marks(url).first { $0.type == "Highlight" })
        #expect(highlight.contents == "Ishmael — Genesis 16 ✓")

        try PDFUpdate.apply(.addNote(page: 0, point: CGPoint(x: 300, y: 480), text: "Compare Bartleby", author: "Grant", name: UUID().uuidString), to: url, backups: backups)
        #expect(try marks(url).contains { $0.type == "Text" && $0.contents == "Compare Bartleby" })

        try PDFUpdate.apply(.remove(page: 0, mark: id), to: url, backups: backups)
        #expect(try !marks(url).contains { $0.type == "Highlight" })
        #expect(try marks(url).count == 1)                                 // the note stays

        #expect(try Data(contentsOf: url).starts(with: original))
        #expect(try PDFStructure(bytes: [UInt8](Data(contentsOf: url))).newestIsStream == streams)   // same kind of xref
        #expect(try url.resourceValues(forKeys: [.tagNamesKey]).tagNames == ["Reading Now"])
        #expect(try url.resourceValues(forKeys: [.creationDateKey]).creationDate == created)
        // One backup, of the file as it was before the first change.
        let copies = try FileManager.default.contentsOfDirectory(atPath: backups.folder.path).filter { $0.hasSuffix(".pdf") }
        #expect(copies.count == 1)
        #expect(try Data(contentsOf: backups.folder.appendingPathComponent(copies[0])) == original)
    }

    /// The preview keeps one URL for the file; its fingerprint after a save must be the new
    /// file's, or Trouvé takes its own save for another app's and opens the PDF again.
    @Test(arguments: [false, true]) func setsAndRemovesPageLabels(streams: Bool) throws {
        let url = try streams ? streamPDF() : classicPDF()
        let count = try #require(PDFDocument(url: url)).pageCount
        var ranges = [PageLabelRange(start: 0, style: .romanLower)]
        if count > 1 { ranges.append(PageLabelRange(start: 1, prefix: "A-", firstNumber: 5)) }
        let original = try Data(contentsOf: url)

        try PDFUpdate.apply(.setPageLabels(ranges), to: url)

        #expect(try Data(contentsOf: url).starts(with: original))
        #expect(try PDFStructure(bytes: [UInt8](Data(contentsOf: url))).pageLabelRanges() == ranges)
        let labelled = try #require(PDFDocument(url: url))
        #expect((0..<count).map { labelled.page(at: $0)?.label } == PageLabelRange.labels(ranges, pageCount: count).map { Optional($0) })

        try PDFUpdate.apply(.setPageLabels([]), to: url)
        #expect(try PDFStructure(bytes: [UInt8](Data(contentsOf: url))).pageLabelRanges() == [])
        #expect(PDFDocument(url: url)?.page(at: 0)?.label == "1")
    }

    @Test func pageLabelsInEveryStyle() {
        #expect(PageLabelRange(start: 0, style: .romanUpper, firstNumber: 1944).label(at: 0) == "MCMXLIV")
        #expect(PageLabelRange(start: 0, style: .lettersLower, firstNumber: 26).label(at: 1) == "aa")
        #expect(PageLabelRange(start: 0, style: .none, prefix: "Cover").label(at: 3) == "Cover")
        let ranges = [PageLabelRange(start: 0, style: .romanLower), PageLabelRange(start: 2)]
        #expect(PageLabelRange.labels(ranges, pageCount: 4) == ["i", "ii", "1", "2"])
    }

    @Test func refusesRangesThatDontFit() throws {
        let url = try classicPDF()
        let original = try Data(contentsOf: url)
        for ranges in [[PageLabelRange(start: 1)], [PageLabelRange(start: 0), PageLabelRange(start: 9)]] {
            #expect(throws: PDFUpdate.Problem.self) { try PDFUpdate.apply(.setPageLabels(ranges), to: url) }
        }
        #expect(try Data(contentsOf: url) == original)
    }

    @Test func fingerprintOfAKeptURLSeesTheSave() throws {
        let url = try classicPDF()
        _ = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])   // cached on this URL
        let before = PDFUpdate.Fingerprint(url)
        let text = try lines(try #require(PDFDocument(url: url)), "Ishmael")
        try PDFUpdate.apply(.addHighlight(page: 0, lines: text, color: [1, 1, 0], author: "Grant", name: UUID().uuidString), to: url)
        let after = PDFUpdate.Fingerprint(url)
        #expect(after != before)
        #expect(after == PDFUpdate.Fingerprint(URL(fileURLWithPath: url.path)))
        #expect(after.size == (try Data(contentsOf: url)).count)
    }

    @Test func aMarkMadeElsewhereIsFoundByItsRectangle() throws {
        // A highlight without /NM (as some apps write them), added by PDFKit's own saving.
        let url = try classicPDF()
        let document = try #require(PDFDocument(url: url))
        let bounds = try lines(document, "spleen", page: 1)[0]
        let other = PDFAnnotation(bounds: bounds, forType: .highlight, withProperties: nil)
        try #require(document.page(at: 1)).addAnnotation(other)
        #expect(document.write(to: url))
        let id = PDFMarkID(subtype: "Highlight", rect: try #require(try marks(url, page: 1).first).bounds, uniqueName: nil)
        try PDFUpdate.apply(.setText(page: 1, mark: id, text: "noted"), to: url)
        #expect(try marks(url, page: 1).first?.contents == "noted")
    }

    @Test func editingANoteDropsItsFormattedCopy() throws {
        // Acrobat also keeps a note's text with formatting, in /RC, and shows that one. (PDFKit
        // doesn't write /RC, so it's put in the file by hand, in place of something as long.)
        let url = try classicPDF()
        try PDFUpdate.apply(.addNote(page: 0, point: CGPoint(x: 300, y: 480), text: "old", author: "Grant", name: "note"), to: url)
        var bytes = try Data(contentsOf: url)
        let icon = try #require(bytes.range(of: Data("/Name /Comment".utf8), options: .backwards))
        bytes.replaceSubrange(icon, with: Data("/RC (old text)".utf8))
        try bytes.write(to: url)
        func formatted() throws -> [PDFValue] {
            let structure = try PDFStructure(bytes: [UInt8](Data(contentsOf: url)))
            return try structure.annotations(onPage: 0).compactMap { try structure.object($0.number, $0.generation).dictionary?["RC"] }
        }
        #expect(try formatted().count == 1)
        let id = PDFMarkID(subtype: "Text", rect: try #require(try marks(url).first).bounds, uniqueName: "note")
        try PDFUpdate.apply(.setText(page: 0, mark: id, text: "new"), to: url)
        #expect(try marks(url).first?.contents == "new")
        #expect(try formatted().isEmpty)
    }

    @Test func refusesEncryptedAndDamagedFiles() throws {
        let url = try classicPDF()
        let bytes = try Data(contentsOf: url)
        func replacing(_ old: String, with new: String, last: Bool = false) throws -> Data {
            let range = try #require(bytes.range(of: Data(old.utf8), options: last ? .backwards : []))
            var changed = bytes
            changed.replaceSubrange(range, with: Data(new.utf8))
            return changed
        }
        // Encrypted: an /Encrypt entry in the trailer.
        let encrypted = folder.appendingPathComponent("encrypted.pdf")
        try replacing("trailer\n<<", with: "trailer\n<< /Encrypt 99 0 R").write(to: encrypted)
        #expect(PDFUpdate.refusal(for: encrypted) == "it’s encrypted")
        // Damaged: startxref points to the wrong place.
        let damaged = folder.appendingPathComponent("damaged.pdf")
        let start = try #require(bytes.range(of: Data("startxref\n".utf8), options: .backwards))
        try (bytes[..<start.upperBound] + Data("12\n%%EOF\n".utf8)).write(to: damaged)
        #expect(PDFUpdate.refusal(for: damaged) == "its structure is damaged or unusual")
        let before = try Data(contentsOf: damaged)
        #expect(throws: PDFUpdate.Problem.self) {
            try PDFUpdate.apply(.addNote(page: 0, point: .zero, text: "x", author: "x", name: "x"), to: damaged)
        }
        #expect(try Data(contentsOf: damaged) == before)                   // untouched
        // Locked in Finder.
        try (url as NSURL).setResourceValue(true, forKey: .isUserImmutableKey)
        defer { try? (url as NSURL).setResourceValue(false, forKey: .isUserImmutableKey) }
        #expect(PDFUpdate.refusal(for: url) == "it’s locked")
    }

    @Test func aMarkGoneElsewhereIsReported() throws {
        let url = try classicPDF()
        let gone = PDFMarkID(subtype: "Highlight", rect: CGRect(x: 1, y: 1, width: 5, height: 5), uniqueName: nil)
        #expect(throws: PDFUpdate.Problem.markNotFound) { try PDFUpdate.apply(.remove(page: 0, mark: gone), to: url) }
    }

    @Test func parsesTheTrickyBits() throws {
        var parser = PDFParser(Array("<< /A (a\\(b\\)\\101\\\n) /B <48 49> /C [1 0 R -2.5 /N#20x] /D true >>".utf8))
        let value = try parser.parseValue()
        let dictionary = try #require(value.dictionary)
        #expect(dictionary["A"] == .string(Array("a(b)A".utf8)))
        #expect(dictionary["B"] == .string(Array("HI".utf8)))
        #expect(dictionary["C"] == .array([.reference(1, 0), .number("-2.5"), .name("N x")]))
        // And back again, read the same.
        var out: [UInt8] = []
        PDFWriter.write(value, into: &out)
        var again = PDFParser(out)
        #expect(try again.parseValue() == value)
    }
}
