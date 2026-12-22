import Foundation
import Testing
@testable import TrouveCore

/// EPUB books built at test time in a temporary folder: as folders, or zipped with /usr/bin/zip.
final class BookShelf {
    let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("TrouveEPUBTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    /// Writes `files` (path inside the book → contents) into a folder book called `name`.
    @discardableResult
    func folderBook(_ name: String, _ files: [String: String]) throws -> URL {
        let root = folder.appendingPathComponent(name, isDirectory: true)
        for (path, contents) in files {
            try write(contents, to: root.appendingPathComponent(path))
        }
        return root
    }

    /// Zips the folder book `name` into `name`.epub (`-y`: links are stored as links).
    func zip(_ name: String) throws -> URL {
        let epub = folder.appendingPathComponent(name + ".epub")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = folder.appendingPathComponent(name, isDirectory: true)
        process.arguments = ["-q", "-r", "-X", "-y", epub.path, "."]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return epub
    }

    func write(_ contents: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url, atomically: true, encoding: .utf8)
    }

    static func container(opf: String) -> String {
        """
        <?xml version="1.0"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles><rootfile full-path="\(opf)" media-type="application/oebps-package+xml"/></rootfiles>
        </container>
        """
    }

    /// A package file with a title, and the chapters (id → href) in this reading order.
    static func opf(title: String, chapters: [(id: String, href: String)]) -> String {
        let items = chapters.map { #"<item id="\#($0.id)" href="\#($0.href)" media-type="application/xhtml+xml"/>"# }
        let refs = chapters.map { #"<itemref idref="\#($0.id)"/>"# }
        return """
            <package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/">
              <metadata><dc:title>\(title)</dc:title><dc:creator>Franz Kafka</dc:creator></metadata>
              <manifest>\(items.joined())</manifest>
              <spine>\(refs.joined())</spine>
            </package>
            """
    }

    static func chapter(_ text: String) -> String {
        "<html><body><p>\(text)</p><script>ignored()</script></body></html>"
    }
}

@Suite struct EPUBTextTests {
    private func text(_ url: URL, maxBytes: Int = EPUBText.maxBytes, maxFileBytes: Int = EPUBText.maxFileBytes) -> String {
        EPUBText.text(of: url, maxCharacters: 50_000_000, maxBytes: maxBytes, maxFileBytes: maxFileBytes)
    }

    private func wellMadeBook(_ shelf: BookShelf, _ name: String) throws {
        try shelf.folderBook(name, [
            "mimetype": "application/epub+zip",
            "META-INF/container.xml": BookShelf.container(opf: "OEBPS/content.opf"),
            "OEBPS/content.opf": BookShelf.opf(title: "The Trial", chapters: [("c2", "Text/two.xhtml"), ("c1", "Text/one%20a.xhtml")]),
            "OEBPS/Text/one a.xhtml": BookShelf.chapter("Someone must have slandered Josef K."),
            "OEBPS/Text/two.xhtml": BookShelf.chapter("Second &amp; first"),
        ])
    }

    // MARK: Ordinary books

    @Test func zippedBookInReadingOrder() throws {
        let shelf = try BookShelf()
        try wellMadeBook(shelf, "trial")
        let result = text(try shelf.zip("trial"))
        #expect(result == "The Trial\nFranz Kafka\nSecond & first\nSomeone must have slandered Josef K.")
    }

    @Test func folderBookReadsTheSame() throws {
        let shelf = try BookShelf()
        try wellMadeBook(shelf, "trial")
        let zipped = text(try shelf.zip("trial"))
        #expect(text(shelf.folder.appendingPathComponent("trial")) == zipped)
    }

    @Test func noContainerFallsBackToAnyOPFAndThenToEveryPage() throws {
        let shelf = try BookShelf()
        try shelf.folderBook("loose", [
            "book.opf": BookShelf.opf(title: "Loose", chapters: []),
            "b.html": BookShelf.chapter("bee"),
            "a.xhtml": BookShelf.chapter("ay"),
            "notes.txt": "not a chapter",
        ])
        #expect(text(try shelf.zip("loose")) == "Loose\nFranz Kafka\nay\nbee")
    }

    @Test func missingOrEmptyFile() throws {
        let shelf = try BookShelf()
        #expect(text(shelf.folder.appendingPathComponent("none.epub")) == "")
        let notAZip = shelf.folder.appendingPathComponent("junk.epub")
        try shelf.write("this is not a zip", to: notAZip)
        #expect(text(notAZip) == "")
    }

    // MARK: Links out of the book

    @Test func resolve() {
        #expect(EPUBText.resolve("../Text/ch1.xhtml", from: "OEBPS/Styles") == "OEBPS/Text/ch1.xhtml")
        #expect(EPUBText.resolve("./ch1.xhtml", from: "OEBPS") == "OEBPS/ch1.xhtml")
        #expect(EPUBText.resolve("/OEBPS/ch1.xhtml", from: "Other") == "OEBPS/ch1.xhtml")
        #expect(EPUBText.resolve("../ch1.xhtml", from: "") == nil)
        #expect(EPUBText.resolve("../../secret.txt", from: "OEBPS") == nil)
        #expect(EPUBText.resolve("a/../../../etc/passwd", from: "OEBPS") == nil)
        #expect(EPUBText.resolve("http://example.com/x.html", from: "OEBPS") == nil)
        #expect(EPUBText.resolve("..", from: "OEBPS") == nil)
    }

    /// A folder book whose container and package point at files next to the book, outside it.
    private func escapingBook(_ shelf: BookShelf) throws -> URL {
        try shelf.write(BookShelf.chapter("SECRET-OUTSIDE"), to: shelf.folder.appendingPathComponent("secret.xhtml"))
        try shelf.write(BookShelf.opf(title: "SECRET-OPF", chapters: []), to: shelf.folder.appendingPathComponent("evil.opf"))
        return try shelf.folderBook("escape", [
            "META-INF/container.xml": BookShelf.container(opf: "../evil.opf"),
            "OEBPS/content.opf": BookShelf.opf(title: "Escape", chapters: [
                ("out", "../../secret.xhtml"), ("deep", "Text/../../../secret.xhtml"),
                ("abs", "/../secret.xhtml"), ("in", "Text/in.xhtml"),
            ]),
            "OEBPS/Text/in.xhtml": BookShelf.chapter("inside"),
        ])
    }

    @Test func folderBookNeverReadsOutsideItself() throws {
        let shelf = try BookShelf()
        let result = text(try escapingBook(shelf))
        #expect(!result.contains("SECRET"))
        #expect(result == "Escape\nFranz Kafka\ninside")
    }

    @Test func zippedBookNeverReadsOutsideItself() throws {
        let shelf = try BookShelf()
        _ = try escapingBook(shelf)
        let result = text(try shelf.zip("escape"))
        #expect(!result.contains("SECRET"))
        #expect(result == "Escape\nFranz Kafka\ninside")
    }

    // MARK: Symbolic links

    @Test func folderBookIgnoresSymbolicLinks() throws {
        let shelf = try BookShelf()
        let secret = shelf.folder.appendingPathComponent("secret.xhtml")
        try shelf.write(BookShelf.chapter("SECRET-LINKED"), to: secret)
        let book = try shelf.folderBook("linked", [
            "META-INF/container.xml": BookShelf.container(opf: "content.opf"),
            "content.opf": BookShelf.opf(title: "Linked", chapters: [("a", "link.xhtml"), ("b", "real.xhtml")]),
            "real.xhtml": BookShelf.chapter("real"),
        ])
        try FileManager.default.createSymbolicLink(at: book.appendingPathComponent("link.xhtml"), withDestinationURL: secret)
        // A linked folder too: its files are outside the book.
        let outside = shelf.folder.appendingPathComponent("outside")
        try shelf.write(BookShelf.chapter("SECRET-FOLDER"), to: outside.appendingPathComponent("z.xhtml"))
        try FileManager.default.createSymbolicLink(at: book.appendingPathComponent("dir"), withDestinationURL: outside)

        let result = text(book)
        #expect(!result.contains("SECRET"))
        #expect(result == "Linked\nFranz Kafka\nreal")
    }

    @Test func zippedSymbolicLinkGivesOnlyItsTargetsName() throws {
        let shelf = try BookShelf()
        let secret = shelf.folder.appendingPathComponent("secret.xhtml")
        try shelf.write(BookShelf.chapter("SECRET-LINKED"), to: secret)
        let book = try shelf.folderBook("linked", [
            "META-INF/container.xml": BookShelf.container(opf: "content.opf"),
            "content.opf": BookShelf.opf(title: "Linked", chapters: [("a", "link.xhtml"), ("b", "real.xhtml")]),
            "real.xhtml": BookShelf.chapter("real"),
        ])
        try FileManager.default.createSymbolicLink(at: book.appendingPathComponent("link.xhtml"), withDestinationURL: secret)
        let result = text(try shelf.zip("linked"))
        // unzip -p prints a stored link's target path, never the file it points to.
        #expect(!result.contains("SECRET"))
        #expect(result.hasSuffix("real"))
    }

    // MARK: Zip bombs

    @Test func onePartIsCutAtMaxFileBytes() throws {
        let shelf = try BookShelf()
        let huge = "<p>" + String(repeating: "boom ", count: 4_000_000) + "END-OF-HUGE</p>"   // ~20 MB, zips to ~20 KB
        try shelf.folderBook("bomb", [
            "META-INF/container.xml": BookShelf.container(opf: "content.opf"),
            "content.opf": BookShelf.opf(title: "Bomb", chapters: [("h", "huge.xhtml"), ("s", "small.xhtml")]),
            "huge.xhtml": huge,
            "small.xhtml": BookShelf.chapter("small"),
        ])
        let epub = try shelf.zip("bomb")
        #expect(try epub.resourceValues(forKeys: [.fileSizeKey]).fileSize! < 1_000_000)
        let started = Date()
        let result = text(epub, maxFileBytes: 1_000_000)
        #expect(Date().timeIntervalSince(started) < 10)
        #expect(!result.contains("END-OF-HUGE"))
        #expect(result.utf8.count <= 1_000_000 + 1_000)
        #expect(result.hasSuffix("small"))   // the rest of the book is still read
    }

    @Test func theWholeBookIsCutAtMaxBytes() throws {
        let shelf = try BookShelf()
        let part = { (marker: String) in "<p>" + String(repeating: "word ", count: 200_000) + marker + "</p>" }   // ~1 MB each
        try shelf.folderBook("long", [
            "META-INF/container.xml": BookShelf.container(opf: "content.opf"),
            "content.opf": BookShelf.opf(title: "Long", chapters: [("1", "1.xhtml"), ("2", "2.xhtml"), ("3", "3.xhtml")]),
            "1.xhtml": part("FIRST-END"),
            "2.xhtml": part("SECOND-END"),
            "3.xhtml": part("THIRD-END"),
        ])
        for book in [shelf.folder.appendingPathComponent("long"), try shelf.zip("long")] {
            let result = text(book, maxBytes: 1_500_000)
            #expect(result.contains("FIRST-END"))
            #expect(!result.contains("SECOND-END"))   // cut off in the middle
            #expect(!result.contains("THIRD-END"))    // never read
            #expect(result.utf8.count <= 1_500_000)
        }
    }

    @Test func maxCharactersStopsAddingChapters() throws {
        let shelf = try BookShelf()
        try wellMadeBook(shelf, "trial")
        let result = EPUBText.text(of: try shelf.zip("trial"), maxCharacters: 30)
        #expect(result == "The Trial\nFranz Kafka\nSecond & first")
    }

    // MARK: HTML

    @Test func htmlText() {
        #expect(HTMLText.plainText(from: "<style>p{}</style><p>Caf&eacute; &#233; &#xE9;</p><!-- note --><br/>na&iuml;ve&nbsp;x &bogus;")
                == "Café é é naïve x &bogus;")
    }
}
