import Foundation

/// A run of pages numbered the same way: the PDF's page labels are a list of these.
public struct PageLabelRange: Equatable, Sendable {
    public enum Style: String, CaseIterable, Sendable {
        case none = ""
        case decimal = "D"
        case romanLower = "r"
        case romanUpper = "R"
        case lettersLower = "a"
        case lettersUpper = "A"
    }

    /// The first page of the range (0 is the PDF's first page). The range lasts until the next one.
    public var start: Int
    public var style: Style
    public var prefix: String
    /// The number of the range's first page.
    public var firstNumber: Int

    public init(start: Int, style: Style = .decimal, prefix: String = "", firstNumber: Int = 1) {
        self.start = start
        self.style = style
        self.prefix = prefix
        self.firstNumber = firstNumber
    }

    /// The label of the page `offset` pages into the range.
    public func label(at offset: Int) -> String {
        let number = firstNumber + offset
        switch style {
        case .none: return prefix
        case .decimal: return prefix + String(number)
        case .romanLower: return prefix + Self.roman(number).lowercased()
        case .romanUpper: return prefix + Self.roman(number)
        case .lettersLower: return prefix + Self.letters(number).lowercased()
        case .lettersUpper: return prefix + Self.letters(number)
        }
    }

    /// The labels of a PDF's pages. `ranges` are in page order; a page before the first range
    /// gets its place in the PDF.
    public static func labels(_ ranges: [PageLabelRange], pageCount: Int) -> [String] {
        var result = (0..<max(pageCount, 0)).map { String($0 + 1) }
        for (index, range) in ranges.enumerated() {
            let end = min(index + 1 < ranges.count ? ranges[index + 1].start : pageCount, pageCount)
            guard range.start >= 0, range.start < end else { continue }
            for page in range.start..<end { result[page] = range.label(at: page - range.start) }
        }
        return result
    }

    private static func roman(_ number: Int) -> String {
        // Beyond this a book has no roman numerals, and the text would grow without end.
        guard number > 0, number < 5000 else { return String(number) }
        var rest = number
        var result = ""
        for (value, letters) in [(1000, "M"), (900, "CM"), (500, "D"), (400, "CD"), (100, "C"), (90, "XC"),
                                 (50, "L"), (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")] {
            while rest >= value {
                result += letters
                rest -= value
            }
        }
        return result
    }

    /// A to Z, then AA to ZZ, and so on, as the PDF standard has it.
    private static func letters(_ number: Int) -> String {
        guard number > 0, number <= 26 * 100 else { return String(number) }
        let letter = Character(Unicode.Scalar(UInt8(ascii: "A") + UInt8((number - 1) % 26)))
        return String(repeating: letter, count: (number - 1) / 26 + 1)
    }

    /// The catalog's /PageLabels entry for these ranges.
    static func tree(_ ranges: [PageLabelRange]) -> PDFValue {
        let numbers = ranges.flatMap { range -> [PDFValue] in
            var dictionary = PDFDictionary()
            if range.style != .none { dictionary["S"] = .name(range.style.rawValue) }
            if !range.prefix.isEmpty { dictionary["P"] = .text(range.prefix) }
            if range.style != .none && range.firstNumber != 1 { dictionary["St"] = .int(range.firstNumber) }
            return [.int(range.start), .dictionary(dictionary)]
        }
        return .dictionary(PDFDictionary([("Nums", .array(numbers))]))
    }
}

extension PDFStructure {
    /// The PDF's page label ranges, in page order; empty if it has none.
    public func pageLabelRanges() throws -> [PageLabelRange] {
        guard let root = try resolve(trailer["Root"])?.dictionary,
              let tree = try resolve(root["PageLabels"]), tree != .null else { return [] }
        var found: [Int: PageLabelRange] = [:]
        var visited = 0
        func walk(_ node: PDFValue, depth: Int) throws {
            visited += 1
            guard depth < 32, visited < 10_000, let dictionary = try resolve(node)?.dictionary else {
                throw Refusal.damaged("the page labels can't be read")
            }
            if let kids = try resolve(dictionary["Kids"])?.array {
                for kid in kids { try walk(kid, depth: depth + 1) }
            }
            guard let numbers = try resolve(dictionary["Nums"])?.array else { return }
            for index in stride(from: 0, to: numbers.count - 1, by: 2) {
                guard let start = try resolve(numbers[index])?.int, start >= 0,
                      let label = try resolve(numbers[index + 1])?.dictionary else {
                    throw Refusal.damaged("the page labels can't be read")
                }
                let style = try resolve(label["S"])?.name.flatMap(PageLabelRange.Style.init) ?? .none
                found[start] = PageLabelRange(start: start, style: style, prefix: try resolve(label["P"])?.text ?? "",
                                              firstNumber: try resolve(label["St"])?.int ?? 1)
            }
        }
        try walk(tree, depth: 0)
        return found.values.sorted { $0.start < $1.start }
    }
}
