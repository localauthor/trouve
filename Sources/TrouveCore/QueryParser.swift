import Foundation

/// Turns what you type in the search box into an SQLite FTS5 query.
///
/// What you can type:
///  • `kafka translation`      both words must appear (somewhere in name, path, tags or text)
///  • `kafka AND translation`  the same, written out
///  • `translation OR translator`  either word
///  • `-draft`  or  `NOT draft`    leave out files that contain the word
///  • `"short story"`          the words right next to each other, in this order
///  • `kafka NEAR translation` both words within 10 words of each other
///  • `kafka NEAR/3 prague`    …within 3 words
///  • `(kafka OR kleist) prague`   parentheses group things
///  • `name:report`, `tag:urgent`, `text:kafka`, `comment:walden`, `path:teaching`   look in one place only
///  • `transl*`                words starting with "transl"
///  • `type:pdf`, `type:org,md`, `-type:epub`   file types (`ext:` is the same; groups: word, text, md, html, rtf)
///    (`type:bookorbit` lists the BookOrbit ebooks on your shelves; no file has that extension)
///  • `folder:reading`   folders (not files) whose name or path has "reading"; only the app lists these
///  • `after:2024`, `after:2024-03-15`, `after:30d`   modified on or after (d, w, m, y ago; local time)
///  • `before:2023-06`, `before:1y`                   modified before
///
/// type:, after: and before: aren't text searches: `filters(from:)` takes them out of what you
/// typed and turns them into conditions on the file. With only those (e.g. `type:pdf`), every
/// matching file is listed, newest first. The app and trouve-search (Emacs) both use this file
/// (it's part of TrouveCore).
///
/// Operators must be typed in CAPITALS, so you can still search for the words "or", "not"…
/// OR binds tighter than AND: `kafka translation OR translator` means
/// kafka AND (translation OR translator), as in web search engines.
///
/// Also, as before:
///  • the word you're still typing matches as a prefix: "transl" finds "translation";
///    once you type a space after it, it only matches the whole word
///  • accents don't matter ("Kosice" finds "Košice")
public enum QueryParser {
    /// The FTS5 text to run. `match` is what files must match; `exclude` is what they must not match.
    /// One of the two is always set. (`exclude` alone happens for searches like `-draft`.)
    public struct Query: Equatable, Sendable {
        public var match: String?
        public var exclude: String?

        public init(match: String?, exclude: String?) {
            self.match = match
            self.exclude = exclude
        }
    }

    /// A search that can't be run, with an explanation for the status bar.
    public struct Problem: Error, LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// Returns nil when there's nothing to search for. Throws `Problem` for searches that make no sense.
    public static func query(from text: String) throws -> Query? {
        let typed = text.precomposedStringWithCanonicalMapping
        var parser = Parser(tokens: Lexer.tokens(in: typed))
        guard let tree = try parser.parseAll() else { return nil }
        return try Compiler.compileTop(tree)
    }

    /// The words and phrases to highlight inside a document for this search:
    /// everything you're looking for in the text, but not words after "-" / NOT,
    /// and not name:, tag: or path: searches. Single letters are skipped.
    public static func highlightTerms(from text: String) -> [String] {
        var parser = Parser(tokens: Lexer.tokens(in: removingFilters(text).precomposedStringWithCanonicalMapping))
        guard let tree = try? parser.parseAll() else { return [] }
        var terms: [String] = []
        func walk(_ node: Node) {
            switch node {
            case .word(let word, _):
                if word.count > 1 { terms.append(word) }
            case .phrase(let words, _):
                terms.append(words.joined(separator: " "))
            case .and(let children), .or(let children), .near(let children, _):
                children.forEach(walk)
            case .not:
                break
            case .field(let column, let inner):
                if column == "content" { walk(inner) }
            }
        }
        walk(tree)
        var seen = Set<String>()
        return terms.filter { seen.insert($0.lowercased()).inserted }
    }

    /// The words and phrases whose occurrences are counted for each search result (see
    /// `IndexDatabase.hitCounts`): the same ones as `highlightTerms`, each split into its words,
    /// with whether the last word matches as a prefix.
    public static func countedTerms(from text: String) -> [(words: [String], prefix: Bool)] {
        var parser = Parser(tokens: Lexer.tokens(in: removingFilters(text).precomposedStringWithCanonicalMapping))
        guard let tree = try? parser.parseAll() else { return [] }
        var terms: [(words: [String], prefix: Bool)] = []
        var seen = Set<String>()
        func add(_ words: [String], prefix: Bool) {
            if seen.insert(words.joined(separator: " ").lowercased() + (prefix ? "*" : "")).inserted {
                terms.append((words, prefix))
            }
        }
        func walk(_ node: Node) {
            switch node {
            case .word(let word, let prefix):
                if word.count > 1 { add([word], prefix: prefix) }
            case .phrase(let words, let prefix):
                if !words.isEmpty { add(words, prefix: prefix) }
            case .and(let children), .or(let children), .near(let children, _):
                children.forEach(walk)
            case .not:
                break
            case .field(let column, let inner):
                if column == "content" { walk(inner) }
            }
        }
        walk(tree)
        return terms
    }

    // MARK: - type:, after:, before:

    /// Conditions on the file taken out of the search, as SQL on the files table (called `f`),
    /// with their `?` values in order. All of them must hold.
    public struct Filters {
        public init() {}
        public var conditions: [String] = []
        public var values: [Any] = []
        /// `folder:`: list folders instead of files. The words left over are matched against
        /// folder names and paths by the app; the index has no folders, so database searches find nothing.
        public var wantsFolders = false
        public var isEmpty: Bool { conditions.isEmpty }
        /// All the conditions as one piece of SQL (nil when there are none).
        public var condition: String? { isEmpty ? nil : conditions.map { "(\($0))" }.joined(separator: " AND ") }
    }

    /// File types that go by more than one extension.
    public static let typeGroups: [String: [String]] = [
        "word": ["doc", "docx"], "doc": ["doc", "docx"], "docx": ["doc", "docx"],
        "text": ["txt", "text"], "txt": ["txt", "text"],
        "md": ["md", "markdown"], "markdown": ["md", "markdown"],
        "html": ["html", "htm"], "htm": ["html", "htm"],
        "rtf": ["rtf", "rtfd"],
    ]

    private static let filterPattern = try! NSRegularExpression(
        pattern: #"(?<=^|\s)(-?)(type|ext|after|before|folder):(\S+)"#, options: [.caseInsensitive])

    /// Takes type:, after: and before: out of `text`. Returns them as conditions, and the rest
    /// of the text for `query(from:)`. Throws `Problem` for a type or date it can't read.
    public static func filters(from text: String) throws -> (filters: Filters, rest: String) {
        var filters = Filters()
        var rest = text
        for match in filterPattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            let negated = !text[Range(match.range(at: 1), in: text)!].isEmpty
            let key = text[Range(match.range(at: 2), in: text)!].lowercased()
            let value = String(text[Range(match.range(at: 3), in: text)!])
            switch key {
            case "type", "ext":
                let extensions = value.lowercased().split(separator: ",").flatMap { name -> [String] in
                    let name = name.hasPrefix(".") ? String(name.dropFirst()) : String(name)
                    return typeGroups[name] ?? [name]
                }
                guard !extensions.isEmpty else { throw Problem(message: "type: needs a file type, like type:pdf") }
                let any = extensions.map { _ in "lower(f.path) LIKE ?" }.joined(separator: " OR ")
                filters.conditions.insert(negated ? "NOT (\(any))" : "(\(any))", at: 0)
                filters.values.insert(contentsOf: extensions.map { "%." + $0 }, at: 0)
            case "folder":
                // folder:reading lists folders; "reading" is then one of the words to find in their names.
                if !negated { filters.wantsFolders = true }
                rest.replaceSubrange(Range(match.range, in: rest)!, with: negated ? "" : value)
                continue
            default:
                guard let time = date(from: value) else { throw Problem(message: "\(key): needs a date, like 2024-03 or 30d") }
                filters.conditions.insert(key == "after" ? "f.modified >= ?" : "f.modified < ?", at: 0)
                filters.values.insert(time, at: 0)
            }
            rest.replaceSubrange(Range(match.range, in: rest)!, with: "")
        }
        return (filters, rest)
    }

    /// The text without type:, after: and before: (for highlighting; never throws).
    public static func removingFilters(_ text: String) -> String {
        filterPattern.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
    }

    /// "2024", "2024-03", "2024-03-15" (local time), or "30d", "2w", "6m", "1y" ago, in seconds since 1970.
    public static func date(from text: String) -> Double? {
        let calendar = Calendar.current
        if let last = text.last, "dwmy".contains(last), let count = Int(text.dropLast()) {
            let unit: Calendar.Component = ["d": .day, "w": .weekOfYear, "m": .month, "y": .year][String(last)]!
            return calendar.date(byAdding: unit, value: -count, to: Date())?.timeIntervalSince1970
        }
        let parts = text.split(separator: "-").map { Int($0) }
        guard (1...3).contains(parts.count), !parts.contains(nil) else { return nil }
        var components = DateComponents()
        components.year = parts[0]
        components.month = parts.count > 1 ? parts[1] : 1
        components.day = parts.count > 2 ? parts[2] : 1
        return calendar.date(from: components)?.timeIntervalSince1970
    }

    // MARK: - The search as a tree

    indirect enum Node: Equatable {
        case word(String, prefix: Bool)
        case phrase([String], prefix: Bool)
        case and([Node])
        case or([Node])
        case not(Node)
        case near([Node], distance: Int)
        case field(String, Node)   // FTS5 column name
    }

    /// The places you can name before a colon, and the index column each one means.
    static let fields: [String: String] = [
        "name": "name", "title": "name",
        "tag": "tags", "tags": "tags",
        "text": "content", "content": "content",
        "comment": "comment", "comments": "comment",
        "path": "path", "in": "path"
    ]

    public static let defaultNearDistance = 10

    // MARK: - Step 1: cutting the text into pieces

    enum Token: Equatable {
        case words([String], prefix: Bool)   // one typed chunk; several words if it had punctuation (e-mail → e mail)
        case phrase([String], prefix: Bool)  // "quoted words"
        case and, or, not, minus
        case near(Int)
        case open, close
        case field(String)                   // e.g. "tags" from tag:
    }

    enum Lexer {
        static func tokens(in text: String) -> [Token] {
            var tokens: [Token] = []
            let chars = Array(text)
            var i = 0

            /// Letters and digits, split the way the index splits them.
            func words(_ s: String) -> [String] {
                s.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
            }

            while i < chars.count {
                let c = chars[i]
                if c.isWhitespace { i += 1; continue }
                if c == "(" { tokens.append(.open); i += 1; continue }
                if c == ")" { tokens.append(.close); i += 1; continue }
                if c == "\"" || c == "“" || c == "”" || c == "„" {
                    // A phrase runs to the closing quote (or to the end, while you're still typing it).
                    var j = i + 1
                    while j < chars.count && !(chars[j] == "\"" || chars[j] == "”" || chars[j] == "“") { j += 1 }
                    let closed = j < chars.count
                    let inside = String(chars[(i + 1)..<j])
                    let ws = words(inside)
                    // Unclosed and still typing the last word: let it match as a prefix.
                    let prefix = !closed && (inside.last.map { $0.isLetter || $0.isNumber } ?? false)
                    if !ws.isEmpty { tokens.append(.phrase(ws, prefix: prefix)) }
                    i = closed ? j + 1 : j
                    continue
                }
                if c == "-" && (i + 1 < chars.count) && !chars[i + 1].isWhitespace {
                    // "-word" (only at the start of a chunk; "e-mail" is a normal word)
                    tokens.append(.minus); i += 1; continue
                }

                // An ordinary chunk: up to whitespace, a parenthesis or a quote.
                var j = i
                while j < chars.count && !chars[j].isWhitespace && !"()\"“”„".contains(chars[j]) { j += 1 }
                var chunk = String(chars[i..<j])
                let atEnd = j == chars.count
                i = j

                // field:something
                if let colon = chunk.firstIndex(of: ":") {
                    let key = chunk[..<colon].lowercased()
                    if let column = QueryParser.fields[key] {
                        tokens.append(.field(column))
                        chunk = String(chunk[chunk.index(after: colon)...])
                        if chunk.isEmpty { continue }
                        if chunk.hasPrefix("-") { tokens.append(.minus); chunk.removeFirst() }
                    }
                }

                // Operators (capitals only, and only once the next character has been typed,
                // so "kafka OR" still looks for words starting with "or" until you type a space).
                if !atEnd {
                    switch chunk {
                    case "AND", "&&": tokens.append(.and); continue
                    case "OR", "||", "|": tokens.append(.or); continue
                    case "NOT": tokens.append(.not); continue
                    case "NEAR": tokens.append(.near(QueryParser.defaultNearDistance)); continue
                    default:
                        if chunk.hasPrefix("NEAR/"), let n = Int(chunk.dropFirst(5)), n >= 0 {
                            tokens.append(.near(n)); continue
                        }
                    }
                }

                let ws = words(chunk)
                guard !ws.isEmpty else { continue }
                let explicitStar = chunk.hasSuffix("*")
                let stillTyping = atEnd && (chunk.last.map { $0.isLetter || $0.isNumber } ?? false)
                tokens.append(.words(ws, prefix: explicitStar || stillTyping))
            }
            return tokens
        }
    }

    // MARK: - Step 2: building the tree
    //
    //   all     := and
    //   and     := or ( [AND] or )*
    //   or      := near ( OR near )*
    //   near    := unary ( NEAR unary )*
    //   unary   := ( - | NOT ) unary | field: unary | primary
    //   primary := ( and ) | word | "phrase"
    //
    // Half-typed searches are forgiven: a missing ")" is added, and an operator with
    // nothing after it is ignored, so results keep showing while you type.

    struct Parser {
        let tokens: [Token]
        var position = 0

        init(tokens: [Token]) { self.tokens = tokens }

        var current: Token? { position < tokens.count ? tokens[position] : nil }

        mutating func parseAll() throws -> Node? {
            var parts: [Node] = []
            while position < tokens.count {
                if let node = try parseAnd() { parts.append(node) }
                // A stray ")" or an operator with nothing in front of it: skip it.
                if position < tokens.count { position += 1 }
            }
            return Self.combine(parts, Node.and)
        }

        mutating func parseAnd() throws -> Node? {
            var parts: [Node] = []
            while let token = current, token != .close {
                if token == .and { position += 1; continue }
                if token == .or || isNear(token) { break }   // nothing in front of it
                guard let node = try parseOr() else { break }
                parts.append(node)
            }
            return Self.combine(parts, Node.and)
        }

        mutating func parseOr() throws -> Node? {
            guard var first = try parseNear() else { return nil }
            var parts = [first]
            while current == .or {
                position += 1
                guard let next = try parseNear() else { break }   // "kafka OR " while typing
                parts.append(next)
            }
            first = parts.count == 1 ? parts[0] : .or(parts)
            return first
        }

        mutating func parseNear() throws -> Node? {
            guard let first = try parseUnary() else { return nil }
            var parts = [first]
            var distance = QueryParser.defaultNearDistance
            while let token = current, case .near(let n) = token {
                position += 1
                guard let next = try parseUnary() else { break }
                distance = n
                parts.append(next)
            }
            return parts.count == 1 ? first : .near(parts, distance: distance)
        }

        mutating func parseUnary() throws -> Node? {
            guard let token = current else { return nil }
            switch token {
            case .minus, .not:
                position += 1
                return try parseUnary().map { .not($0) }
            case .field(let column):
                position += 1
                return try parseUnary().map { .field(column, $0) }
            default:
                return try parsePrimary()
            }
        }

        mutating func parsePrimary() throws -> Node? {
            guard let token = current else { return nil }
            switch token {
            case .open:
                position += 1
                let inside = try parseAnd()
                if current == .close { position += 1 }
                return inside
            case .words(let words, let prefix):
                position += 1
                return words.count == 1 ? .word(words[0], prefix: prefix) : .phrase(words, prefix: prefix)
            case .phrase(let words, let prefix):
                position += 1
                return .phrase(words, prefix: prefix)
            default:
                return nil
            }
        }

        private func isNear(_ token: Token) -> Bool {
            if case .near = token { return true }
            return false
        }

        static func combine(_ parts: [Node], _ make: ([Node]) -> Node) -> Node? {
            switch parts.count {
            case 0: return nil
            case 1: return parts[0]
            default: return make(parts)
            }
        }
    }

    // MARK: - Step 3: writing it as FTS5 text

    enum Compiler {
        static func compileTop(_ node: Node) throws -> Query {
            // Top level: "-draft -old" on its own means "every file without these words".
            let parts: [Node]
            if case .and(let children) = node { parts = children } else { parts = [node] }
            let positives = parts.filter { !isNot($0) }
            let negatives = parts.compactMap { part -> Node? in
                if case .not(let inner) = part { return inner }
                return nil
            }
            if positives.isEmpty {
                return Query(match: nil, exclude: try negatives.map { try compile($0) }.joined(separator: " OR "))
            }
            return Query(match: try compile(node), exclude: nil)
        }

        static func compile(_ node: Node) throws -> String {
            switch node {
            case .word(let word, let prefix):
                return quoted(word) + (prefix ? "*" : "")
            case .phrase(let words, let prefix):
                return quoted(words.joined(separator: " ")) + (prefix ? " *" : "")
            case .and(let children):
                let positives = children.filter { !isNot($0) }
                guard !positives.isEmpty else {
                    throw Problem(message: "“-” and NOT need something to leave out from, e.g. kafka -draft")
                }
                var text = positives.count == 1 ? try compile(positives[0])
                    : "(" + (try positives.map { try compile($0) }.joined(separator: " AND ")) + ")"
                for child in children {
                    if case .not(let inner) = child {
                        text = "(" + text + " NOT " + (try compile(inner)) + ")"
                    }
                }
                return text
            case .or(let children):
                if children.contains(where: isNot) {
                    throw Problem(message: "“-” and NOT can't be used inside OR")
                }
                return "(" + (try children.map { try compile($0) }.joined(separator: " OR ")) + ")"
            case .not:
                throw Problem(message: "“-” and NOT need something to leave out from, e.g. kafka -draft")
            case .near(let children, let distance):
                let phrases = try children.map { child -> String in
                    switch child {
                    case .word, .phrase: return try compile(child)
                    default: throw Problem(message: "NEAR only works between single words or \"quoted phrases\"")
                    }
                }
                return "NEAR(" + phrases.joined(separator: " ") + ", \(distance))"
            case .field(let column, let inner):
                if isNot(inner) {
                    throw Problem(message: "Put the “-” in front of the field, e.g. -tag:old")
                }
                return "({\(column)} : (" + (try compile(inner)) + "))"
            }
        }

        static func isNot(_ node: Node) -> Bool {
            if case .not = node { return true }
            return false
        }

        /// Quoting stops FTS5 from reading a word as an operator (AND, OR, NOT…).
        static func quoted(_ text: String) -> String {
            "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
    }
}
