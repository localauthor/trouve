import Foundation
import Testing
@testable import TrouveCore

/// Trouvé's own JSON files: one that can't be read is set aside, never saved over.
struct KeptFileTests {
    let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("trouve-kept-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func names() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    private func load(_ url: URL, setAside: ((URL, Error) -> Void)? = nil) -> [String]? {
        KeptFile.load(url, setAside: setAside) { try JSONDecoder().decode([String].self, from: $0) }
    }

    @Test func aMissingOrGoodFileIsLeftAlone() throws {
        let url = folder.appendingPathComponent("settings.json")
        var asides: [URL] = []
        #expect(load(url, setAside: { file, _ in asides.append(file) }) == nil)
        try Data(#"["a"]"#.utf8).write(to: url)
        #expect(load(url, setAside: { file, _ in asides.append(file) }) == ["a"])
        #expect(asides.isEmpty)
        #expect(try names() == ["settings.json"])
    }

    @Test func anUnreadableFileIsSetAsideAndEarlierOnesKept() throws {
        let url = folder.appendingPathComponent("settings.json")
        for (content, name) in [("[first", "settings-unreadable.json"), ("[second", "settings-unreadable 2.json")] {
            try Data(content.utf8).write(to: url)
            var aside: URL?
            #expect(load(url, setAside: { file, _ in aside = file }) == nil)
            #expect(aside?.lastPathComponent == name)
            #expect(try Data(contentsOf: folder.appendingPathComponent(name)) == Data(content.utf8))
        }
        #expect(try names() == ["settings-unreadable 2.json", "settings-unreadable.json"])
    }

    /// trouve-search only reads: it never moves the app's files.
    @Test func notSetAsideUnlessAsked() throws {
        let shelves = folder.appendingPathComponent("shelves.json")
        let ebooks = folder.appendingPathComponent("bookorbit-shelf.json")
        for url in [shelves, ebooks] { try Data("damaged".utf8).write(to: url) }
        #expect(ShelfList.load(from: shelves) == Shelf.defaults)
        #expect(EbookShelfFile.load(from: ebooks) == EbookShelfFile())
        #expect(try names() == ["bookorbit-shelf.json", "shelves.json"])
    }

    @Test func savingAfterwardsKeepsTheUnreadableFile() throws {
        let url = folder.appendingPathComponent("shelves.json")
        try Data("damaged".utf8).write(to: url)
        let shelves = ShelfList.load(from: url, setAside: { _, _ in })
        try ShelfList.save(shelves, to: url)
        #expect(ShelfList.load(from: url) == Shelf.defaults)
        #expect(try Data(contentsOf: folder.appendingPathComponent("shelves-unreadable.json")) == Data("damaged".utf8))
    }
}
