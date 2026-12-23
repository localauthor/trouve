import Foundation
import PDFKit

/// A PDF's highlights and notes as text to paste elsewhere (Edit ▸ Copy Highlights and Notes):
/// each with its page, in page order, as Markdown or Org.
public enum HighlightExport {
    public enum Format: String, CaseIterable, Sendable {
        case markdown, org

        public var title: String {
            switch self {
            case .markdown: "Markdown"
            case .org: "Org"
            }
        }
    }

    /// One highlight (with its note, if it has one) or one note on its own.
    public struct Item: Equatable, Sendable {
        /// The page as printed ("xii", "214"), or its number.
        public var page: String
        /// The highlighted words; nil for a note on its own. Empty when the page has no text
        /// there (a scan).
        public var quote: String?
        public var note: String

        public init(page: String, quote: String?, note: String) {
            self.page = page
            self.quote = quote
            self.note = note
        }
    }

    // MARK: Reading the PDF

    /// The highlights and notes in `document`, page by page, top to bottom.
    public static func items(in document: PDFDocument) -> [Item] {
        var items: [Item] = []
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            let marks = page.annotations
                .filter { $0.type == "Highlight" || $0.type == "Text" }
                .sorted {
                    // Top of the page first (PDF's y goes up), then left to right.
                    ($1.bounds.maxY, $0.bounds.minX) < ($0.bounds.maxY, $1.bounds.minX)
                }
            guard !marks.isEmpty else { continue }
            let label = page.label?.trimmingCharacters(in: .whitespaces) ?? ""
            let number = label.isEmpty ? String(index + 1) : label
            for mark in marks {
                let note = (mark.contents ?? "")
                    .replacingOccurrences(of: "\r\n", with: "\n")
                    .replacingOccurrences(of: "\r", with: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if mark.type == "Highlight" {
                    let quote = join(lines(of: mark).compactMap { line in
                        // A thin strip along the middle of the line, so the lines above and
                        // below aren't picked up too.
                        page.selection(for: line.insetBy(dx: 0, dy: line.height * 0.3))?.string
                    })
                    // Some apps keep a copy of the highlighted words as the highlight's text.
                    items.append(Item(page: number, quote: quote, note: join([note]) == quote ? "" : note))
                } else if !note.isEmpty {
                    items.append(Item(page: number, quote: nil, note: note))
                }
            }
        }
        return items
    }

    /// The rectangles of a highlight's lines, in page space.
    private static func lines(of highlight: PDFAnnotation) -> [CGRect] {
        let origin = highlight.bounds.origin
        let points = highlight.quadrilateralPoints?.map(\.pointValue) ?? []
        guard points.count >= 4 else { return [highlight.bounds] }
        return stride(from: 0, to: points.count - 3, by: 4).map { start in
            let corners = points[start..<start + 4]
            let xs = corners.map(\.x), ys = corners.map(\.y)
            return CGRect(x: xs.min()! + origin.x, y: ys.min()! + origin.y,
                          width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        }
    }

    /// The highlighted lines as one line of prose: a word hyphenated at a line's end is put
    /// back together, and ligatures are spelled out.
    static func join(_ lines: [String]) -> String {
        var text = ""
        for line in lines.flatMap({ $0.components(separatedBy: .newlines) }) {
            let words = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !words.isEmpty else { continue }
            if text.isEmpty {
                text = words
            } else if text.last == "\u{AD}" {
                text.removeLast()
                text += words
            } else if text.last == "-", text.dropLast().last?.isLetter == true, words.first?.isLetter == true {
                // "narra-/tor" loses its hyphen; "Anglo-/Saxon" keeps it.
                if words.first?.isLowercase == true { text.removeLast() }
                text += words
            } else {
                text += " " + words
            }
        }
        for (ligature, letters) in [("ﬀ", "ff"), ("ﬁ", "fi"), ("ﬂ", "fl"), ("ﬃ", "ffi"), ("ﬄ", "ffl")] {
            text = text.replacingOccurrences(of: ligature, with: letters)
        }
        return text.replacingOccurrences(of: "\u{AD}", with: "")
    }

    // MARK: Writing

    /// The items under a heading with the file's name.
    public static func text(_ items: [Item], title: String, format: Format) -> String {
        var blocks = [(format == .org ? "* " : "# ") + title]
        for item in items {
            let page = "(p. \(item.page))"
            guard let quote = item.quote else {
                let label = format == .org ? "*Note*" : "**Note**"
                // Indented, so that "*Note*" at the start of an Org line isn't read as a heading.
                let indent = format == .org ? "  " : ""
                blocks.append(indent + "\(label) \(page): " + (format == .org ? orgSafe(item.note) : item.note))
                continue
            }
            let line = quote.isEmpty ? page : "\(quote) \(page)"
            switch format {
            case .markdown: blocks.append("> " + line)
            case .org: blocks.append("#+begin_quote\n\(orgSafe(line))\n#+end_quote")
            }
            if !item.note.isEmpty {
                blocks.append(format == .org ? orgSafe(item.note) : item.note)
            }
        }
        return blocks.joined(separator: "\n\n") + "\n"
    }

    /// Indents any line Org would read as a heading or a keyword.
    private static func orgSafe(_ text: String) -> String {
        text.components(separatedBy: "\n")
            .map { $0.hasPrefix("*") || $0.hasPrefix("#+") ? "  " + $0 : $0 }
            .joined(separator: "\n")
    }
}
