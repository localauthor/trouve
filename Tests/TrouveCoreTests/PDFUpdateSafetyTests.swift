import Foundation
import PDFKit
import Testing
@testable import TrouveCore

/// Files that once fooled the PDF writer: a trailer /Size too small, a symbolic link, and
/// permissions lost in the swap.
struct PDFUpdateSafetyTests {
    let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("trouve-safety-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// Two pages (objects 3 and 5) and six objects, with a classic xref table whose trailer
    /// says /Size `size` (7 is right).
    private func twoPagePDF(named name: String, size: Int = 7, catalog extra: String = "") throws -> URL {
        let content = "BT /F1 12 Tf 72 700 Td (Hello world) Tj ET"
        let page = "<< /Type /Page /Parent 2 0 R /Contents 4 0 R /Resources << /Font << /F1 6 0 R >> >> >>"
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R \(extra)>>",
            "<< /Type /Pages /Kids [3 0 R 5 0 R] /Count 2 /MediaBox [0 0 612 792] >>",
            page,
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream",
            page,
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
        ]
        var out = "%PDF-1.4\n"
        var offsets: [Int] = []
        for (index, body) in objects.enumerated() {
            offsets.append(out.utf8.count)
            out += "\(index + 1) 0 obj\n\(body)\nendobj\n"
        }
        let xref = out.utf8.count
        out += "xref\n0 7\n0000000000 65535 f \n"
        for offset in offsets { out += String(format: "%010d 00000 n \n", offset) }
        out += "trailer\n<< /Size \(size) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        let url = folder.appendingPathComponent(name)
        try Data(out.utf8).write(to: url)
        return url
    }

    private func highlight(_ url: URL) throws {
        try PDFUpdate.apply(.addHighlight(page: 0, lines: [CGRect(x: 72, y: 700, width: 80, height: 12)],
                                          color: [1, 0.9, 0.3], author: "Test", name: UUID().uuidString),
                            to: url, backups: PDFBackups(folder: folder.appendingPathComponent("Backups")))
    }

    private func structure(_ url: URL) throws -> PDFStructure {
        try PDFStructure(bytes: [UInt8](Data(contentsOf: url)))
    }

    // MARK: A /Size too small

    @Test func newObjectsGoPastATooSmallSize() throws {
        let url = try twoPagePDF(named: "small-size.pdf", size: 5)
        #expect(try structure(url).firstFree == 7)
        try highlight(url)
        let after = try structure(url)
        // Page 2 (object 5) is still the page it was, and the font (6) still a font.
        #expect(after.pages.map(\.number) == [3, 5])
        #expect(try after.page(1)["Type"]?.name == "Page")
        #expect(try after.object(6).dictionary?["Type"]?.name == "Font")
        #expect(PDFDocument(url: url)?.pageCount == 2)
        #expect(PDFDocument(url: url)?.page(at: 0)?.annotations.count == 1)
    }

    @Test func checkFindsAnObjectReplaced() throws {
        let url = try twoPagePDF(named: "replaced.pdf")
        let before = try structure(url)
        // An update that puts something else in page 2's place, as the old writer did.
        let bad = PDFUpdate.section([(5, 0, .dictionary(PDFDictionary([("Type", .name("XObject"))])))],
                                    after: before, nextFree: 7)
        let after = try PDFStructure(bytes: before.bytes + bad)
        let edit = PDFEdit.addNote(page: 0, point: .zero, text: "x", author: "a", name: "n")
        #expect(throws: PDFUpdate.Problem.self) { try PDFUpdate.checkUnchanged(before: before, after: after, edit: edit) }
        // The page being changed may be rewritten.
        let good = PDFUpdate.section([(3, 0, .dictionary(try before.page(0)))], after: before, nextFree: 7)
        try PDFUpdate.checkUnchanged(before: before, after: try PDFStructure(bytes: before.bytes + good), edit: edit)
    }

    // MARK: Symbolic links

    @Test func aLinkedFileIsChangedNotTheLink() throws {
        let target = try twoPagePDF(named: "target.pdf")
        let link = folder.appendingPathComponent("link.pdf")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let size = try Data(contentsOf: target).count
        try highlight(link)
        // The link is still a link, to the same file, which has the highlight.
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == target.path)
        #expect(try Data(contentsOf: target).count > size)
        #expect(PDFDocument(url: target)?.page(at: 0)?.annotations.count == 1)
    }

    @Test func aLinkToNothingIsRefused() throws {
        let link = folder.appendingPathComponent("dangling.pdf")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder.appendingPathComponent("gone.pdf"))
        #expect(PDFUpdate.refusal(for: link) != nil)
        #expect(throws: PDFUpdate.Problem.self) { try highlight(link) }
    }

    // MARK: Signed PDFs

    @Test func signedPDFsAreRefused() throws {
        let flagged = try twoPagePDF(named: "flagged.pdf", catalog: "/AcroForm << /Fields [] /SigFlags 3 >> ")
        let certified = try twoPagePDF(named: "certified.pdf", catalog: "/Perms << /DocMDP 6 0 R >> ")
        let field = try twoPagePDF(named: "field.pdf",
                                   catalog: "/AcroForm << /Fields [<< /FT /Sig /T (Signature1) /V << /Type /Sig >> >>] >> ")
        for url in [flagged, certified, field] {
            #expect(try structure(url).isSigned)
            #expect(PDFUpdate.refusal(for: url) == PDFUpdate.signedRefusal)
            let size = try Data(contentsOf: url).count
            #expect(throws: PDFUpdate.Problem.cantEdit(PDFUpdate.signedRefusal)) { try highlight(url) }
            #expect(try Data(contentsOf: url).count == size)
        }
    }

    @Test func anEmptySignatureFieldIsNotASignature() throws {
        let url = try twoPagePDF(named: "unsigned-field.pdf",
                                 catalog: "/AcroForm << /Fields [<< /FT /Sig /T (Signature1) >>] >> ")
        #expect(try !structure(url).isSigned)
        #expect(PDFUpdate.refusal(for: url) == nil)
    }

    // MARK: qpdf

    @Test func aToolThatHangsIsStopped() {
        let start = Date()
        #expect(PDFUpdate.run("/bin/sleep", ["10"], timeout: 0.3) == nil)
        #expect(Date().timeIntervalSince(start) < 5)
        #expect(PDFUpdate.run("/usr/bin/true", [], timeout: 5) == 0)
    }

    // MARK: Backups

    @Test func oldBackupsArePrunedWithoutASave() throws {
        let backups = PDFBackups(folder: folder.appendingPathComponent("Backups"))
        try highlight(try twoPagePDF(named: "kept.pdf"))
        let copies = { try FileManager.default.contentsOfDirectory(atPath: backups.folder.path).filter { $0.hasSuffix(".pdf") } }
        #expect(try copies().count == 1)
        backups.prune(now: Date().addingTimeInterval(29 * 86_400))
        #expect(try copies().count == 1)
        backups.prune(now: Date().addingTimeInterval(31 * 86_400))
        #expect(try copies().isEmpty)
    }

    @Test func backupsFromSavesAtOnceAreAllListed() throws {
        let backups = PDFBackups(folder: folder.appendingPathComponent("Backups"))
        let urls = try (0..<8).map { try twoPagePDF(named: "many-\($0).pdf") }
        DispatchQueue.concurrentPerform(iterations: urls.count) { try? backups.keep(urls[$0]) }
        let list = try JSONSerialization.jsonObject(with: Data(contentsOf: backups.folder.appendingPathComponent("backups.json")))
        #expect((list as? [String: Any])?.count == urls.count)
    }

    // MARK: Permissions

    @Test func permissionsAreKept() throws {
        let url = try twoPagePDF(named: "shared.pdf")
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: url.path)
        try highlight(url)
        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(permissions == 0o640)
    }
}
