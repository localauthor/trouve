import Foundation
import PDFKit

/// Whether a chapter ends on the page where the next one starts. An outline can't say: its
/// entries often point to the top of the page, or well above the heading. So this looks at the
/// text: is there any above the next chapter's heading, apart from a running head?
enum ChapterEnds {
    /// A line of a page's text; `top` is how far down the page it is, from 0 to 1.
    struct Row: Equatable {
        var text: String
        var top: Double
    }

    /// `rows` are the page's, from the top; `earlier` and `later` the neighbouring pages' first rows. When it
    /// can't tell, the answer is yes: an extra page is better than a lost one.
    static func isShared(nextTitle title: String, rows: [Row], earlier: @autoclosure () -> [String] = [],
                         later: @autoclosure () -> [String] = []) -> Bool {
        guard var heading = headingIndex(of: title, in: rows) else { return true }
        // "Chapter 12", or just "12", on a line of its own belongs to the heading.
        while heading > 0, isNumbering(rows[heading - 1].text), rows[heading - 1].top > margin { heading -= 1 }
        lazy var before = Set(earlier().map(letters).filter { !$0.isEmpty })
        lazy var after = Set(later().map(letters).filter { !$0.isEmpty })
        // "10 Introduction" at the top, as on the pages before, isn't the heading of
        // "Introduction": can't tell. (The pages after a chapter's opening may well say its title.)
        if heading == 0, rows[0].top < 0.15, before.contains(letters(rows[0].text)) { return true }
        return rows[..<heading].enumerated().contains { index, row in
            let text = letters(row.text)
            if text.isEmpty || (index == 0 && isNumbering(row.text)) { return false }   // a page number, 12 or xii
            let isRunningHead = index == 0 && row.top < 0.15
                && (before.contains(text) || after.contains(text) || hasPageNumber(row.text))
            return !isRunningHead
        }
    }

    /// Running heads and feet are in this much of the page, at the top and bottom.
    private static let margin = 0.08

    /// The row where the heading starts: rows that together say the title, and nothing else.
    /// Failing that, ones that start with it and go on (a footnote's number, a date).
    private static func headingIndex(of title: String, in rows: [Row]) -> Int? {
        let wanted = forms(of: title)
        // Each line is made plain once: a long outline has tens of thousands of joins to try.
        let plains = rows.map { plain($0.text) }
        let marks = rows.map { footnoteDigits($0.text) }
        /// The forms of the rows from `start`: one row of them, then two, up to six.
        func joins(_ start: Int) -> [[String]] {
            // "Chapter 12." before the title is at most two words, so in the first two rows.
            let opening = rows[start..<min(start + 2, rows.count)].map(\.text).joined(separator: " ")
            let numbering = plain(opening).count - plain(withoutNumbering(opening)).count
            var text = ""
            return (start..<min(start + 6, rows.count)).map { index in
                text += plains[index]
                // As printed, and without a footnote's number at the end.
                let ends = marks[index] == 0 ? [text] : [text, String(text.dropLast(marks[index]))]
                return ends.flatMap { [$0, String($0.dropFirst(numbering))] }.filter { !$0.isEmpty }
            }
        }
        var found = rows.indices.filter { start in joins(start).contains { !wanted.isDisjoint(with: $0) } }
        if found.isEmpty {
            // Only a long title that runs over two lines or more: a running head is one line,
            // and mustn't pass for the heading.
            let long = wanted.filter { $0.count >= 16 }
            func begins(_ forms: [String]) -> Bool { forms.contains { text in long.contains(where: text.hasPrefix) } }
            found = long.isEmpty ? [] : rows.indices.filter { start in
                let joins = joins(start)
                return !begins(joins[0]) && joins.contains(where: begins)
            }
        }
        // The title can also be in a running head or foot: the one between them is the heading.
        return found.first { (margin...(1 - margin)).contains(rows[$0].top) } ?? found.first { rows[$0].top < margin }
    }

    /// How many digits of a footnote's number are stuck to the line's last word, as in "Sounds1".
    private static func footnoteDigits(_ text: String) -> Int {
        let digits = text.reversed().prefix(while: \.isNumber).count
        let before = text.dropLast(digits).reversed().drop { "”’\"'.,:;!?)".contains($0) }.prefix(2)
        return (1...2).contains(digits) && before.count == 2 && before.allSatisfy(\.isLetter) ? digits : 0
    }

    /// What's compared: the letters and digits, with and without "Chapter 12." before them.
    private static func forms(of text: String) -> Set<String> {
        Set([plain(text), plain(withoutNumbering(text))].filter { !$0.isEmpty })
    }

    private static func plain(_ text: String) -> String {
        String(text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .unicodeScalars.filter(CharacterSet.alphanumerics.contains))
    }

    private static func letters(_ text: String) -> String { plain(text).filter { !$0.isNumber } }

    private static func words(_ text: String) -> [Substring] { text.split { $0.isWhitespace || $0 == "." || $0 == ":" } }

    private static func withoutNumbering(_ text: String) -> String {
        var words = words(text)[...]
        if let first = words.first, ["chapter", "part", "book", "section", "chap"].contains(plain(String(first))) { words.removeFirst() }
        if let first = words.first, isNumber(first) { words.removeFirst() }
        return words.joined(separator: " ")
    }

    /// Whether it's nothing but "Chapter 12", "XII" or the like.
    private static func isNumbering(_ text: String) -> Bool { !plain(text).isEmpty && plain(withoutNumbering(text)).isEmpty }

    private static func isNumber(_ word: Substring) -> Bool {
        let word = plain(String(word))
        return !word.isEmpty && (word.allSatisfy(\.isNumber) || word.allSatisfy("ivxlc".contains))
    }

    private static func hasPageNumber(_ text: String) -> Bool {
        let words = words(text)
        guard words.count > 1, let first = words.first, let last = words.last else { return false }
        return first.allSatisfy(\.isNumber) || last.allSatisfy(\.isNumber)
    }

    // MARK: Reading a page

    /// A page's lines from the top, those side by side as one.
    static func rows(of page: PDFPage) -> [Row] {
        let box = page.bounds(for: .cropBox)
        guard page.rotation % 360 == 0, box.height > 0, let lines = page.selection(for: box)?.selectionsByLine() else { return [] }
        let found = lines.compactMap { line -> (text: String, bounds: CGRect)? in
            guard let text = line.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return (text, line.bounds(for: page))
        }.sorted { $0.bounds.midY > $1.bounds.midY }
        var groups: [[(text: String, bounds: CGRect)]] = []
        for line in found {
            if let last = groups.last?.first, abs(last.bounds.midY - line.bounds.midY) < min(last.bounds.height, line.bounds.height) / 3 {
                groups[groups.count - 1].append(line)
            } else {
                groups.append([line])
            }
        }
        return groups.map { group in
            Row(text: group.sorted { $0.bounds.minX < $1.bounds.minX }.map(\.text).joined(separator: " "),
                top: (box.maxY - group[0].bounds.midY) / box.height)
        }
    }
}

extension PDFStructure {
    /// The outline's entries that go to a page, with the pages each one covers, as `document`
    /// (the same PDF) shows them. Slow for a long outline: call it off the main thread.
    public func chapters(in document: PDFDocument) throws -> [PDFChapter] {
        var read: [Int: [ChapterEnds.Row]] = [:]   // neighbouring chapters look at the same pages
        func rows(_ index: Int) -> [ChapterEnds.Row] {
            if let rows = read[index] { return rows }
            let rows = document.page(at: index).map(ChapterEnds.rows(of:)) ?? []
            read[index] = rows
            return rows
        }
        return try chapters { title, page in
            func heads(_ pages: [Int]) -> [String] { pages.filter { $0 >= 0 }.compactMap { rows($0).first?.text } }
            return ChapterEnds.isShared(nextTitle: title, rows: rows(page),
                                        earlier: heads([page - 2, page - 1]), later: heads([page + 1]))
        }
    }
}
