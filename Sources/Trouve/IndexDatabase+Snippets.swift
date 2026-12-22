import SwiftUI   // for the highlight colour in search snippets
import TrouveCore

extension IndexDatabase {
    /// A short excerpt around the first place each file's text contains one of `terms`,
    /// with the terms highlighted. Only call it for the few results on screen: it reads
    /// each file's text up to its first match.
    func snippets(for ids: [Int64], terms: [String]) -> [Int64: AttributedString] {
        excerpts(for: ids, terms: terms).mapValues { Self.highlight($0.text, terms: terms, cutAtStart: $0.cutAtStart) }
    }

    /// The same, for a search with NEAR in it (`near` from `QueryParser.nearGroups`): the
    /// excerpt starts at the first place where the NEAR words are close, and only those words
    /// (and the search's other words) are highlighted. Reads each file's whole text.
    func snippets(for ids: [Int64], terms: [String], near: [QueryParser.NearGroup]) -> [Int64: AttributedString] {
        guard !near.isEmpty else { return snippets(for: ids, terms: terms) }
        let others = NearSpots.terms(terms, outside: near)
        var result: [Int64: AttributedString] = [:]
        for id in ids {
            guard let content = try? content(of: id),
                  let first = NearSpots.spots(near: near, terms: [], in: content, limit: 1).first?.first else {
                // Not found here (e.g. the words are on two PDF pages): the usual excerpt.
                if let usual = snippets(for: [id], terms: terms)[id] { result[id] = usual }
                continue
            }
            let string = content as NSString
            let start = max(0, first.location - 110)
            let range = string.rangeOfComposedCharacterSequences(
                for: NSRange(location: start, length: min(300, string.length - start)))
            result[id] = Self.highlight(string.substring(with: range), near: near, terms: others, cutAtStart: start > 0)
        }
        return result
    }

    private static func highlight(_ text: String, near: [QueryParser.NearGroup], terms: [String], cutAtStart: Bool) -> AttributedString {
        let text = trimmed(text, cutAtStart: cutAtStart)
        var result = AttributedString(text)
        for spot in NearSpots.spots(near: near, terms: terms, in: text) {
            for range in spot {
                guard let found = Range(range, in: text),
                      let low = AttributedString.Index(found.lowerBound, within: result),
                      let high = AttributedString.Index(found.upperBound, within: result) else { continue }
                mark(&result, low..<high)
            }
        }
        return result
    }

    /// One line, without the half words at the ends.
    private static func trimmed(_ text: String, cutAtStart: Bool) -> String {
        var text = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        if cutAtStart, let space = text.firstIndex(of: " ") { text = "…" + text[text.index(after: space)...] }
        if let space = text.lastIndex(of: " "), text.distance(from: space, to: text.endIndex) < 20 {
            text = String(text[..<space]) + "…"
        }
        return text
    }

    private static func mark(_ text: inout AttributedString, _ range: Range<AttributedString.Index>) {
        text[range].inlinePresentationIntent = .stronglyEmphasized   // bold
        text[range][AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute.self] = .yellow.opacity(0.35)
    }

    /// Marks every occurrence of `terms` in `text` (ignoring case and accents), and trims
    /// the half words at the ends.
    private static func highlight(_ text: String, terms: [String], cutAtStart: Bool) -> AttributedString {
        let text = trimmed(text, cutAtStart: cutAtStart)
        var result = AttributedString(text)
        for term in terms {
            var searchRange = text.startIndex..<text.endIndex
            while let found = text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], range: searchRange) {
                if let low = AttributedString.Index(found.lowerBound, within: result),
                   let high = AttributedString.Index(found.upperBound, within: result) {
                    mark(&result, low..<high)
                }
                searchRange = found.upperBound..<text.endIndex
            }
        }
        return result
    }
}
