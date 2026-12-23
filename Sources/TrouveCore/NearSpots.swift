import Foundation

/// Finding the places in a text where a search's NEAR words are actually close, so the
/// excerpt and the preview can show those places instead of every match of each word.
/// (The index decides which files match; this only finds where, for showing.)
extension QueryParser {
    /// One `a NEAR/n b` in a search: its words or phrases, and how many words may come between.
    public struct NearGroup: Equatable, Sendable {
        public struct Phrase: Equatable, Sendable {
            /// Lower case, without accents, as `NearSpots` compares them.
            public let words: [String]
            /// The last word matches as a prefix (`transl*`, or still being typed).
            public let prefix: Bool
        }
        public let phrases: [Phrase]
        public let distance: Int

        /// The phrases as plain text, e.g. ["short story", "kafka"] (to tell them from other terms).
        public var terms: [String] { phrases.map { $0.words.joined(separator: " ") } }
    }

    /// The NEAR groups in what was typed, except those after "-"/NOT or inside name:, tag:,
    /// path: or comment: (those aren't in the text).
    public static func nearGroups(from text: String) -> [NearGroup] {
        var parser = Parser(tokens: Lexer.tokens(in: removingFilters(text).precomposedStringWithCanonicalMapping))
        guard let tree = try? parser.parseAll() else { return [] }
        var groups: [NearGroup] = []
        func walk(_ node: Node) {
            switch node {
            case .near(let children, let distance):
                let phrases = children.compactMap { child -> NearGroup.Phrase? in
                    switch child {
                    case .word(let word, let prefix): return NearGroup.Phrase(words: [NearSpots.fold(word)], prefix: prefix)
                    case .phrase(let words, let prefix): return NearGroup.Phrase(words: words.map(NearSpots.fold), prefix: prefix)
                    default: return nil
                    }
                }
                if phrases.count > 1 { groups.append(NearGroup(phrases: phrases, distance: distance)) }
            case .and(let children), .or(let children):
                children.forEach(walk)
            case .field(let column, let inner):
                if column == "content" { walk(inner) }
            case .word, .phrase, .not:
                break
            }
        }
        walk(tree)
        return groups
    }
}

public enum NearSpots {
    /// One place to show: the ranges (UTF-16, as NSString counts) of the words that matched there.
    public typealias Spot = [NSRange]

    /// Lower case, without accents, as the index compares words.
    public static func fold(_ word: String) -> String {
        word.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// The places to show in `text`, in reading order: every place where a NEAR group's
    /// phrases are within its distance, plus every match of `terms` (the other search words,
    /// matched anywhere in a word as elsewhere in the app). At most `limit` places.
    public static func spots(near groups: [QueryParser.NearGroup], terms: [String], in text: String,
                             limit: Int = 10_000) -> [Spot] {
        var found: [Spot] = []
        if !groups.isEmpty {
            let words = tokens(in: text)
            for group in groups {
                found += spots(of: group, in: words, limit: limit)
            }
        }
        let string = text as NSString
        for term in terms where !term.isEmpty {
            var rest = NSRange(location: 0, length: string.length)
            while found.count < limit {
                let match = string.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], range: rest)
                guard match.location != NSNotFound else { break }
                found.append([match])
                let end = NSMaxRange(match)
                rest = NSRange(location: end, length: string.length - end)
            }
        }
        return Array(found.sorted { ($0.first?.location ?? 0) < ($1.first?.location ?? 0) }.prefix(limit))
    }

    /// `terms` without the words of the NEAR groups (those are shown only where they're close).
    public static func terms(_ terms: [String], outside near: [QueryParser.NearGroup]) -> [String] {
        let nearTerms = Set(near.flatMap(\.terms))
        return terms.filter { !nearTerms.contains(fold($0)) }
    }

    /// Finds a NEAR group's spots one at a time, reading only the words around each place where
    /// one of its phrases may be. `spots(near:terms:in:)` cuts the whole text into words first,
    /// which takes too long for the many long files of a search's results.
    public struct Finder {
        private let group: QueryParser.NearGroup
        private let text: NSString
        /// The first word of one phrase: every spot has it somewhere. The longest, as it's likely the rarest.
        private let key: String
        /// A spot with `key` in it reaches at most this many words to either side.
        private let reach: Int

        public init(_ group: QueryParser.NearGroup, in text: NSString) {
            self.group = group
            self.text = text
            key = group.phrases.compactMap(\.words.first).max { $0.count < $1.count } ?? ""
            reach = group.distance + group.phrases.reduce(0) { $0 + $1.words.count }
        }

        /// The first spot that starts at or after `location`, or nil.
        public func next(from location: Int) -> Spot? {
            guard !key.isEmpty else { return nil }
            var rest = NSRange(location: location, length: max(0, text.length - location))
            while rest.length > 0 {
                let hit = text.range(of: key, options: [.caseInsensitive, .diacriticInsensitive], range: rest)
                guard hit.location != NSNotFound, hit.length > 0 else { return nil }
                let start = edge(from: hit.location, step: -1, limit: location)
                let end = edge(from: NSMaxRange(hit), step: 1, limit: text.length)
                let words = NearSpots.tokens(in: text.substring(with: NSRange(location: start, length: end - start)))
                if let spot = NearSpots.spots(of: group, in: words, limit: 1).first {
                    return spot.map { NSRange(location: $0.location + start, length: $0.length) }
                }
                rest = NSRange(location: NSMaxRange(hit), length: text.length - NSMaxRange(hit))
            }
            return nil
        }

        /// Where the window around a hit ends: past the rest of the hit's own word and `reach` more
        /// words, going from `location` by `step` (1 or -1) and stopping at `limit`.
        private func edge(from location: Int, step: Int, limit: Int) -> Int {
            var position = location
            var inWord = true
            var wordsLeft = reach + 1
            while position != limit {
                let isWord = NearSpots.isWordUnit(text.character(at: step > 0 ? position : position - 1))
                if inWord && !isWord {
                    wordsLeft -= 1
                    if wordsLeft == 0 { break }
                }
                inWord = isWord
                position += step
            }
            return position
        }
    }

    // MARK: - Words

    private static let wordCharacters = CharacterSet.alphanumerics

    static func isWordUnit(_ unit: UInt16) -> Bool {
        if UTF16.isLeadSurrogate(unit) || UTF16.isTrailSurrogate(unit) { return true }
        return Unicode.Scalar(unit).map(wordCharacters.contains) ?? false
    }

    struct Token {
        let word: String     // folded
        let range: NSRange
    }

    /// The text cut into words of letters and digits, the way the index cuts it.
    static func tokens(in text: String) -> [Token] {
        let units = Array(text.utf16)
        var result: [Token] = []
        var i = 0
        while i < units.count {
            guard isWordUnit(units[i]) else { i += 1; continue }
            var j = i + 1
            while j < units.count && isWordUnit(units[j]) { j += 1 }
            let word = String(decoding: units[i..<j], as: UTF16.self)
            result.append(Token(word: fold(word), range: NSRange(location: i, length: j - i)))
            i = j
        }
        return result
    }

    // MARK: - NEAR

    /// A phrase found in the words: from word `start` up to (not including) word `end`.
    struct Occurrence {
        let start: Int
        let end: Int
    }

    /// The first index in `list` (sorted by start) where `isAfter` holds, or `list.count`.
    static func firstIndex(in list: [Occurrence], where isAfter: (Occurrence) -> Bool) -> Int {
        var low = 0, high = list.count
        while low < high {
            let mid = (low + high) / 2
            if isAfter(list[mid]) { high = mid } else { low = mid + 1 }
        }
        return low
    }

    static func occurrences(of phrase: QueryParser.NearGroup.Phrase, in words: [Token]) -> [Occurrence] {
        let count = phrase.words.count
        guard count > 0, words.count >= count else { return [] }
        var result: [Occurrence] = []
        for i in 0...(words.count - count) {
            var matches = true
            for k in 0..<count {
                let word = words[i + k].word, wanted = phrase.words[k]
                let isLast = k == count - 1
                if !(word == wanted || (isLast && phrase.prefix && word.hasPrefix(wanted))) { matches = false; break }
            }
            if matches { result.append(Occurrence(start: i, end: i + count)) }
        }
        return result
    }

    /// Where all of the group's phrases are close: at most `distance` words between the end
    /// of the first and the start of the last, as SQLite's NEAR counts.
    static func spots(of group: QueryParser.NearGroup, in words: [Token], limit: Int) -> [Spot] {
        let lists = group.phrases.map { occurrences(of: $0, in: words) }
        return places(of: group, in: lists, limit: limit).map { chosen in
            chosen.map { occurrence in
                let first = words[occurrence.start].range, last = words[occurrence.end - 1].range
                return NSRange(location: first.location, length: NSMaxRange(last) - first.location)
            }
        }
    }

    /// The same places as `spots(of:in:limit:)`, from where each phrase occurs (`lists`, one per
    /// phrase, sorted by start): for each place, its occurrences in reading order. The hit count
    /// uses this with the index's word positions, so it counts what the excerpt shows.
    static func places(of group: QueryParser.NearGroup, in lists: [[Occurrence]], limit: Int) -> [[Occurrence]] {
        guard !lists.contains(where: \.isEmpty) else { return [] }
        // Every occurrence, by where it starts; each is tried as the leftmost of a spot.
        let anchors = lists.enumerated().flatMap { index, list in list.map { (index, $0) } }
            .sorted { $0.1.start < $1.1.start }
        var result: [[Occurrence]] = []
        var nextFree = 0   // spots don't overlap
        for (anchorList, anchor) in anchors where anchor.start >= nextFree {
            var chosen: [Occurrence] = [anchor]
            var complete = true
            for (index, list) in lists.enumerated() where index != anchorList {
                // The first occurrence at or after the anchor (after it, for the same phrase twice).
                let samePhrase = group.phrases[index] == group.phrases[anchorList]
                let at = firstIndex(in: list) { samePhrase ? $0.start > anchor.start : $0.start >= anchor.start }
                guard at < list.count else { complete = false; break }
                chosen.append(list[at])
            }
            guard complete else { continue }
            let firstEnd = chosen.map(\.end).min()!, lastStart = chosen.map(\.start).max()!
            guard lastStart - firstEnd <= group.distance else { continue }
            result.append(chosen.sorted { $0.start < $1.start })
            nextFree = chosen.map(\.end).max()!
            if result.count >= limit { break }
        }
        return result
    }
}
