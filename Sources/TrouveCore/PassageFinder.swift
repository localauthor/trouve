import Foundation

/// Finds a search's words in a text, and the passages around them. For trouve-search's excerpts
/// and for the connector (see `LibraryConnector`).
public struct PassageFinder {
    /// The words and phrases to look for.
    public let terms: [String]
    /// The search's NEAR groups: their words count only where they're close, as in the app.
    private let nearGroups: [QueryParser.NearGroup]
    private let termsOutsideNear: [String]
    /// A phrase comes from the query without its punctuation ("Mrs. Fairfax, Thornfield" is
    /// searched as "Mrs Fairfax Thornfield"), so in the text its words may have any spaces,
    /// punctuation or line breaks between them. This has a pattern for that (none for one word,
    /// which is looked for as written, ignoring case and accents).
    private let phrasePatterns: [String: NSRegularExpression]

    /// `typed` is the search as typed.
    public init(typed: String) {
        terms = QueryParser.highlightTerms(from: typed)
        nearGroups = QueryParser.nearGroups(from: typed)
        termsOutsideNear = NearSpots.terms(terms, outside: nearGroups)
        phrasePatterns = Dictionary(uniqueKeysWithValues: terms.compactMap { term in
            let words = term.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard words.count > 1 else { return nil }
            let pattern = words.map(NSRegularExpression.escapedPattern(for:)).joined(separator: #"[^\p{L}\p{N}]+"#)
            return (try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])).map { (term, $0) }
        })
    }

    /// A string to search. NEAR reads the words around many places, which is much slower in a
    /// Swift string's NSString, so for it the text is copied to UTF-16. (Other searches would
    /// only lose time to the copy.)
    public func searchable(_ text: String) -> NSString {
        guard !nearGroups.isEmpty else { return text as NSString }
        let units = Array(text.utf16)
        return NSString(characters: units, length: units.count)
    }

    // MARK: - Matches

    /// Whether to look for NEAR words only where they're close: first so, and if that finds
    /// nothing, each word by itself (for a text that matched by name, say).
    private var nearFirst: [Bool] { nearGroups.isEmpty ? [false] : [true, false] }

    /// The first of `texts` with a match.
    public func firstMatch(in texts: some Collection<NSString>) -> Int? {
        for near in nearFirst {
            for (index, text) in texts.enumerated() where finders(in: text, near: near).contains(where: { $0(0) != nil }) {
                return index
            }
        }
        return nil
    }

    /// Every match in a (short) text, or when no NEAR words are close in it, every word.
    public func spots(in text: NSString) -> [NearSpots.Spot] {
        for near in nearFirst {
            var spots: [NearSpots.Spot] = []
            for finder in finders(in: text, near: near) {
                var location = 0
                while let spot = finder(location) {
                    spots.append(spot)
                    location = NSMaxRange(Self.stretch(of: spot))
                }
            }
            if !spots.isEmpty { return spots }
        }
        return []
    }

    /// How many of the terms are in a text.
    public func termCount(in text: NSString) -> Int {
        let whole = NSRange(location: 0, length: text.length)
        return terms.filter { find($0, in: text, range: whole).location != NSNotFound }.count
    }

    /// Finds one kind of match: the first at or after a location, as the ranges of its words
    /// (several for a NEAR group, one for a term), or nil when there are no more.
    private typealias Finder = (Int) -> NearSpots.Spot?

    private func finders(in text: NSString, near: Bool) -> [Finder] {
        let words = (near ? termsOutsideNear : terms).map { term -> Finder in
            { location in
                guard location < text.length else { return nil }
                let found = find(term, in: text, range: NSRange(location: location, length: text.length - location))
                return found.location == NSNotFound || found.length == 0 ? nil : [found]
            }
        }
        return words + (near ? nearGroups.map { NearSpots.Finder($0, in: text).next(from:) } : [])
    }

    /// Where `term` first occurs in `range` of `text` (location NSNotFound if it doesn't).
    private func find(_ term: String, in text: NSString, range: NSRange) -> NSRange {
        if let pattern = phrasePatterns[term] {
            return pattern.firstMatch(in: text as String, range: range)?.range ?? NSRange(location: NSNotFound, length: 0)
        }
        return text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], range: range)
    }

    /// The whole stretch of a match, from its first word to its last.
    private static func stretch(of spot: NearSpots.Spot) -> NSRange {
        spot.dropFirst().reduce(spot[0], NSUnionRange)
    }

    // MARK: - Passages

    public struct Passage {
        /// The page the match starts on, counted from 1.
        public let page: Int
        /// Where the match starts, in characters from the start of its page.
        public let offset: Int
        /// Where the match starts in the whole text, in UTF-16 units.
        public let location: Int
        /// The match itself, and the 60 characters after it.
        public let match: String
        public let after: String
        /// The passage on one line, with "…" where it's cut from the text.
        public let text: String
    }

    /// Up to `limit` passages with a match, in order, none overlapping. Each has about `before`
    /// characters before its match and `after` from there on (or a little after its last word, if
    /// NEAR words are farther apart than that), cut at whole words.
    /// With `paged`, a form feed in the text starts a new page. Without `acrossPages`, a passage has
    /// nothing from the pages before and after its match's.
    public func passages(in text: NSString, paged: Bool, limit: Int, before: Int = 60, after: Int = 140,
                         acrossPages: Bool = true) -> [Passage] {
        guard !terms.isEmpty, limit > 0 else { return [] }
        for near in nearFirst {
            let found = passages(in: text, paged: paged, limit: limit, before: before, after: after,
                                 acrossPages: acrossPages, near: near)
            if !found.isEmpty { return found }
        }
        return []
    }

    private func passages(in content: NSString, paged: Bool, limit: Int, before: Int, after: Int,
                          acrossPages: Bool, near: Bool) -> [Passage] {
        let formFeed: unichar = 0x0C
        let length = content.length
        var found: [Passage] = []
        var cursor = 0
        var page = 1
        var pageStart = 0
        var counted = 0   // form feeds and characters are counted up to here
        var offset = 0
        // Each one's next match, searched for again only once the cursor has passed it
        // (searching for every one from the cursor each time is far too slow for every match).
        let searches = finders(in: content, near: near)
        var next = searches.map { $0(0) }
        while found.count < limit, cursor < length {
            // The earliest match from `cursor` on.
            for (index, search) in searches.enumerated() {
                if let spot = next[index], spot[0].location < cursor { next[index] = search(cursor) }
            }
            guard let spot = next.compactMap({ $0 }).min(by: { $0[0].location < $1[0].location }) else { break }
            let best = Self.stretch(of: spot)
            for index in counted..<best.location {
                let unit = content.character(at: index)
                if !UTF16.isTrailSurrogate(unit) { offset += 1 }
                if paged, unit == formFeed {
                    page += 1
                    offset = 0
                    pageStart = index + 1
                }
            }
            counted = best.location
            let first = acrossPages ? 0 : pageStart
            var last = length
            if paged, !acrossPages {
                let matchEnd = NSMaxRange(best)
                let next = content.range(of: "\u{C}", range: NSRange(location: matchEnd, length: length - matchEnd))
                if next.location != NSNotFound { last = next.location }
            }
            let start = max(first, best.location - before)
            let end = min(last, max(NSMaxRange(spot[0]) + after, NSMaxRange(best) + 40))
            var flat = Self.squeezed(content.substring(with: NSRange(location: start, length: end - start)))
                .trimmingCharacters(in: .whitespaces)
            if start > first, let space = flat.firstIndex(of: " ") { flat = "…" + flat[flat.index(after: space)...] }
            if end < last, let space = flat.lastIndex(of: " ") { flat = String(flat[..<space]) + "…" }
            let matchEnd = NSMaxRange(best)
            found.append(Passage(
                page: page, offset: offset, location: best.location, match: content.substring(with: best),
                after: content.substring(with: NSRange(location: matchEnd, length: min(60, length - matchEnd))),
                text: flat))
            cursor = end   // the next passage starts after this one
        }
        return found
    }

    /// Spaces, tabs, line and page breaks become one space, so phrases split across lines still match.
    private static func squeezed(_ text: String) -> String {
        text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    }
}
