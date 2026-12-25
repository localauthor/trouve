import Foundation

/// A PDF file's structure, read only as far as appending to it needs: where each object is
/// (classic xref tables, xref streams, object streams), the trailer, and the pages.
///
/// Anything unusual is refused (`Refusal`) rather than guessed at: Trouvé only changes a PDF
/// it understands completely.
public final class PDFStructure {
    public enum Refusal: Error, Equatable {
        case encrypted
        /// No "startxref", an xref that doesn't parse, objects that aren't where it says…
        case damaged(String)
        /// Something valid that this reader doesn't handle (an unknown stream filter…).
        case unsupported(String)
    }

    enum Entry: Equatable {
        case offset(Int, generation: Int)
        case compressed(inStream: Int, index: Int)
    }

    let bytes: [UInt8]
    /// Where each object is (the newest version).
    private(set) var entries: [Int: Entry] = [:]
    /// The newest trailer: for an xref stream, its dictionary.
    private(set) var trailer = PDFDictionary()
    /// Where the newest xref section starts ("startxref").
    private(set) var startxref = 0
    /// Whether the newest section is an xref stream (otherwise a classic table).
    private(set) var newestIsStream = false
    /// The pages in order: their object numbers and generations.
    private(set) var pages: [(number: Int, generation: Int)] = []

    private var objectStreams: [Int: (first: Int, offsets: [Int: Int], data: [UInt8])] = [:]
    private var cache: [Int: PDFValue] = [:]
    /// The objects being read, each needed by the one before (a stream's /Length can be an object
    /// of its own). In a damaged file one can need itself.
    private var beingRead: Set<Int> = []

    public init(bytes: [UInt8]) throws(Refusal) {
        self.bytes = bytes
        do {
            try readXrefChain()
            if trailer["Encrypt"] != nil { throw Refusal.encrypted }
            try readPages()
        } catch let refusal as Refusal {
            throw refusal
        } catch {
            throw Refusal.damaged("\(error)")
        }
    }

    /// The `Size` of the newest trailer. (Some writers get it wrong: see `firstFree`.)
    public var pageCount: Int { pages.count }

    public var size: Int { trailer["Size"]?.int ?? 0 }

    /// The first object number free for new objects: the trailer's `Size`, or past the highest
    /// object in any xref section if a writer wrote too small a `Size` (new objects would
    /// otherwise take the place of existing ones).
    public var firstFree: Int { max(size, (entries.keys.max() ?? 0) + 1) }

    /// Whether the PDF is digitally signed or certified. Appending to it is allowed by the
    /// standard, but readers then report the document as changed since it was signed.
    /// Looks for a certification or usage-rights signature (/Perms), the form's "signatures
    /// exist" flag, and any signature field with a value.
    public var isSigned: Bool {
        guard let root = (try? resolve(trailer["Root"]))?.dictionary else { return false }
        if root["Perms"] != nil { return true }
        guard let form = (try? resolve(root["AcroForm"]))?.dictionary else { return false }
        if let flags = (try? resolve(form["SigFlags"]))?.int, flags & 1 != 0 { return true }
        var pending = (try? resolve(form["Fields"]))?.array ?? []
        var visited = 0
        while let field = pending.popLast(), visited < 10_000 {
            visited += 1
            guard let dictionary = (try? resolve(field))?.dictionary else { continue }
            if (try? resolve(dictionary["FT"]))?.name == "Sig", dictionary["V"] != nil { return true }
            pending += (try? resolve(dictionary["Kids"]))?.array ?? []
        }
        return false
    }

    // MARK: Cross-reference sections

    private func readXrefChain() throws {
        let tail = bytes.suffix(2048)
        guard let marker = Self.lastRange(of: Array("startxref".utf8), in: Array(tail)) else { throw Refusal.damaged("no startxref") }
        var parser = PDFParser(bytes, at: bytes.count - tail.count + marker + 9)
        guard let start = parser.readInteger(), start > 0, start < bytes.count else { throw Refusal.damaged("bad startxref") }
        startxref = start
        var next: Int? = start
        var seen = Set<Int>()
        var first = true
        while let offset = next {
            guard offset > 0, offset < bytes.count, seen.insert(offset).inserted, seen.count < 10_000 else {
                throw Refusal.damaged("xref chain loops or points outside the file")
            }
            var parser = PDFParser(bytes, at: offset)
            parser.skipWhitespace()
            let section: PDFDictionary
            if parser.peekToken() == "xref" {
                section = try readClassic(at: parser.position)
                if first { newestIsStream = false }
                // A hybrid file: objects in object streams are listed in a stream as well.
                if let stream = section["XRefStm"]?.int { _ = try readStream(at: stream) }
            } else {
                section = try readStream(at: offset)
                if first { newestIsStream = true }
            }
            if first { trailer = section; first = false }
            next = section["Prev"]?.int
        }
        guard trailer["Root"]?.reference != nil, size > 0 else { throw Refusal.damaged("no /Root or /Size in the trailer") }
    }

    /// A classic table: "xref", subsections of 20-byte lines, then "trailer << … >>".
    private func readClassic(at offset: Int) throws -> PDFDictionary {
        var parser = PDFParser(bytes, at: offset)
        try parser.expect("xref")
        while true {
            parser.skipWhitespace()
            if parser.peekToken() == "trailer" { break }
            guard let start = parser.readInteger(), let count = parser.readInteger() else { throw Refusal.damaged("bad xref subsection") }
            for number in start..<(start + count) {
                guard let position = parser.readInteger(), let generation = parser.readInteger() else { throw Refusal.damaged("bad xref line") }
                parser.skipWhitespace()
                let kind = parser.readToken()
                guard kind == "n" || kind == "f" else { throw Refusal.damaged("bad xref line") }
                // Newer sections come first, so an object already known keeps its newer place.
                // (Free entries are skipped: a hybrid file marks objects in streams free here.)
                if kind == "n", entries[number] == nil, number > 0 { entries[number] = .offset(position, generation: generation) }
            }
        }
        try parser.expect("trailer")
        parser.skipWhitespace()
        guard parser.current == UInt8(ascii: "<") else { throw Refusal.damaged("bad trailer") }
        return try parser.parseDictionary()
    }

    /// An xref stream ("n 0 obj << /Type /XRef … >> stream …").
    private func readStream(at offset: Int) throws -> PDFDictionary {
        guard case .stream(let dictionary, let raw) = try indirectObject(at: offset).value,
              dictionary["Type"]?.name == "XRef",
              let widths = dictionary["W"]?.array?.compactMap(\.int), widths.count == 3,
              widths.allSatisfy((0...8).contains), let size = dictionary["Size"]?.int else { throw Refusal.damaged("bad xref stream") }
        let data = try decode(dictionary, raw)
        let index = dictionary["Index"]?.array?.compactMap(\.int) ?? [0, size]
        guard index.count % 2 == 0, index.allSatisfy({ $0 >= 0 }) else { throw Refusal.damaged("bad xref stream index") }
        let rowLength = widths.reduce(0, +)
        guard rowLength > 0 else { throw Refusal.damaged("bad xref stream widths") }
        var row = 0
        for pair in stride(from: 0, to: index.count, by: 2) {
            for number in index[pair]..<(index[pair] + index[pair + 1]) {
                let start = row * rowLength
                guard start + rowLength <= data.count else { throw Refusal.damaged("xref stream too short") }
                var fields: [Int] = []
                var at = start
                for width in widths {
                    fields.append(data[at..<(at + width)].reduce(0) { $0 << 8 | Int($1) })
                    at += width
                }
                let kind = widths[0] == 0 ? 1 : fields[0]
                if entries[number] == nil, number > 0 {
                    if kind == 1 { entries[number] = .offset(fields[1], generation: fields[2]) }
                    if kind == 2 { entries[number] = .compressed(inStream: fields[1], index: fields[2]) }
                }
                row += 1
            }
        }
        return dictionary
    }

    // MARK: Objects

    /// The object called `number`. Its generation must match what the xref says.
    public func object(_ number: Int, _ generation: Int = 0) throws -> PDFValue {
        if let cached = cache[number] { return cached }
        guard beingRead.count < 20, beingRead.insert(number).inserted else { throw Refusal.damaged("object \(number) needs itself") }
        defer { beingRead.remove(number) }
        let value: PDFValue
        switch entries[number] {
        case .offset(let offset, let expected)?:
            guard expected == generation else { throw Refusal.damaged("object \(number) has generation \(expected), not \(generation)") }
            let found = try indirectObject(at: offset)
            guard found.number == number, found.generation == generation else { throw Refusal.damaged("object \(number) isn't where the xref says") }
            value = found.value
        case .compressed(let stream, let index)?:
            value = try compressedObject(number, in: stream, index: index)
        case nil:
            value = .null   // a missing object is null, as the standard says
        }
        cache[number] = value
        return value
    }

    /// A value, or the object it refers to.
    public func resolve(_ value: PDFValue?) throws -> PDFValue? {
        guard let value else { return nil }
        if case .reference(let number, let generation) = value { return try object(number, generation) }
        return value
    }

    /// "n g obj value endobj" at `offset`, with the stream's bytes if it's a stream.
    func indirectObject(at offset: Int) throws -> (number: Int, generation: Int, value: PDFValue) {
        var parser = PDFParser(bytes, at: offset)
        guard let number = parser.readInteger(), let generation = parser.readInteger() else { throw Refusal.damaged("no object at \(offset)") }
        try parser.expect("obj")
        let value = try parser.parseValue()
        parser.skipWhitespace()
        guard parser.peekToken() == "stream", case .dictionary(let dictionary) = value else { return (number, generation, value) }
        parser.position += 6
        // The data starts after the end of the line ("\r\n" or "\n").
        if parser.current == 13 { parser.position += 1 }
        if parser.current == 10 { parser.position += 1 }
        let start = parser.position
        guard let length = try resolve(dictionary["Length"])?.int, length >= 0, start + length <= bytes.count else {
            throw Refusal.damaged("stream \(number) has no usable /Length")
        }
        var after = PDFParser(bytes, at: start + length)
        after.skipWhitespace()
        guard after.peekToken() == "endstream" else { throw Refusal.damaged("stream \(number) isn't as long as its /Length") }
        return (number, generation, .stream(dictionary, Array(bytes[start..<(start + length)])))
    }

    private func compressedObject(_ number: Int, in streamNumber: Int, index: Int) throws -> PDFValue {
        if objectStreams[streamNumber] == nil {
            guard case .stream(let dictionary, let raw)? = try resolve(.reference(streamNumber, 0)),
                  dictionary["Type"]?.name == "ObjStm",
                  let count = dictionary["N"]?.int, count >= 0, let first = dictionary["First"]?.int else {
                throw Refusal.damaged("object stream \(streamNumber) is missing or bad")
            }
            let data = try decode(dictionary, raw)
            var parser = PDFParser(data)
            var offsets: [Int: Int] = [:]
            for _ in 0..<count {
                guard let object = parser.readInteger(), let offset = parser.readInteger() else { throw Refusal.damaged("bad object stream \(streamNumber)") }
                offsets[object] = offset
            }
            objectStreams[streamNumber] = (first, offsets, data)
        }
        guard let stream = objectStreams[streamNumber], let offset = stream.offsets[number] else {
            throw Refusal.damaged("object \(number) isn't in object stream \(streamNumber)")
        }
        var parser = PDFParser(stream.data, at: stream.first + offset)
        return try parser.parseValue()
    }

    /// A stream's data, decoded. Only what xref and object streams use: Flate, with or
    /// without a PNG predictor, or no filter.
    func decode(_ dictionary: PDFDictionary, _ raw: [UInt8]) throws -> [UInt8] {
        let filters = try resolve(dictionary["Filter"]).map { $0.array ?? [$0] } ?? []
        guard filters.count <= 1 else { throw Refusal.unsupported("several filters") }
        guard let filter = filters.first else { return raw }
        guard filter.name == "FlateDecode" else { throw Refusal.unsupported("filter \(filter)") }
        guard let inflated = Self.inflate(raw) else { throw Refusal.damaged("a stream doesn't decompress") }
        let parameters = try resolve(dictionary["DecodeParms"])?.dictionary
        let predictor = parameters?["Predictor"]?.int ?? 1
        if predictor == 1 { return inflated }
        guard predictor >= 10 else { throw Refusal.unsupported("TIFF predictor") }
        let columns = parameters?["Columns"]?.int ?? 1
        return try Self.unpredictPNG(inflated, columns: columns)
    }

    /// Undoes PNG row filters (each row starts with its filter type).
    static func unpredictPNG(_ data: [UInt8], columns: Int) throws -> [UInt8] {
        let width = columns + 1
        guard columns > 0, columns < data.count, data.count % width == 0 else { throw Refusal.damaged("predictor rows don't fit") }
        var out: [UInt8] = []
        out.reserveCapacity(data.count / width * columns)
        var previous = [UInt8](repeating: 0, count: columns)
        for row in stride(from: 0, to: data.count, by: width) {
            let type = data[row]
            var line = Array(data[(row + 1)..<(row + width)])
            for i in 0..<columns {
                let left = i > 0 ? Int(line[i - 1]) : 0
                let up = Int(previous[i])
                let upLeft = i > 0 ? Int(previous[i - 1]) : 0
                let add: Int
                switch type {
                case 0: add = 0
                case 1: add = left
                case 2: add = up
                case 3: add = (left + up) / 2
                case 4:
                    let p = left + up - upLeft
                    let (pa, pb, pc) = (abs(p - left), abs(p - up), abs(p - upLeft))
                    add = pa <= pb && pa <= pc ? left : (pb <= pc ? up : upLeft)
                default: throw Refusal.damaged("unknown PNG filter \(type)")
                }
                line[i] = UInt8((Int(line[i]) + add) & 0xFF)
            }
            out += line
            previous = line
        }
        return out
    }

    /// zlib data (as PDF's Flate is) decompressed.
    static func inflate(_ data: [UInt8]) -> [UInt8]? {
        // Foundation's "zlib" is raw deflate: skip the 2-byte zlib header.
        guard data.count > 2, (Int(data[0]) << 8 | Int(data[1])) % 31 == 0, data[0] & 0x0F == 8 else { return nil }
        return (try? (Data(data.dropFirst(2)) as NSData).decompressed(using: .zlib)).map { [UInt8]($0 as Data) }
    }

    // MARK: Pages

    private func readPages() throws {
        guard let root = try resolve(trailer["Root"])?.dictionary, let tree = root["Pages"]?.reference else {
            throw Refusal.damaged("no page tree")
        }
        var visited = Set<Int>()
        func walk(_ number: Int, _ generation: Int, depth: Int) throws {
            guard depth < 64, visited.insert(number).inserted else { throw Refusal.damaged("the page tree loops") }
            guard let node = try object(number, generation).dictionary else { throw Refusal.damaged("page tree node \(number) isn't a dictionary") }
            if node["Type"]?.name == "Page" || (node["Kids"] == nil && node["Type"]?.name != "Pages") {
                pages.append((number, generation))
                return
            }
            guard let kids = try resolve(node["Kids"])?.array else { throw Refusal.damaged("page tree node \(number) has no kids") }
            for kid in kids {
                guard let (n, g) = kid.reference else { throw Refusal.damaged("a page isn't an indirect object") }
                try walk(n, g, depth: depth + 1)
            }
        }
        try walk(tree.0, tree.1, depth: 0)
    }

    /// The page's dictionary.
    public func page(_ index: Int) throws -> PDFDictionary {
        guard pages.indices.contains(index), let page = try object(pages[index].number, pages[index].generation).dictionary else {
            throw Refusal.damaged("no page \(index + 1)")
        }
        return page
    }

    /// The page's annotations, as references (a direct annotation can't be matched, so it's refused).
    public func annotations(onPage index: Int) throws -> [(number: Int, generation: Int)] {
        guard let annots = try resolve(try page(index)["Annots"]) else { return [] }
        if annots == .null { return [] }
        guard let list = annots.array else { throw Refusal.damaged("page \(index + 1)'s /Annots isn't an array") }
        return try list.map {
            guard let ref = $0.reference else { throw Refusal.unsupported("an annotation that isn't an indirect object") }
            return ref
        }
    }

    // MARK: Helpers

    static func lastRange(of needle: [UInt8], in haystack: [UInt8]) -> Int? {
        guard haystack.count >= needle.count else { return nil }
        for start in stride(from: haystack.count - needle.count, through: 0, by: -1)
        where haystack[start] == needle[0] && Array(haystack[start..<(start + needle.count)]) == needle {
            return start
        }
        return nil
    }
}
