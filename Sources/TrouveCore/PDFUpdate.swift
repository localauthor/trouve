import CryptoKit
import Foundation
import PDFKit
import os

/// A highlight or note in a PDF, as Trouvé finds it again: its kind and rectangle on the
/// page, and its unique name (/NM) if it has one.
public struct PDFMarkID: Equatable, Sendable {
    public var subtype: String
    public var rect: CGRect
    public var uniqueName: String?

    public init(subtype: String, rect: CGRect, uniqueName: String?) {
        self.subtype = subtype
        self.rect = rect
        self.uniqueName = uniqueName
    }
}

/// A change to a PDF: its highlights and notes, its page labels, or its outline.
public enum PDFEdit: Sendable {
    /// `lines` are the highlighted lines' rectangles, in page space. `name` is its unique
    /// name (/NM), to find it again.
    case addHighlight(page: Int, lines: [CGRect], color: [Double], author: String, name: String)
    /// A note stuck on the page with its top left corner at `point`.
    case addNote(page: Int, point: CGPoint, text: String, author: String, name: String)
    /// A highlight's (or note's) text; empty removes it from a highlight.
    case setText(page: Int, mark: PDFMarkID, text: String)
    case remove(page: Int, mark: PDFMarkID)
    /// The whole list of page label ranges, in page order; empty removes the labels.
    case setPageLabels([PageLabelRange])
    /// The whole outline, in reading order; empty removes it.
    case setOutline([OutlineEntry])

    /// The page whose annotations change; nil when no page's do.
    var page: Int? {
        switch self {
        case .addHighlight(let page, _, _, _, _), .addNote(let page, _, _, _, _), .setText(let page, _, _), .remove(let page, _): page
        case .setPageLabels, .setOutline: nil
        }
    }
}

/// Saves highlights, notes, page labels and outlines into a PDF the way PDF Expert and Acrobat do: by appending the
/// new and changed objects to the end of the file (an "incremental update"). Nothing already
/// in the file is rewritten, so the file grows by a few hundred bytes, not by re-encoding it.
///
/// Safety, in order:
/// 1. Only PDFs this reader fully understands are changed (`PDFStructure` refuses the rest),
///    and only local, writable, unlocked, unencrypted ones.
/// 2. The change is written to a copy, on the same disk, and synced to disk.
/// 3. The copy is checked before it replaces the file: it starts with the original's exact
///    bytes; it reads back (with this reader and with PDFKit) with the same pages, every
///    other annotation where it was, and the change in place; and `qpdf --check`, if it's
///    installed, finds nothing the original didn't have.
/// 4. If the file changed meanwhile (PDF Expert saved it, say), the change is made again on
///    the new version. The swap is coordinated with other apps (NSFileCoordinator).
/// 5. The swap is atomic and keeps the file's tags, other attributes and creation date.
/// 6. Before Trouvé first changes a file, a copy of it goes into the backup folder
///    (`PDFBackups`), kept for 30 days.
public enum PDFUpdate {
    public enum Problem: Error, Equatable {
        /// The file is one Trouvé won't change; why, in a few words.
        case cantEdit(String)
        /// The highlight or note isn't in the file any more (removed elsewhere?).
        case markNotFound
        /// The file kept changing while Trouvé tried to save.
        case changedElsewhere
        /// A check of the new version failed; the file wasn't touched.
        case checkFailed(String)
        case io(String)

        public var message: String {
            switch self {
            case .cantEdit(let why): "Trouvé can’t safely add highlights to this PDF (\(why))."
            case .markNotFound: "That highlight or note isn’t in the file any more. It may have been changed in another app."
            case .changedElsewhere: "The PDF kept changing in another app, so Trouvé didn’t save. Try again."
            case .checkFailed(let what): "Trouvé didn’t save, because a check of the new version failed (\(what)). The PDF is unchanged."
            case .io(let what): "Couldn’t save the PDF: \(what)."
            }
        }
    }

    // MARK: Can it be changed?

    /// Why Trouvé won't change this PDF, or nil if it will.
    public static func refusal(for url: URL) -> String? {
        let url = url.resolvingSymlinksInPath()
        if let why = fileRefusal(url) { return why }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return "it can’t be read" }
        do {
            return try PDFStructure(bytes: [UInt8](data)).isSigned ? signedRefusal : nil
        } catch {
            return reason(error)
        }
    }

    private static func fileRefusal(_ url: URL) -> String? {
        let keys: Set<URLResourceKey> = [.isUserImmutableKey, .isWritableKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey,
                                         .isSymbolicLinkKey, .isRegularFileKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return "it can’t be read" }
        // `apply` resolves links first; a link left here points nowhere (or in a loop).
        if values.isSymbolicLink == true || values.isRegularFile != true { return "it isn’t an ordinary file" }
        if values.isUserImmutable == true { return "it’s locked" }
        if values.isWritable != true || !FileManager.default.isWritableFile(atPath: url.deletingLastPathComponent().path) {
            return "it’s read-only"
        }
        if values.isUbiquitousItem == true, values.ubiquitousItemDownloadingStatus != .current { return "it’s in iCloud and not downloaded" }
        return nil
    }

    /// Adding to a signed PDF would make readers report it as changed since it was signed.
    static let signedRefusal = "it’s digitally signed"

    public static func reason(_ error: Error) -> String {
        switch error as? PDFStructure.Refusal {
        case .encrypted?: "it’s encrypted"
        case .damaged?: "its structure is damaged or unusual"
        case .unsupported?: "it uses a feature Trouvé doesn’t handle"
        case nil: "it can’t be read"
        }
    }

    // MARK: Saving

    /// Makes the change in the file, with every check above. Throws without touching the
    /// file if anything is wrong. Slow for a big PDF (it reads the whole file and checks it),
    /// so call it off the main thread.
    public static func apply(_ edit: PDFEdit, to url: URL, backups: PDFBackups? = nil) throws(Problem) {
        // A symbolic link: the file it points to is changed (and replaced), never the link,
        // and nothing is ever written through the link.
        let url = url.resolvingSymlinksInPath()
        if let why = fileRefusal(url) { throw .cantEdit(why) }
        for _ in 0..<3 {
            let before = Fingerprint(url)
            // Mapped, then copied once: the file is held in memory once, not twice.
            guard let original = try? [UInt8](Data(contentsOf: url, options: .mappedIfSafe)) else { throw .io("it can’t be read") }
            guard Fingerprint(url) == before else { continue }   // changed while being read
            let structure: PDFStructure
            do { structure = try PDFStructure(bytes: original) } catch { throw .cantEdit(reason(error)) }
            if structure.isSigned { throw .cantEdit(signedRefusal) }
            let update = try appended(edit, to: structure)

            let folder: URL
            do {
                folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                     appropriateFor: url, create: true)
            } catch { throw .io("no room for a temporary copy") }
            defer { try? FileManager.default.removeItem(at: folder) }
            let copy = folder.appendingPathComponent(url.lastPathComponent)
            do {
                try FileManager.default.copyItem(at: url, to: copy)   // with its tags and other attributes
                // Write only to the copy itself: never through a link to the original.
                guard try copy.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                    throw Problem.io("the temporary copy isn’t a file")
                }
                let handle = try FileHandle(forUpdating: copy)
                defer { try? handle.close() }
                guard try handle.seekToEnd() == UInt64(original.count) else { continue }   // changed while copying
                try handle.write(contentsOf: update)
                try handle.synchronize()
            } catch {
                throw .io("the temporary copy couldn’t be written")
            }
            try check(copy, against: structure, url: url, after: edit)
            try backups?.keep(url)
            guard Fingerprint(url) == before else { continue }   // saved elsewhere meanwhile: again, on the new version
            // Checked once more inside the coordinated write: coordinating asks other apps to
            // save first, and their save must not be replaced by a version made without it.
            guard try replace(url, with: copy, ifStill: before) else { continue }
            return
        }
        throw .changedElsewhere
    }

    /// The bytes to append to the file for this change.
    static func appended(_ edit: PDFEdit, to structure: PDFStructure) throws(Problem) -> [UInt8] {
        do {
            if case .setPageLabels(let ranges) = edit { return try labelled(ranges, structure) }
            if case .setOutline(let entries) = edit { return try outlined(entries, structure) }
            let index = edit.page ?? -1
            let page = structure.pages[safe: index] ?? (-1, -1)
            guard page.number > 0 else { throw Problem.checkFailed("no page \(index + 1)") }
            var pageDictionary = try structure.page(index)
            var annotations = try structure.annotations(onPage: index).map { PDFValue.reference($0.number, $0.generation) }
            var objects: [(number: Int, generation: Int, value: PDFValue)] = []
            var next = structure.firstFree
            let pageRef = PDFValue.reference(page.number, page.generation)

            switch edit {
            case .addHighlight(_, let lines, let color, let author, let name):
                let appearance = next, annotation = next + 1
                next += 2
                let (dictionary, stream) = highlight(lines: lines, color: color, author: author, name: name, page: pageRef,
                                                     appearance: .reference(appearance, 0))
                objects.append((appearance, 0, stream))
                objects.append((annotation, 0, .dictionary(dictionary)))
                annotations.append(.reference(annotation, 0))
            case .addNote(_, let point, let text, let author, let name):
                let annotation = next
                next += 1
                objects.append((annotation, 0, .dictionary(note(at: point, text: text, author: author, name: name, page: pageRef))))
                annotations.append(.reference(annotation, 0))
            case .setText(_, let mark, let text):
                let (number, generation, dictionary) = try find(mark, onPage: index, in: structure)
                var changed = dictionary
                changed["Contents"] = text.isEmpty ? nil : .text(text)
                // The same text with formatting, as Acrobat keeps it: it would go on showing the old one.
                changed["RC"] = nil
                changed["M"] = .string(Array(dateString().utf8))
                objects.append((number, generation, .dictionary(changed)))
            case .remove(_, let mark):
                let (number, generation, dictionary) = try find(mark, onPage: index, in: structure)
                annotations.removeAll { $0 == .reference(number, generation) || $0 == dictionary["Popup"] }
            case .setPageLabels, .setOutline:
                break   // done above
            }
            if case .setText = edit {} else {
                pageDictionary["Annots"] = .array(annotations)
                objects.append((page.number, page.generation, .dictionary(pageDictionary)))
            }
            return section(objects, after: structure, nextFree: next)
        } catch let problem as Problem {
            throw problem
        } catch {
            throw .cantEdit(reason(error))
        }
    }

    /// The new catalog, with these page labels. The catalog is the only object that changes.
    private static func labelled(_ ranges: [PageLabelRange], _ structure: PDFStructure) throws -> [UInt8] {
        // The standard wants a range at the first page, and each range after the one before.
        guard ranges.isEmpty || ranges[0].start == 0,
              zip(ranges, ranges.dropFirst()).allSatisfy({ $0.start < $1.start }),
              ranges.allSatisfy({ $0.start < structure.pages.count && $0.firstNumber >= 1 }) else {
            throw Problem.checkFailed("the page ranges don’t fit this PDF")
        }
        var (number, generation, catalog) = try catalog(of: structure)
        catalog["PageLabels"] = ranges.isEmpty ? nil : PageLabelRange.tree(ranges)
        return section([(number, generation, .dictionary(catalog))], after: structure, nextFree: structure.firstFree)
    }

    /// The new outline, all in new objects, and the catalog that leads to it. The old outline
    /// stays in the file, unused, as everything already there does.
    static func outlined(_ entries: [OutlineEntry], _ structure: PDFStructure) throws -> [UInt8] {
        guard OutlineEntry.areNested(entries), entries.allSatisfy({ $0.page.map(structure.pages.indices.contains) ?? true }) else {
            throw Problem.checkFailed("the outline doesn’t fit this PDF")
        }
        var (number, generation, catalog) = try catalog(of: structure)
        let first = structure.firstFree
        let objects = entries.isEmpty ? [] : try OutlineEntry.objects(
            entries, first: first,
            page: { .reference(structure.pages[$0].number, structure.pages[$0].generation) },
            top: structure.topPlace(ofPage:))
        catalog["Outlines"] = entries.isEmpty ? nil : .reference(first, 0)
        return section(objects + [(number, generation, .dictionary(catalog))], after: structure, nextFree: first + objects.count)
    }

    private static func catalog(of structure: PDFStructure) throws -> (Int, Int, PDFDictionary) {
        guard let (number, generation) = structure.trailer["Root"]?.reference,
              let catalog = try structure.object(number, generation).dictionary else {
            throw PDFStructure.Refusal.damaged("no catalog")
        }
        return (number, generation, catalog)
    }

    private static func find(_ mark: PDFMarkID, onPage page: Int, in structure: PDFStructure) throws -> (Int, Int, PDFDictionary) {
        var found: [(Int, Int, PDFDictionary)] = []
        for ref in try structure.annotations(onPage: page) {
            guard let dictionary = try structure.object(ref.number, ref.generation).dictionary,
                  dictionary["Subtype"]?.name == mark.subtype else { continue }
            if let name = mark.uniqueName, let other = try structure.resolve(dictionary["NM"])?.text {
                if other == name { found.append((ref.number, ref.generation, dictionary)) }
            } else if let rect = rect(try structure.resolve(dictionary["Rect"])), close(rect, mark.rect) {
                found.append((ref.number, ref.generation, dictionary))
            }
        }
        guard found.count == 1 else { throw Problem.markNotFound }
        return found[0]
    }

    // MARK: The new objects

    private static func highlight(lines: [CGRect], color: [Double], author: String, name: String, page: PDFValue,
                                  appearance: PDFValue) -> (PDFDictionary, PDFValue) {
        let bounds = lines.dropFirst().reduce(lines[0]) { $0.union($1) }
        // Each line's corners: top left, top right, bottom left, bottom right (as Acrobat writes them).
        let quads = lines.flatMap { [$0.minX, $0.maxY, $0.maxX, $0.maxY, $0.minX, $0.minY, $0.maxX, $0.minY] }
        let rgb = color.map { String(format: "%.3f", $0) }.joined(separator: " ")
        var drawing = "q /GS0 gs \(rgb) rg\n"
        for line in lines {
            let (l, r, t, b) = (fmt(line.minX), fmt(line.maxX), fmt(line.maxY), fmt(line.minY))
            drawing += "\(l) \(t) m \(r) \(t) l \(r) \(b) l \(l) \(b) l h f\n"
        }
        drawing += "Q"
        let state = PDFDictionary([("Type", .name("ExtGState")), ("BM", .name("Multiply")), ("CA", .int(1)), ("ca", .int(1))])
        let form = PDFDictionary([
            ("Type", .name("XObject")), ("Subtype", .name("Form")), ("BBox", box(bounds)),
            ("Resources", .dictionary(PDFDictionary([("ExtGState", .dictionary(PDFDictionary([("GS0", .dictionary(state))])))]))),
        ])
        let annotation = PDFDictionary([
            ("Type", .name("Annot")), ("Subtype", .name("Highlight")), ("Rect", box(bounds)),
            ("QuadPoints", .array(quads.map { .real($0) })), ("C", .array(color.map { .real($0) })),
            ("T", .text(author)), ("M", .string(Array(dateString().utf8))), ("NM", .text(name)),
            ("F", .int(4)), ("P", page), ("AP", .dictionary(PDFDictionary([("N", appearance)]))),
        ])
        return (annotation, .stream(form, Array(drawing.utf8)))
    }

    private static func note(at point: CGPoint, text: String, author: String, name: String, page: PDFValue) -> PDFDictionary {
        PDFDictionary([
            ("Type", .name("Annot")), ("Subtype", .name("Text")),
            ("Rect", box(CGRect(x: point.x, y: point.y - 20, width: 20, height: 20))),
            ("Contents", .text(text)), ("Name", .name("Comment")), ("C", .array([1, 0.86, 0.2].map { .real($0) })),
            ("T", .text(author)), ("M", .string(Array(dateString().utf8))), ("NM", .text(name)),
            ("F", .int(28)), ("Open", .bool(false)), ("P", page),
        ])
    }

    /// The objects, then an xref section of the same kind as the file's newest, then a trailer.
    static func section(_ objects: [(number: Int, generation: Int, value: PDFValue)], after structure: PDFStructure,
                        nextFree: Int) -> [UInt8] {
        let base = structure.bytes.count
        var out: [UInt8] = []
        if let last = structure.bytes.last, last != 10 && last != 13 { out.append(10) }
        var offsets: [Int: (offset: Int, generation: Int)] = [:]
        for object in objects {
            offsets[object.number] = (base + out.count, object.generation)
            out += Array("\(object.number) \(object.generation) obj\n".utf8)
            PDFWriter.write(object.value, into: &out)
            out += Array("\nendobj\n".utf8)
        }
        // The trailer keeps the file's /Root, /Info and /ID.
        var trailer = PDFDictionary()
        for key in ["Root", "Info", "ID"] { trailer[key] = structure.trailer[key] }
        trailer["Prev"] = .int(structure.startxref)

        if structure.newestIsStream {
            let streamNumber = nextFree
            let streamOffset = base + out.count
            offsets[streamNumber] = (streamOffset, 0)
            let width = streamOffset + 64 < 1 << 32 ? 4 : 8
            var rows: [UInt8] = []
            let numbers = offsets.keys.sorted()
            for number in numbers {
                let entry = offsets[number]!
                rows.append(1)
                rows += (0..<width).reversed().map { UInt8(truncatingIfNeeded: entry.offset >> ($0 * 8)) }
                rows += [UInt8(truncatingIfNeeded: entry.generation >> 8), UInt8(truncatingIfNeeded: entry.generation)]
            }
            var dictionary = PDFDictionary([("Type", .name("XRef")), ("Size", .int(max(structure.size, streamNumber + 1)))])
            dictionary["W"] = .array([.int(1), .int(width), .int(2)])
            dictionary["Index"] = .array(runs(numbers).flatMap { [PDFValue.int($0.start), .int($0.count)] })
            for key in trailer.keys { dictionary[key] = trailer[key] }
            out += Array("\(streamNumber) 0 obj\n".utf8)
            PDFWriter.write(.stream(dictionary, rows), into: &out)
            out += Array("\nendobj\nstartxref\n\(streamOffset)\n%%EOF\n".utf8)
        } else {
            let xrefOffset = base + out.count
            let numbers = offsets.keys.sorted()
            out += Array("xref\n".utf8)
            for run in runs(numbers) {
                out += Array("\(run.start) \(run.count)\n".utf8)
                for number in run.start..<(run.start + run.count) {
                    let entry = offsets[number]!
                    out += Array(String(format: "%010d %05d n\r\n", entry.offset, entry.generation).utf8)
                }
            }
            trailer["Size"] = .int(max(structure.size, (numbers.last ?? 0) + 1))
            out += Array("trailer\n".utf8)
            PDFWriter.write(trailer, into: &out)
            out += Array("\nstartxref\n\(xrefOffset)\n%%EOF\n".utf8)
        }
        return out
    }

    // MARK: Checking the new version

    /// `before` is the original, as already read (its bytes are reused, not read again).
    private static func check(_ copy: URL, against before: PDFStructure, url: URL, after edit: PDFEdit) throws(Problem) {
        let original = before.bytes
        guard let bytes = try? [UInt8](Data(contentsOf: copy, options: .mappedIfSafe)) else {
            throw .checkFailed("the copy can’t be read")
        }
        // 1. Nothing already in the file changed.
        guard bytes.count > original.count, bytes.starts(with: original) else { throw .checkFailed("the original bytes changed") }
        // 2. This reader reads it, with the same pages.
        let after: PDFStructure
        do { after = try PDFStructure(bytes: bytes) } catch { throw .checkFailed("it doesn’t read back") }
        guard after.pages.count == before.pages.count else { throw .checkFailed("the page count changed") }
        try checkUnchanged(before: before, after: after, edit: edit)
        // 3. PDFKit reads it: same pages, the same annotations on every other page, the change in place.
        guard let old = PDFDocument(url: url), let new = PDFDocument(url: copy), old.pageCount == new.pageCount,
              old.pageCount == before.pages.count else { throw .checkFailed("PDFKit reads it differently") }
        for index in 0..<old.pageCount where index != edit.page {
            guard old.page(at: index)?.annotations.count == new.page(at: index)?.annotations.count else {
                throw .checkFailed("annotations on page \(index + 1) changed")
            }
        }
        let was = edit.page.flatMap { old.page(at: $0)?.annotations } ?? []
        let now = edit.page.flatMap { new.page(at: $0)?.annotations } ?? []
        switch edit {
        case .addHighlight(_, let lines, _, _, _):
            let bounds = lines.dropFirst().reduce(lines[0]) { $0.union($1) }
            guard now.count == was.count + 1, now.contains(where: { $0.type == "Highlight" && close($0.bounds, bounds) }) else {
                throw .checkFailed("the highlight isn’t there")
            }
        case .addNote(_, let point, let text, _, _):
            guard now.count == was.count + 1, now.contains(where: { $0.type == "Text" && $0.contents == text && abs($0.bounds.minX - point.x) < 1 }) else {
                throw .checkFailed("the note isn’t there")
            }
        case .setText(_, let mark, let text):
            guard now.count == was.count, now.contains(where: { matches($0, mark) && ($0.contents ?? "") == text }) else {
                throw .checkFailed("the note wasn’t changed")
            }
        case .remove(_, let mark):
            guard now.count < was.count, !now.contains(where: { matches($0, mark) }) else { throw .checkFailed("it wasn’t removed") }
        case .setPageLabels(let ranges):
            guard (try? after.pageLabelRanges()) == ranges else { throw .checkFailed("the page labels don’t read back") }
            // PDFKit shows the same labels (letters and empty labels it may write its own way).
            let labels = PageLabelRange.labels(ranges, pageCount: new.pageCount)
            for (index, range) in ranges.enumerated() where [.decimal, .romanLower, .romanUpper].contains(range.style) {
                guard new.page(at: range.start)?.label == labels[range.start] else {
                    throw .checkFailed("PDFKit reads range \(index + 1) differently")
                }
            }
        case .setOutline(let entries):
            guard (try? after.outline()) == entries else { throw .checkFailed("the outline doesn’t read back") }
            // PDFKit has every new and renamed entry; how it spells an old one is its own business.
            let shown = titles(in: new)
            guard shown.count == entries.count || titles(in: old).count != (try? before.outline().count),
                  Set(entries.filter(\.isRenamed).map(\.title)).isSubset(of: shown) else {
                throw .checkFailed("PDFKit reads the outline differently")
            }
        }
        // 4. qpdf, if it's installed, finds nothing the original didn't have.
        if let qpdf = ["/opt/homebrew/bin/qpdf", "/usr/local/bin/qpdf"].first(where: FileManager.default.isExecutableFile) {
            // The original's result is known if Trouvé saved this version itself.
            let fingerprint = Fingerprint(url)
            let known = qpdfResults.withLock { $0[url.path] }
            // nil: qpdf took too long (or hung), so it can't tell; the checks above stand.
            let was = known?.fingerprint == fingerprint ? known!.result : qpdfCheck(qpdf, url)
            if let was, let now = qpdfCheck(qpdf, copy) {
                qpdfResults.withLock { $0[url.path] = (Fingerprint(copy), now) }
                // qpdf --check: 0 is fine, 3 warnings, 2 errors.
                let rank: [Int32: Int] = [0: 0, 3: 1, 2: 2]
                guard (rank[now] ?? 3) <= (rank[was] ?? 3) else { throw .checkFailed("qpdf --check found a problem") }
            }
        }
    }

    /// In the new version, every object of the old one is where it was, except those the
    /// change rewrote (the page, or the annotation whose text changed), and every page is
    /// still a page. (Catches new objects that took an existing object's number.)
    static func checkUnchanged(before: PDFStructure, after: PDFStructure, edit: PDFEdit) throws(Problem) {
        var rewritten: Set<Int> = []
        if let index = edit.page, let page = before.pages[safe: index] { rewritten.insert(page.number) }
        switch edit {
        case .setPageLabels, .setOutline: if let catalog = before.trailer["Root"]?.reference { rewritten.insert(catalog.0) }
        default: break
        }
        if case .setText = edit, let index = edit.page, let marks = try? before.annotations(onPage: index) {
            rewritten.formUnion(marks.map(\.number))
        }
        for (number, entry) in before.entries where after.entries[number] != entry && !rewritten.contains(number) {
            throw .checkFailed("object \(number) was replaced")
        }
        guard after.pages.map(\.number) == before.pages.map(\.number) else { throw .checkFailed("the pages changed") }
        for index in after.pages.indices {
            guard case .dictionary(let page)? = try? after.object(after.pages[index].number, after.pages[index].generation),
                  page["Type"]?.name ?? "Page" == "Page" else {
                throw .checkFailed("page \(index + 1) isn’t a page any more")
            }
        }
    }

    /// The titles of a PDF's outline in reading order, as PDFKit has them.
    static func titles(in document: PDFDocument) -> [String] {
        func walk(_ outline: PDFOutline) -> [String] {
            (0..<outline.numberOfChildren).compactMap(outline.child(at:)).flatMap { [$0.label ?? ""] + walk($0) }
        }
        return document.outlineRoot.map(walk) ?? []
    }

    private static func matches(_ annotation: PDFAnnotation, _ mark: PDFMarkID) -> Bool {
        guard annotation.type == mark.subtype else { return false }
        if let name = mark.uniqueName { return (annotation.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/NM")) as? String) == name }
        return close(annotation.bounds, mark.rect)
    }

    /// qpdf's verdict on the last version of each file saved (keyed by path), so the next save
    /// needn't check the unchanged file again.
    private static let qpdfResults = OSAllocatedUnfairLock(initialState: [String: (fingerprint: Fingerprint, result: Int32)]())

    /// How long qpdf may take over one file before it's stopped.
    static let qpdfTimeout: TimeInterval = 30

    private static func qpdfCheck(_ tool: String, _ file: URL) -> Int32? {
        run(tool, ["--check", file.path], timeout: qpdfTimeout)
    }

    /// Runs a tool and returns its exit status; 2 if it can't be started; nil if it was still
    /// running after `timeout` seconds (it's stopped then).
    static func run(_ tool: String, _ arguments: [String], timeout: TimeInterval) -> Int32? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        guard (try? process.run()) != nil else { return 2 }
        guard finished.wait(timeout: .now() + timeout) == .success else {
            process.terminate()
            if finished.wait(timeout: .now() + 2) == .timedOut { kill(process.processIdentifier, SIGKILL) }
            return nil
        }
        return process.terminationStatus
    }

    // MARK: Replacing the file

    /// Swaps the copy in, unless the file is no longer as it was (`before`): then returns false
    /// and leaves the file alone.
    private static func replace(_ url: URL, with copy: URL, ifStill before: Fingerprint) throws(Problem) -> Bool {
        let attributes = PDFBackups.extendedAttributes(of: url)
        let created = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate
        let owner = try? FileManager.default.attributesOfItem(atPath: url.path)
        var failure: Error?
        var unchanged = true
        var coordinationError: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { target in
            guard Fingerprint(target) == before else { unchanged = false; return }
            do { _ = try FileManager.default.replaceItemAt(target, withItemAt: copy) } catch { failure = error }
        }
        if let error = failure ?? coordinationError { throw .io(error.localizedDescription) }
        guard unchanged else { return false }
        // replaceItemAt keeps most of this; put back anything it didn't.
        for (name, value) in attributes where PDFBackups.extendedAttribute(name, of: url) != value {
            PDFBackups.setExtendedAttribute(name, value, of: url)
        }
        if let created {
            var values = URLResourceValues()
            values.creationDate = created
            var target = url
            try? target.setResourceValues(values)
        }
        // Who may read and write it, and its group (if this user may give it that group).
        if let owner {
            var restored: [FileAttributeKey: Any] = [:]
            if let permissions = owner[.posixPermissions] { restored[.posixPermissions] = permissions }
            try? FileManager.default.setAttributes(restored, ofItemAtPath: url.path)
            if let group = owner[.groupOwnerAccountID] {
                try? FileManager.default.setAttributes([.groupOwnerAccountID: group], ofItemAtPath: url.path)
            }
        }
        return true
    }

    // MARK: Helpers

    /// What a file was: its size, modification date and last 64 KB (enough to see another save).
    ///
    /// Size and date come from `stat`, not `URL.resourceValues`: those are cached on the URL,
    /// so a URL kept around (the preview's) went on giving the size and date from before a save.
    /// Trouvé then took its own save for another app's, and opened the PDF again (a blink).
    public struct Fingerprint: Equatable, Sendable {
        let size: Int
        let modified: Date?
        let tail: Data

        public init(_ url: URL) {
            var info = stat()
            if stat(url.path, &info) == 0 {
                size = Int(info.st_size)
                modified = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)
                                    + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000)
            } else {
                size = -1
                modified = nil
            }
            var tail = Data()
            if let handle = try? FileHandle(forReadingFrom: url) {
                let end = (try? handle.seekToEnd()) ?? 0
                try? handle.seek(toOffset: end > 65_536 ? end - 65_536 : 0)
                tail = Data(SHA256.hash(data: (try? handle.readToEnd()) ?? Data()))
                try? handle.close()
            }
            self.tail = tail
        }
    }

    static func rect(_ value: PDFValue?) -> CGRect? {
        guard let numbers = value?.array?.compactMap(\.double), numbers.count == 4 else { return nil }
        return CGRect(x: min(numbers[0], numbers[2]), y: min(numbers[1], numbers[3]),
                      width: abs(numbers[2] - numbers[0]), height: abs(numbers[3] - numbers[1]))
    }

    static func close(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 1 && abs(a.minY - b.minY) < 1 && abs(a.maxX - b.maxX) < 1 && abs(a.maxY - b.maxY) < 1
    }

    private static func box(_ rect: CGRect) -> PDFValue {
        .array([rect.minX, rect.minY, rect.maxX, rect.maxY].map { .real($0) })
    }

    private static func fmt(_ value: CGFloat) -> String {
        if case .number(let text) = PDFValue.real(value) { return text }
        return "0"
    }

    private static func dateString() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "'D:'yyyyMMddHHmmss'Z'"
        return formatter.string(from: Date())
    }

    /// Runs of consecutive numbers: [3, 4, 5, 9] is (3, 3), (9, 1).
    private static func runs(_ numbers: [Int]) -> [(start: Int, count: Int)] {
        var result: [(start: Int, count: Int)] = []
        for number in numbers {
            if let last = result.last, last.start + last.count == number {
                result[result.count - 1].count += 1
            } else {
                result.append((number, 1))
            }
        }
        return result
    }
}

/// Copies of PDFs as they were before Trouvé first changed them, kept for 30 days.
public struct PDFBackups: Sendable {
    public let folder: URL
    static let days = 30

    public init(folder: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Trouve/Backups", isDirectory: true)) {
        self.folder = folder
    }

    private var listURL: URL { folder.appendingPathComponent("backups.json") }

    private struct Copy: Codable {
        let name: String
        let made: Date
    }

    /// Held while the list is read, changed and written, so two saves at once (from two
    /// windows) don't each write their own version and lose the other's copy.
    private static let listLock = NSLock()

    /// Deletes copies more than 30 days old. Called at launch, so they go even when nothing
    /// is being highlighted; saving does it too. Slow-ish (it touches the disk): not on the main thread.
    public func prune(now: Date = Date()) {
        Self.listLock.lock()
        defer { Self.listLock.unlock() }
        var list = readList()
        guard dropOld(from: &list, now: now) else { return }
        writeList(list)
    }

    /// Keeps a copy of the file unless there's one from the last 30 days. Old copies go.
    func keep(_ url: URL) throws(PDFUpdate.Problem) {
        Self.listLock.lock()
        defer { Self.listLock.unlock() }
        var list = readList()
        dropOld(from: &list, now: Date())
        if list[url.path] == nil {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
            let name = "\(formatter.string(from: Date())) \(url.lastPathComponent)"
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: url, to: folder.appendingPathComponent(name))
            } catch {
                throw .io("a backup copy couldn’t be made")
            }
            list[url.path] = Copy(name: name, made: Date())
        }
        writeList(list)
    }

    /// Which original each copy is of (by path).
    private func readList() -> [String: Copy] {
        (try? JSONDecoder().decode([String: Copy].self, from: Data(contentsOf: listURL))) ?? [:]
    }

    private func writeList(_ list: [String: Copy]) {
        try? JSONEncoder().encode(list).write(to: listURL, options: .atomic)
    }

    /// Forgets (and deletes) copies more than 30 days old, by when the copy was made (not by
    /// the copy's creation date: a copy keeps the original's), and copies already gone.
    /// Returns whether anything was dropped.
    @discardableResult
    private func dropOld(from list: inout [String: Copy], now: Date) -> Bool {
        let cutoff = now.addingTimeInterval(-Double(Self.days) * 86_400)
        var dropped = false
        for (path, copy) in list {
            let copyURL = folder.appendingPathComponent(copy.name)
            if copy.made < cutoff || !FileManager.default.fileExists(atPath: copyURL.path) {
                try? FileManager.default.removeItem(at: copyURL)
                list[path] = nil
                dropped = true
            }
        }
        return dropped
    }

    // MARK: Extended attributes (tags, Finder comment, where it was downloaded from…)

    static func extendedAttributes(of url: URL) -> [String: Data] {
        url.withUnsafeFileSystemRepresentation { path -> [String: Data] in
            guard let path else { return [:] }
            let size = listxattr(path, nil, 0, XATTR_NOFOLLOW)
            guard size > 0 else { return [:] }
            var names = [CChar](repeating: 0, count: size)
            guard listxattr(path, &names, size, XATTR_NOFOLLOW) == size else { return [:] }
            var result: [String: Data] = [:]
            for name in names.split(separator: 0).map({ String(decoding: $0.map(UInt8.init(bitPattern:)), as: UTF8.self) }) {
                result[name] = extendedAttribute(name, of: url)
            }
            return result
        }
    }

    static func extendedAttribute(_ name: String, of url: URL) -> Data? {
        url.withUnsafeFileSystemRepresentation { path -> Data? in
            guard let path else { return nil }
            let size = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
            guard size >= 0 else { return nil }
            var data = Data(count: size)
            let read = data.withUnsafeMutableBytes { getxattr(path, name, $0.baseAddress, size, 0, XATTR_NOFOLLOW) }
            return read == size ? data : nil
        }
    }

    static func setExtendedAttribute(_ name: String, _ value: Data, of url: URL) {
        url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return }
            _ = value.withUnsafeBytes { setxattr(path, name, $0.baseAddress, value.count, 0, XATTR_NOFOLLOW) }
        }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
