import Foundation

/// Tells a PDF you can search from one that's only pictures of pages (a scan).
public enum PageText {
    /// Whether at least 70% of a PDF's pages have no text of their own. Many scans do have some:
    /// JSTOR's cover sheet, Google Books' notice, or a "Downloaded from…" line on every page.
    /// `content` is the PDF's text as indexed, with a form feed between pages.
    public static func isMostlyMissing(in content: String) -> Bool {
        var pages = 0, withText = 0
        for page in content.utf8.split(separator: 0x0C, omittingEmptySubsequences: false) {
            pages += 1
            if hasText(page) { withText += 1 }
        }
        return withText * 10 <= pages * 3
    }

    /// How many pages `content` has.
    static func pageCount(of content: String) -> Int {
        content.utf8.reduce(1) { $1 == 0x0C ? $0 + 1 : $0 }
    }

    /// A page with fewer letters than this has no text to speak of (a page number, a stamp).
    private static let fewest = 60
    /// A page with fewer than this may hold nothing but a download notice.
    private static let short = 400
    private static let notices = ["downloaded from", "downloaded by", "all use subject to", "digitized by"]

    private static func hasText(_ page: Substring.UTF8View) -> Bool {
        var count = 0
        // Characters other than spaces: one byte of each (the others start with the bits 10).
        for byte in page where byte > 0x20 && byte & 0xC0 != 0x80 {
            count += 1
            if count >= short { return true }
        }
        guard count >= fewest else { return false }
        let text = String(Substring(page)).lowercased()
        return !notices.contains { text.contains($0) }
    }
}
