import Foundation
import Testing
@testable import TrouveCore

/// Damaged PDFs are refused. Each of these once crashed Trouvé, as soon as the PDF was selected.
struct PDFDamagedTests {
    /// A PDF of one page (object 3), with a stream (4) that the catalog mentions.
    /// - Parameters:
    ///   - size: the trailer's /Size.
    ///   - subsection: the first line of the xref table.
    ///   - offsets: objects the xref table puts somewhere else than where they are.
    private func classic(catalog extra: String = "", length: String = "3", size: String = "5",
                         subsection: String = "0 5", offsets: [Int: Int] = [:]) -> [UInt8] {
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R /AcroForm 4 0 R \(extra)>>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 /MediaBox [0 0 612 792] >>",
            "<< /Type /Page /Parent 2 0 R >>",
            "<< /Length \(length) >>\nstream\nabc\nendstream",
        ]
        var out = "%PDF-1.4\n"
        var places: [Int] = []
        for (index, body) in objects.enumerated() {
            places.append(offsets[index + 1] ?? out.utf8.count)
            out += "\(index + 1) 0 obj\n\(body)\nendobj\n"
        }
        let xref = out.utf8.count
        out += "xref\n\(subsection)\n0000000000 65535 f \n"
        for place in places { out += String(format: "%010d 00000 n \n", place) }
        out += "trailer\n<< /Size \(size) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return [UInt8](out.utf8)
    }

    /// The same page in a PDF with an xref stream, and the page tree (2) in an object stream (4).
    /// `place` changes where the xref says an object is: its kind (1 in the file, 2 in an object
    /// stream) and offset (or object stream).
    private func streams(widths: String = "1 8 2", index: String = "0 6", count: String = "1", first: String = "4",
                         place: [Int: (kind: Int, at: Int)] = [:]) -> [UInt8] {
        let tree = "2 0 << /Type /Pages /Kids [3 0 R] /Count 1 >>"
        let objects = [
            (1, "<< /Type /Catalog /Pages 2 0 R >>"),
            (3, "<< /Type /Page /Parent 2 0 R >>"),
            (4, "<< /Type /ObjStm /N \(count) /First \(first) /Length \(tree.utf8.count) >>\nstream\n\(tree)\nendstream"),
        ]
        var out = [UInt8]("%PDF-1.5\n".utf8)
        var places = [2: (kind: 2, at: 4)]
        for (number, body) in objects {
            places[number] = (1, out.count)
            out += Array("\(number) 0 obj\n\(body)\nendobj\n".utf8)
        }
        let xref = out.count
        places[5] = (1, xref)
        places.merge(place) { $1 }
        var rows: [UInt8] = []
        for number in 0...5 {
            let row = places[number] ?? (0, 0)
            rows.append(UInt8(row.kind))
            rows += (0..<8).reversed().map { UInt8(truncatingIfNeeded: row.at >> ($0 * 8)) }
            rows += [0, 0]
        }
        out += Array("5 0 obj\n<< /Type /XRef /Size 6 /W [\(widths)] /Index [\(index)] /Root 1 0 R /Length \(rows.count) >>\nstream\n".utf8)
        out += rows
        out += Array("\nendstream\nendobj\nstartxref\n\(xref)\n%%EOF\n".utf8)
        return out
    }

    private func isRefused(_ bytes: [UInt8]) -> Bool {
        do { _ = try PDFStructure(bytes: bytes) } catch { return true }
        return false
    }

    @Test func undamagedOnesAreRead() throws {
        #expect(try PDFStructure(bytes: classic()).pages.map(\.number) == [3])
        #expect(try PDFStructure(bytes: streams()).pages.map(\.number) == [3])
    }

    @Test(arguments: [9_999_999, 9_999_999_999]) func objectsPastTheEnd(offset: Int) {
        #expect(isRefused(classic(offsets: [2: offset])))
        #expect(isRefused(streams(place: [3: (1, offset)])))
    }

    @Test func objectsBeforeTheStart() {
        #expect(isRefused(streams(place: [3: (1, -50)])))
        #expect(isRefused(streams(first: "-900")))
    }

    @Test(arguments: ["9223372036854775807", "1000000000000000000000000000000", "1e300", "inf"])
    func sizesTooLargeToAddTo(number: String) {
        #expect(isRefused(classic(size: number)))
        #expect(isRefused(classic(subsection: "\(number) 5")))
        #expect(isRefused(streams(index: "\(number) 6")))
        // Only the form is damaged, so the PDF is read, and the form counts as missing.
        #expect((try? PDFStructure(bytes: classic(length: number)))?.isSigned == false)
    }

    @Test func negativeSizes() {
        #expect(isRefused(streams(widths: "1 -8 18")))
        #expect(isRefused(streams(index: "0 -6")))
        #expect(isRefused(streams(count: "-1")))
    }

    @Test func objectsThatNeedThemselves() {
        #expect((try? PDFStructure(bytes: classic(length: "4 0 R")))?.isSigned == false)
        #expect(isRefused(streams(place: [2: (2, 2)])))
    }

    @Test func arraysInArraysWithoutEnd() {
        let deep = String(repeating: "[", count: 200_000)
        #expect(isRefused(classic(catalog: "/X \(deep) ")))
        #expect(isRefused(classic(catalog: "/X \(deep.replacingOccurrences(of: "[", with: "<< /X ")) ")))
    }

    @Test func bytesThatAreNotText() {
        var parser = PDFParser([0xFF, 0xFF, 0xFF])
        _ = parser.readToken()
        #expect(parser.atEnd)
        #expect(parser.peekToken().isEmpty)
    }
}
