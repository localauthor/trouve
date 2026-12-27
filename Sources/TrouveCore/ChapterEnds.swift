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

    /// `rows` are the page's, from the top; `heads` the neighbouring pages' first rows. When it
    /// can't tell, the answer is yes: an extra page is better than a lost one.
    static func isShared(nextTitle title: String, rows: [Row], heads: [String]) -> Bool {
        guard var heading = headingIndex(of: title, in: rows) else { return true }
        // "Chapter 12", or just "12", on a line of its own belongs to the heading.
        while heading > 0, isNumbering(rows[heading - 1].text), rows[heading - 1].top > margin { heading -= 1 }
        let running = Set(heads.map(letters).filter { !$0.isEmpty })
        return rows[..<heading].enumerated().contains { index, row in
            let text = letters(row.text)
            if text.isEmpty || (index == 0 && isNumbering(row.text)) { return false }   // a page number, 12 or xii
            let isRunningHead = index == 0 && row.top < 0.15 && (running.contains(text) || hasPageNumber(row.text))
            return !isRunningHead
        }
    }

    /// Running heads and feet are in this much of the page, at the top and bottom.
    private static let margin = 0.08

    /// The row where the heading starts: rows that together say the title, and nothing else.
    private static func headingIndex(of title: String, in rows: [Row]) -> Int? {
        let wanted = forms(of: title)
        let found = rows.indices.filter { start in
            (1...4).contains { count in
                start + count <= rows.count
                    && !forms(of: rows[start..<(start + count)].map(\.text).joined(separator: " ")).isDisjoint(with: wanted)
            }
        }
        // The title can also be in a running head or foot: the one between them is the heading.
        return found.first { (margin...(1 - margin)).contains(rows[$0].top) } ?? found.first { rows[$0].top < margin }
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
        try chapters { title, page in
            guard let shown = document.page(at: page) else { return true }
            let heads = [page - 2, page - 1, page + 1].filter { $0 >= 0 }.compactMap { index in
                document.page(at: index).flatMap { ChapterEnds.rows(of: $0).first?.text }
            }
            return ChapterEnds.isShared(nextTitle: title, rows: ChapterEnds.rows(of: shown), heads: heads)
        }
    }
}
