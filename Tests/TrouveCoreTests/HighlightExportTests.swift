import AppKit
import CoreText
import Foundation
import PDFKit
import Testing
@testable import TrouveCore

struct HighlightExportTests {
    private let items = [
        HighlightExport.Item(page: "xii", quote: "To be or not to be", note: ""),
        HighlightExport.Item(page: "3", quote: "Call me Ishmael.", note: "Opening line\n* not a heading"),
        HighlightExport.Item(page: "5", quote: nil, note: "Check the source"),
    ]

    @Test func markdown() {
        #expect(HighlightExport.text(items, title: "Book", format: .markdown) == """
            # Book

            > To be or not to be (p. xii)

            > Call me Ishmael. (p. 3)

            Opening line
            * not a heading

            **Note** (p. 5): Check the source

            """)
    }

    @Test func org() {
        #expect(HighlightExport.text(items, title: "Book", format: .org) == """
            * Book

            #+begin_quote
            To be or not to be (p. xii)
            #+end_quote

            #+begin_quote
            Call me Ishmael. (p. 3)
            #+end_quote

            Opening line
              * not a heading

              *Note* (p. 5): Check the source

            """)
    }

    @Test func joinsHyphenatedLines() {
        #expect(HighlightExport.join(["The narra-", "tor in the Anglo-", "Saxon  ﬁction"])
            == "The narrator in the Anglo-Saxon fiction")
    }

    /// Three close lines of text: highlighting the middle one gives only its words.
    @Test func readsOnlyTheHighlightedLine() throws {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let consumer = try #require(CGDataConsumer(data: data))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        let font = NSFont(name: "Helvetica", size: 12) ?? .systemFont(ofSize: 12)
        for (index, words) in ["first line here", "second line here", "third line here"].enumerated() {
            context.textPosition = CGPoint(x: 72, y: 700 - CGFloat(index) * 14)
            CTLineDraw(CTLineCreateWithAttributedString(
                NSAttributedString(string: words, attributes: [.font: font])), context)
        }
        context.endPDFPage()
        context.closePDF()

        let document = try #require(PDFDocument(data: data as Data))
        let page = try #require(document.page(at: 0))
        let line = CGRect(x: 70, y: 683, width: 140, height: 14)
        let highlight = PDFAnnotation(bounds: line, forType: .highlight, withProperties: nil)
        highlight.contents = "A thought"
        page.addAnnotation(highlight)

        #expect(HighlightExport.items(in: document)
            == [HighlightExport.Item(page: "1", quote: "second line here", note: "A thought")])
    }
}
