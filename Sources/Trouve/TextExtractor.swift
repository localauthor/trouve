import AppKit
import PDFKit
import TrouveCore
import UniformTypeIdentifiers

/// Gets the plain text out of a document so it can be searched.
/// Unknown file types simply return "" (they're still findable by name, path and tags).
enum TextExtractor {
    /// Stop after this many characters of text per file. This is only a safety net against
    /// runaway files: 50 million characters is roughly 25,000 book pages, so every page of
    /// any real book or encyclopedia is read.
    static let maxCharacters = 50_000_000

    /// Extensions we treat as plain text even if macOS doesn't know them.
    private static let plainTextExtensions: Set<String> = [
        "txt", "text", "md", "markdown", "mdown", "csv", "tsv", "log", "tex", "bib", "org", "rst", "json", "xml", "yaml", "yml"
    ]
    /// Word-processor formats macOS can read with NSAttributedString, each with its exact format.
    /// The format is always named: left to guess, NSAttributedString reads a file that is really
    /// a web page with its HTML reader, which needs the main thread and may load pictures from the web.
    private static let richTextTypes: [String: NSAttributedString.DocumentType] = [
        "rtf": .rtf, "rtfd": .rtfd, "doc": .docFormat, "docx": .officeOpenXML, "odt": .openDocument, "wordml": .wordML
    ]
    private static let htmlExtensions: Set<String> = ["html", "htm", "xhtml"]

    /// Whether files with this extension (in lower case) have text that's read.
    static func reads(_ ext: String) -> Bool {
        ext == "pdf" || ext == "epub" || richTextTypes[ext] != nil || htmlExtensions.contains(ext) || isPlainText(ext)
    }

    private static func isPlainText(_ ext: String) -> Bool {
        plainTextExtensions.contains(ext) || (UTType(filenameExtension: ext)?.conforms(to: .plainText) ?? false)
    }

    /// The text of a file, and whether all of it was read. Only a PDF can come back
    /// unfinished: when `deadline` passes before its last page. Read it again with no
    /// deadline to get every page. `shouldStop` returning true also stops a PDF at its next
    /// page, unfinished.
    static func text(for url: URL, deadline: Date? = nil,
                     shouldStop: () -> Bool = { false }) -> (text: String, complete: Bool) {
        let ext = url.pathExtension.lowercased()
        var text: String
        var complete = true

        if ext == "pdf" {
            (text, complete) = pdfText(url, deadline: deadline, shouldStop: shouldStop)
        } else if ext == "epub" {
            text = EPUBText.text(of: url, maxCharacters: maxCharacters)
        } else if let type = richTextTypes[ext] {
            text = richText(url, type: type)
        } else if htmlExtensions.contains(ext) {
            // HTML is stripped by hand: NSAttributedString's HTML reader needs the main
            // thread and would freeze the window during indexing.
            text = HTMLText.plainText(from: readPlainText(url))
        } else if isPlainText(ext) {
            text = readPlainText(url)
        } else {
            text = ""
        }

        if text.utf16.count > maxCharacters {
            text = String(text.prefix(maxCharacters))
        }
        return (text, complete)
    }

    /// A PDF's text, page by page, with a form feed ("\u{C}") between pages so the page of a
    /// match can be worked out from the index (trouve-search does this). Search ignores it.
    /// Stops early (unfinished) only if `deadline` passes or `shouldStop` returns true.
    private static func pdfText(_ url: URL, deadline: Date?, shouldStop: () -> Bool) -> (String, Bool) {
        guard let document = PDFDocument(url: url) else { return ("", true) }
        var parts: [String] = []
        var count = 0
        for index in 0..<document.pageCount {
            autoreleasepool {
                // A page without text still counts, so page numbers stay right.
                let page = document.page(at: index)?.string ?? ""
                parts.append(page)
                count += page.utf16.count + 1
            }
            if count > maxCharacters { break }
            let late = deadline.map { Date() > $0 } ?? false
            if late || shouldStop(), index < document.pageCount - 1 {
                return (parts.joined(separator: "\u{C}"), false)
            }
        }
        return (parts.joined(separator: "\u{C}"), true)
    }

    /// A word-processor file (Word, RTF, ODT) with its formatting, for the Text preview;
    /// nil for any other kind of file, or one that can't be read.
    static func formattedText(for url: URL) -> NSAttributedString? {
        guard let type = richTextTypes[url.pathExtension.lowercased()] else { return nil }
        return try? NSAttributedString(url: url, options: [.documentType: type], documentAttributes: nil)
    }

    /// A word-processor file's text, read as exactly `type`.
    private static func richText(_ url: URL, type: NSAttributedString.DocumentType) -> String {
        let options: [NSAttributedString.DocumentReadingOptionKey: Any] = [.documentType: type]
        if let text = (try? NSAttributedString(url: url, options: options, documentAttributes: nil))?.string {
            return text
        }
        // Some old ".doc" files are really web pages (Word's "Save as Web Page"):
        // strip those by hand, like other HTML.
        guard type != .rtfd else { return "" }
        let raw = readPlainText(url)
        guard raw.prefix(4096).range(of: "<html", options: .caseInsensitive) != nil else { return "" }
        return HTMLText.plainText(from: raw)
    }

    /// Reads a text file, guessing its encoding (UTF-8, UTF-16, Latin-1…).
    private static func readPlainText(_ url: URL) -> String {
        var encoding = String.Encoding.utf8
        if let text = try? String(contentsOf: url, usedEncoding: &encoding) { return text }
        if let data = try? Data(contentsOf: url) {
            return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        }
        return ""
    }
}
