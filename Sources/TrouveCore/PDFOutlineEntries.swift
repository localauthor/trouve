import Foundation

/// One entry of a PDF's outline (its table of contents), in reading order; `level` says how
/// deep it is (0 is the top).
public struct OutlineEntry: Sendable {
    public var title: String
    /// The page it goes to (0 is the PDF's first page); nil if it goes nowhere in this PDF
    /// (a web link, say).
    public var page: Int?
    public var level: Int
    /// The entry as it is in the file: what isn't changed is written back as it was.
    var original: Original?

    struct Original: Sendable {
        var title: String
        var page: Int?
        var dictionary: PDFDictionary
        /// The place on the page, as PDF writes it ("/XYZ 72 640 0").
        var place: [PDFValue]
        var isOpen: Bool
    }

    public init(title: String, page: Int?, level: Int = 0) {
        self.title = title
        self.page = page
        self.level = level
    }

    /// New, or with another title than in the file.
    var isRenamed: Bool { original?.title != title }

    // MARK: Changing the depth

    /// The entries' levels once the one at `index`, with those under it, is moved in (1) or
    /// out (-1); nil if it can't go there.
    public static func levels(_ levels: [Int], moving index: Int, by step: Int) -> [Int]? {
        let level = levels[index] + step
        guard level >= 0, level <= (index > 0 ? levels[index - 1] + 1 : 0) else { return nil }
        var result = levels
        for each in index..<end(of: index, in: levels) { result[each] += step }
        return result
    }

    /// The levels of the entries left once the one at `index` is removed: those under it move out.
    public static func levels(_ levels: [Int], removing index: Int) -> [Int] {
        var result = levels
        for each in index..<end(of: index, in: levels) { result[each] -= 1 }
        result.remove(at: index)
        return result
    }

    /// Past the last entry under the one at `index`.
    private static func end(of index: Int, in levels: [Int]) -> Int {
        levels[(index + 1)...].firstIndex { $0 <= levels[index] } ?? levels.endIndex
    }
}

extension OutlineEntry: Equatable {
    /// What a reader sees: the title, the page and the depth.
    public static func == (a: OutlineEntry, b: OutlineEntry) -> Bool {
        a.title == b.title && a.page == b.page && a.level == b.level
    }
}

/// An outline entry with the pages it covers.
public struct PDFChapter: Equatable, Sendable {
    public var title: String
    public var level: Int
    public var pages: Range<Int>
}

// MARK: Reading

extension PDFStructure {
    /// More entries than any book has: a damaged outline could go on without end.
    private static let mostEntries = 20_000

    /// The PDF's outline; empty if it has none.
    public func outline() throws -> [OutlineEntry] {
        guard let root = try resolve(trailer["Root"])?.dictionary,
              let outlines = try resolve(root["Outlines"])?.dictionary else { return [] }
        let destinations = try Destinations(self)
        var entries: [OutlineEntry] = []
        var visited = Set<Int>()
        func walk(_ first: PDFValue?, level: Int) throws {
            var next = first
            while let value = next, value != .null {
                guard let (number, generation) = value.reference, visited.insert(number).inserted,
                      visited.count <= Self.mostEntries, level < 50,
                      let item = try object(number, generation).dictionary else {
                    throw Refusal.damaged("the outline can't be read")
                }
                let title = try resolve(item["Title"])?.text ?? ""
                let target = try destinations.target(of: item)
                var entry = OutlineEntry(title: title, page: target?.page, level: level)
                entry.original = .init(title: title, page: target?.page, dictionary: item, place: target?.place ?? [],
                                       isOpen: (try resolve(item["Count"])?.int ?? 0) > 0)
                entries.append(entry)
                try walk(item["First"], level: level + 1)
                next = item["Next"]
            }
        }
        try walk(outlines["First"], level: 0)
        return entries
    }

    /// The outline's entries that go to a page, with the pages each one covers: up to the next
    /// entry that's no deeper. If that one starts low on its page, the page is in both.
    public func chapters() throws -> [PDFChapter] {
        let entries = try outline()
        return try entries.enumerated().compactMap { index, entry in
            guard let page = entry.page else { return nil }
            let next = entries[(index + 1)...].first { $0.level <= entry.level && ($0.page ?? -1) >= page }
            var end = pageCount
            if let next, let start = next.page {
                end = try startsLow(next) ? start + 1 : start
            }
            return PDFChapter(title: entry.title, level: entry.level, pages: page..<max(end, page + 1))
        }
    }

    /// Whether an entry's place is well below the top of its page, with something else above it.
    private func startsLow(_ entry: OutlineEntry) throws -> Bool {
        guard let page = entry.page, let place = entry.original?.place else { return false }
        let top: Double? = switch place.first?.name {
        case "XYZ": place[safe: 2]?.double
        case "FitH", "FitBH": place[safe: 1]?.double
        default: nil
        }
        // On a page that's shown turned, this isn't the distance from the top.
        guard let top, try inherited("Rotate", onPage: page)?.int ?? 0 == 0, let box = try visibleBox(ofPage: page) else { return false }
        return top < box.minY + box.height * 2 / 3
    }

    /// A page's own value for `key`, or the one it gets from the page tree above it.
    func inherited(_ key: String, onPage index: Int) throws -> PDFValue? {
        var node = try page(index)
        for _ in 0..<64 {
            if let value = try resolve(node[key]), value != .null { return value }
            guard let parent = try resolve(node["Parent"])?.dictionary else { return nil }
            node = parent
        }
        return nil
    }

    /// The part of a page that shows.
    func visibleBox(ofPage index: Int) throws -> CGRect? {
        guard let value = try inherited("CropBox", onPage: index) ?? inherited("MediaBox", onPage: index),
              let numbers = try value.array?.compactMap({ try resolve($0)?.double }), numbers.count == 4 else { return nil }
        return CGRect(x: min(numbers[0], numbers[2]), y: min(numbers[1], numbers[3]),
                      width: abs(numbers[2] - numbers[0]), height: abs(numbers[3] - numbers[1]))
    }

    /// The top of a page as shown, as a place to go to without changing the zoom.
    func topPlace(ofPage index: Int) throws -> [PDFValue] {
        guard let box = try visibleBox(ofPage: index) else { return [.name("XYZ"), .null, .null, .null] }
        let turned = (((try inherited("Rotate", onPage: index)?.int ?? 0) % 360) + 360) % 360
        let (x, y) = switch turned {
        case 90: (box.minX, box.minY)
        case 180: (box.maxX, box.minY)
        case 270: (box.maxX, box.maxY)
        default: (box.minX, box.maxY)
        }
        return [.name("XYZ"), .real(x), .real(y), .null]
    }
}

/// Where outline entries and links go: a page and a place on it, given directly or by a name
/// that's listed elsewhere in the file.
struct Destinations {
    private let structure: PDFStructure
    private let pageIndex: [Int: Int]
    private var named: [String: PDFValue] = [:]

    init(_ structure: PDFStructure) throws {
        self.structure = structure
        pageIndex = Dictionary(structure.pages.enumerated().map { ($1.number, $0) }, uniquingKeysWith: { first, _ in first })
        guard let root = try structure.resolve(structure.trailer["Root"])?.dictionary else { return }
        // The old way, a dictionary; and the newer one, a tree of names.
        if let old = try structure.resolve(root["Dests"])?.dictionary {
            for key in old.keys { named[Self.key(Array(key.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) }))] = old[key] }
        }
        guard let names = try structure.resolve(root["Names"])?.dictionary, let tree = names["Dests"] else { return }
        var pending = [tree]
        var visited = 0
        while let node = pending.popLast() {
            visited += 1
            guard visited < 100_000 else { throw PDFStructure.Refusal.damaged("the named places can't be read") }
            guard let dictionary = try structure.resolve(node)?.dictionary else { continue }
            pending += try structure.resolve(dictionary["Kids"])?.array ?? []
            let pairs = try structure.resolve(dictionary["Names"])?.array ?? []
            for index in stride(from: 0, to: pairs.count - 1, by: 2) {
                if case .string(let name)? = try structure.resolve(pairs[index]) { named[Self.key(name)] = pairs[index + 1] }
            }
        }
    }

    private static func key(_ bytes: [UInt8]) -> String { String(bytes.map { Character(Unicode.Scalar($0)) }) }

    /// Whether an outline entry or a link goes somewhere in this PDF (rather than to the web).
    func isInternal(_ item: PDFDictionary) throws -> Bool {
        if item["Dest"] != nil { return true }
        return try structure.resolve(structure.resolve(item["A"])?.dictionary?["S"])?.name == "GoTo"
    }

    /// The page and place an outline entry or a link goes to; nil if it isn't in this PDF.
    func target(of item: PDFDictionary) throws -> (page: Int, place: [PDFValue])? {
        var value = item["Dest"]
        if value == nil, try isInternal(item) { value = try structure.resolve(item["A"])?.dictionary?["D"] }
        for _ in 0..<5 {   // a name can stand for a dictionary that has the place
            switch try structure.resolve(value) {
            case .array(let parts)?:
                guard let first = parts.first else { return nil }
                // Some writers give the page's number instead of the page.
                let page = first.reference.flatMap { pageIndex[$0.0] } ?? first.int
                guard let page, page >= 0, page < structure.pageCount else { return nil }
                return (page, try parts.dropFirst().map { try structure.resolve($0) ?? .null })
            case .string(let name)?: value = named[Self.key(name)]
            case .name(let name)?: value = named[Self.key(name.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) })]
            case .dictionary(let dictionary)?: value = dictionary["D"]
            default: return nil
            }
        }
        return nil
    }
}

// MARK: Writing

extension OutlineEntry {
    /// The first entry is at the top, and none is more than one level below the one before it.
    static func areNested(_ entries: [OutlineEntry]) -> Bool {
        var deepest = 0
        for entry in entries {
            guard (0...deepest).contains(entry.level) else { return false }
            deepest = entry.level + 1
        }
        return true
    }

    /// The objects of a new outline, numbered from `first` (the outline itself, then its entries).
    /// `page` gives a page's reference, `top` the place for an entry that's new or moved.
    static func objects(_ entries: [OutlineEntry], first: Int, page: (Int) -> PDFValue,
                        top: (Int) throws -> [PDFValue]) rethrows -> [(number: Int, generation: Int, value: PDFValue)] {
        // Each entry's children, and the top entries under -1.
        var children: [Int: [Int]] = [:]
        var parents: [Int] = []
        var above: [Int] = []
        for (index, entry) in entries.enumerated() {
            above.removeLast(above.count - min(entry.level, above.count))
            let parent = above.last ?? -1
            parents.append(parent)
            children[parent, default: []].append(index)
            above.append(index)
        }
        // How many entries show under each one once it's open. Children come after their parents.
        var shown: [Int: Int] = [:]
        for index in entries.indices.reversed() {
            let own = entries[index].original?.isOpen == true ? shown[index] ?? 0 : 0
            shown[parents[index], default: 0] += 1 + own
        }
        func reference(_ index: Int) -> PDFValue { .reference(first + 1 + index, 0) }
        func link(_ dictionary: inout PDFDictionary, to parent: Int) {
            guard let list = children[parent] else { return }
            dictionary["First"] = reference(list[0])
            dictionary["Last"] = reference(list[list.count - 1])
        }

        var root = PDFDictionary([("Type", .name("Outlines"))])
        link(&root, to: -1)
        root["Count"] = .int(shown[-1] ?? 0)
        var objects: [(number: Int, generation: Int, value: PDFValue)] = [(first, 0, .dictionary(root))]
        var previous: [Int: Int] = [:]
        for list in children.values { for (a, b) in zip(list, list.dropFirst()) { previous[b] = a } }
        var next: [Int: Int] = [:]
        for (after, before) in previous { next[before] = after }

        for (index, entry) in entries.enumerated() {
            var dictionary = entry.original?.dictionary ?? PDFDictionary()
            for key in ["First", "Last", "Prev", "Next", "Count"] { dictionary[key] = nil }
            if entry.original?.title != entry.title { dictionary["Title"] = .text(entry.title) }
            if let target = entry.page, entry.original?.page != target {
                dictionary["A"] = nil
                dictionary["Dest"] = .array([page(target)] + (try top(target)))
            }
            dictionary["Parent"] = parents[index] < 0 ? .reference(first, 0) : reference(parents[index])
            if let before = previous[index] { dictionary["Prev"] = reference(before) }
            if let after = next[index] { dictionary["Next"] = reference(after) }
            link(&dictionary, to: index)
            if let count = shown[index] { dictionary["Count"] = .int(entry.original?.isOpen == true ? count : -count) }
            objects.append((first + 1 + index, 0, .dictionary(dictionary)))
        }
        return objects
    }
}
