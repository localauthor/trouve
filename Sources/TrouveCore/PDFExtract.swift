import Foundation
import PDFKit

/// Makes a new PDF from some of a PDF's pages. Text, fonts and pictures are copied as they are,
/// never encoded again, and only what the pages use is copied. The printed page numbers, the
/// outline's entries for these pages, and the links between them come along.
public enum PDFExtract {
    /// The new PDF's bytes. `pages` are in the order they're wanted (0 is the first page).
    public static func extract(_ pages: [Int], from structure: PDFStructure, withoutMarks: Bool) throws -> [UInt8] {
        guard !pages.isEmpty, Set(pages).count == pages.count, pages.allSatisfy(structure.pages.indices.contains) else {
            throw PDFStructure.Refusal.damaged("no such pages")
        }
        var copier = try PageCopier(structure, pages: pages, withoutMarks: withoutMarks)
        return try copier.run()
    }

    /// Saves a new PDF made of these pages at `destination`, never over another file. The
    /// original is only read. It's made and checked elsewhere on the same disk first, so a
    /// half-made one is never left behind. Slow for a big PDF: call it off the main thread.
    public static func save(_ pages: [Int], of url: URL, to destination: URL, withoutMarks: Bool) throws(PDFUpdate.Problem) {
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw .io(alreadyThere) }
        guard let data = try? Data(contentsOf: url.resolvingSymlinksInPath(), options: .mappedIfSafe) else { throw .io("the original can’t be read") }
        let bytes: [UInt8]
        do {
            bytes = try extract(pages, from: PDFStructure(bytes: [UInt8](data)), withoutMarks: withoutMarks)
        } catch { throw .io("Trouvé can’t copy its pages (\(PDFUpdate.reason(error)))") }

        let folder: URL
        do {
            folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                 appropriateFor: destination, create: true)
        } catch { throw .io("there’s no room for it, or the folder is read-only") }
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = folder.appendingPathComponent(destination.lastPathComponent)
        do { try Data(bytes).write(to: copy) } catch { throw .io(error.localizedDescription) }

        // It reads back, here and in PDFKit, with the same text on each page.
        guard (try? PDFStructure(bytes: bytes))?.pageCount == pages.count, let old = PDFDocument(data: data),
              let new = PDFDocument(url: copy), new.pageCount == pages.count else { throw .checkFailed("it doesn’t read back") }
        for (index, page) in pages.enumerated() where new.page(at: index)?.numberOfCharacters != old.page(at: page)?.numberOfCharacters {
            throw .checkFailed("the text of page \(page + 1) differs")
        }
        do {
            try FileManager.default.moveItem(at: copy, to: destination)   // never replaces a file
        } catch {
            throw .io((error as? CocoaError)?.code == .fileWriteFileExists ? alreadyThere : error.localizedDescription)
        }
    }

    private static let alreadyThere = "there’s already a file with that name"

    // MARK: Choosing pages

    /// The pages from one typed page to another, both included: printed labels ("xii", "214")
    /// first, then places in the PDF. nil if either isn't there.
    public static func range(from: String, to: String, labels: [String]) -> ClosedRange<Int>? {
        func find(_ typed: String, after start: Int) -> Int? {
            let typed = typed.trimmingCharacters(in: .whitespaces)
            guard !typed.isEmpty else { return nil }
            if let index = labels[start...].firstIndex(where: { $0.caseInsensitiveCompare(typed) == .orderedSame }) { return index }
            // A label that's only on an earlier page: the range would run backwards.
            guard !labels[..<start].contains(where: { $0.caseInsensitiveCompare(typed) == .orderedSame }),
                  let number = Int(typed), number > start, number <= labels.count else { return nil }
            return number - 1
        }
        guard !labels.isEmpty, let first = find(from, after: 0), let last = find(to, after: first) else { return nil }
        return first...last
    }

    /// A name for the new file, without the extension, that a Mac takes.
    public static func name(_ original: String, part: String) -> String {
        let part = part.components(separatedBy: CharacterSet(charactersIn: "/:").union(.newlines).union(.controlCharacters))
            .joined(separator: "-").trimmingCharacters(in: .whitespaces)
        let short = part.count > 80 ? part.prefix(80).trimmingCharacters(in: .whitespaces) + "…" : part
        return short.isEmpty ? original : "\(original) - \(short)"
    }

    /// The page label ranges of a PDF made of these pages: each keeps the number it had.
    static func labels(_ ranges: [PageLabelRange], for pages: [Int]) -> [PageLabelRange] {
        guard !ranges.isEmpty else { return [] }
        var result: [PageLabelRange] = []
        for (index, page) in pages.enumerated() {
            // A page before the first range shows its place in the PDF.
            var range = ranges.last { $0.start <= page } ?? PageLabelRange(start: 0)
            range.firstNumber += page - range.start
            range.start = index
            if let last = result.last, last.style == range.style, last.prefix == range.prefix,
               range.style == .none || last.firstNumber + index - last.start == range.firstNumber { continue }
            if range.style == .none { range.firstNumber = 1 }
            result.append(range)
        }
        return result
    }

    /// Annotations that aren't someone's highlights, notes or drawings, but part of the document.
    static let documentAnnotations: Set<String> = ["Link", "Widget", "Stamp", "Watermark", "PrinterMark", "TrapNet", "Movie", "Sound",
                                                   "Screen", "3D", "RichMedia", "Redact"]
}

private struct PageCopier {
    let structure: PDFStructure
    let pages: [Int]
    let withoutMarks: Bool
    let destinations: Destinations
    /// Where each chosen page is in the new PDF.
    let newIndex: [Int: Int]
    /// The old number of every page, and the chosen ones' new numbers.
    let allPages: Set<Int>
    var newNumbers: [Int: Int] = [:]
    /// Objects still to copy, by their old number.
    var pending: [(number: Int, generation: Int)] = []
    var objects: [Int: PDFValue] = [:]
    var next: Int

    static let catalog = 1, tree = 2

    init(_ structure: PDFStructure, pages: [Int], withoutMarks: Bool) throws {
        self.structure = structure
        self.pages = pages
        self.withoutMarks = withoutMarks
        destinations = try Destinations(structure)
        newIndex = Dictionary(uniqueKeysWithValues: pages.enumerated().map { ($1, $0) })
        allPages = Set(structure.pages.map(\.number))
        next = 3 + pages.count
        for (index, page) in pages.enumerated() {
            // (A page listed twice in the PDF keeps its first number here.)
            if newNumbers[structure.pages[page].number] == nil { newNumbers[structure.pages[page].number] = 3 + index }
        }
    }

    private func reference(toPage page: Int) -> PDFValue { .reference(3 + newIndex[page]!, 0) }

    mutating func run() throws -> [UInt8] {
        for (index, page) in pages.enumerated() { objects[3 + index] = .dictionary(try copyPage(page)) }

        var catalog = PDFDictionary([("Type", .name("Catalog")), ("Pages", .reference(Self.tree, 0))])
        objects[Self.tree] = .dictionary(PDFDictionary([
            ("Type", .name("Pages")), ("Count", .int(pages.count)), ("Kids", .array(pages.map(reference(toPage:)))),
        ]))
        let labels = PDFExtract.labels((try? structure.pageLabelRanges()) ?? [], for: pages)
        if !labels.isEmpty { catalog["PageLabels"] = PageLabelRange.tree(labels) }
        let root = try structure.resolve(structure.trailer["Root"])?.dictionary
        // Which layers show, for PDFs that have them.
        if let layers = root?["OCProperties"] { catalog["OCProperties"] = try copy(layers) }
        if let lang = try structure.resolve(root?["Lang"]) { catalog["Lang"] = lang }
        try copyPending()

        // A damaged outline is left out: the pages matter more.
        let outline = keptOutline((try? structure.outline()) ?? [])
        if !outline.isEmpty {
            catalog["Outlines"] = .reference(next, 0)
            let made = OutlineEntry.objects(outline, first: next, page: { _ in .null }, top: { _ in [] })
            for object in made { objects[object.number] = object.value }
            next += made.count
        }
        objects[Self.catalog] = .dictionary(catalog)
        return write()
    }

    // MARK: Pages

    private mutating func copyPage(_ index: Int) throws -> PDFDictionary {
        var page = try structure.page(index)
        for key in ["Resources", "MediaBox", "CropBox", "Rotate"] where page[key] == nil {
            page[key] = try structure.inherited(key, onPage: index)
        }
        if let resources = try structure.resolve(page["Resources"])?.dictionary {
            page["Resources"] = .dictionary(try usedPictures(resources, page: page))
        }
        // These belong to the whole document: its structure, article threads, other programs' data.
        for key in ["Parent", "StructParents", "B", "PieceInfo", "AA"] { page[key] = nil }
        let annotations = try structure.resolve(page["Annots"])?.array ?? []
        page["Annots"] = nil
        var kept: [PDFValue] = []
        for annotation in annotations {
            guard var dictionary = try structure.resolve(annotation)?.dictionary else { continue }
            let kind = try structure.resolve(dictionary["Subtype"])?.name ?? ""
            if withoutMarks && !PDFExtract.documentAnnotations.contains(kind) { continue }
            dictionary["StructParent"] = nil
            // A form field's parent leads to the same field on other pages.
            if kind == "Widget" { dictionary["Parent"] = nil }
            if kind == "Link", try destinations.isInternal(dictionary) {
                // A link to a page that isn't here would go nowhere.
                guard let target = try destinations.target(of: dictionary), newIndex[target.page] != nil else { continue }
                dictionary["A"] = nil
                dictionary["Dest"] = nil
                let place = target.place
                var copied = try copy(dictionary)
                copied["Dest"] = .array([reference(toPage: target.page)] + place)
                kept.append(add(.dictionary(copied), for: annotation))
                continue
            }
            kept.append(add(.dictionary(try copy(dictionary)), for: annotation))
        }
        var copied = try copy(page)
        copied["Type"] = .name("Page")
        copied["Parent"] = .reference(Self.tree, 0)
        if !kept.isEmpty { copied["Annots"] = .array(kept) }
        return copied
    }

    /// Adds an object that has been copied already; `old` is what it was in the PDF, so other
    /// objects that refer to it (a note's pop-up) find the copy.
    private mutating func add(_ value: PDFValue, for old: PDFValue) -> PDFValue {
        let number: Int
        if let known = old.reference.flatMap({ newNumbers[$0.0] }) {
            number = known
        } else {
            number = next
            next += 1
            if let (old, _) = old.reference { newNumbers[old] = number }
        }
        objects[number] = value
        return .reference(number, 0)
    }

    /// Some PDFs list every picture in the book on every page. Those the page never names are
    /// left out, or ten pages of a scan would be as big as all of it.
    private func usedPictures(_ resources: PDFDictionary, page: PDFDictionary) throws -> PDFDictionary {
        guard let pictures = try structure.resolve(resources["XObject"])?.dictionary, pictures.keys.count > 1 else { return resources }
        var names = Set<String>()
        let contents = try structure.resolve(page["Contents"])
        for part in contents?.array ?? contents.map({ [$0] }) ?? [] {
            guard case .stream(let dictionary, let raw)? = try structure.resolve(part),
                  let data = try? structure.decode(dictionary, raw) else { return resources }
            var position = 0
            while let slash = data[position...].firstIndex(of: UInt8(ascii: "/")) {
                var parser = PDFParser(data, at: slash)
                guard case .name(let name)? = try? parser.parseValue() else { return resources }
                names.insert(name)
                position = max(parser.position, slash + 1)
            }
        }
        var used = PDFDictionary()
        for key in pictures.keys where names.contains(key) {
            // A drawing without its own list uses the page's, so any picture may be needed.
            if let drawing = try structure.resolve(pictures[key])?.dictionary,
               try structure.resolve(drawing["Subtype"])?.name == "Form", drawing["Resources"] == nil { return resources }
            used[key] = pictures[key]
        }
        var result = resources
        result["XObject"] = .dictionary(used)
        return result
    }

    // MARK: Objects

    /// The value, with its references leading to the copies.
    private mutating func copy(_ value: PDFValue) throws -> PDFValue {
        switch value {
        case .reference(let number, let generation):
            if let known = newNumbers[number] { return .reference(known, 0) }
            // Nothing outside the chosen pages: not the other pages, nor what leads to them.
            guard !allPages.contains(number), structure.entries[number] != nil else { return .null }
            if let kind = try structure.object(number, generation).dictionary?["Type"]?.name,
               ["Catalog", "Pages", "StructTreeRoot", "StructElem", "ObjStm", "XRef"].contains(kind) { return .null }
            newNumbers[number] = next
            pending.append((number, generation))
            next += 1
            return .reference(next - 1, 0)
        case .array(let items): return .array(try items.map { try copy($0) })
        case .dictionary(let dictionary): return .dictionary(try copy(dictionary))
        case .stream(let dictionary, let data):
            var dictionary = dictionary
            dictionary["Length"] = nil   // written with the stream
            return .stream(try copy(dictionary), data)
        default: return value
        }
    }

    private mutating func copy(_ dictionary: PDFDictionary) throws -> PDFDictionary {
        var result = PDFDictionary()
        for key in dictionary.keys { result[key] = try copy(dictionary[key]!) }
        return result
    }

    private mutating func copyPending() throws {
        while let (number, generation) = pending.popLast() {
            objects[newNumbers[number]!] = try copy(structure.object(number, generation))
        }
    }

    // MARK: Outline

    /// The entries that go to the chosen pages, each under the nearest kept one above it.
    private func keptOutline(_ entries: [OutlineEntry]) -> [OutlineEntry] {
        var kept: [OutlineEntry] = []
        var above: [(old: Int, new: Int)] = []
        for entry in entries {
            above.removeAll { $0.old >= entry.level }
            guard let page = entry.page, newIndex[page] != nil else { continue }
            var copy = entry
            copy.level = (above.last?.new ?? -1) + 1
            above.append((entry.level, copy.level))
            copy.original?.dictionary = PDFDictionary([
                ("Title", .text(entry.title)), ("Dest", .array([reference(toPage: page)] + (entry.original?.place ?? []))),
            ])
            kept.append(copy)
        }
        return kept
    }

    // MARK: Writing

    private mutating func write() -> [UInt8] {
        var trailer = PDFDictionary([("Size", .int(next)), ("Root", .reference(Self.catalog, 0))])
        if let info = try? structure.resolve(structure.trailer["Info"])?.dictionary, let author = try? structure.resolve(info["Author"]) {
            trailer["Info"] = .reference(next, 0)
            trailer["Size"] = .int(next + 1)
            objects[next] = .dictionary(PDFDictionary([("Author", author)]))
        }
        var out = Array("%PDF-1.7\n%".utf8) + [0xE2, 0xE3, 0xCF, 0xD3, 10]
        var lines = "0000000000 65535 f\r\n"
        let count = trailer["Size"]!.int!
        for number in 1..<count {
            lines += String(format: "%010d 00000 n\r\n", out.count)
            out += Array("\(number) 0 obj\n".utf8)
            PDFWriter.write(objects.removeValue(forKey: number) ?? .null, into: &out)
            out += Array("\nendobj\n".utf8)
        }
        let start = out.count
        out += Array("xref\n0 \(count)\n\(lines)trailer\n".utf8)
        PDFWriter.write(trailer, into: &out)
        out += Array("\nstartxref\n\(start)\n%%EOF\n".utf8)
        return out
    }
}
