import Foundation
import Testing
@testable import TrouveCore

/// What the Claude app (or another client) gets from `trouve-search --mcp`.
struct LibraryConnectorTests {
    let folder: URL
    let indexURL: URL
    let connector: LibraryConnector

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("trouve-connector-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        indexURL = folder.appendingPathComponent("index.sqlite")
        connector = LibraryConnector(folders: ["/Books"], indexURL: indexURL)
        let db = try IndexDatabase(fileURL: indexURL)
        let words = (1...3_000).map { "word\($0)" }.joined(separator: " ")
        try db.save([
            record("/Books/Vesuvius at Home.pdf", pages: 3, labels: "i\nii\n36",
                   content: "Title\u{C}\u{C}She reads the volcano\nas a place, not a person."),
            record("/Books/novel.epub", content: words + " volcano " + words),
            record("/Books/scan.pdf", pages: 2, content: "\u{C}"),
            record("/Books 2/other.txt", content: "volcano"),
            record("/Private/letter.txt", content: "volcano"),
        ])
        db.close()
    }

    private func record(_ path: String, pages: Int = 0, labels: String = "", content: String) -> FileRecord {
        FileRecord(path: path, name: (path as NSString).lastPathComponent, kind: "Document", size: 1,
                   modified: 1_000, added: 1_000, pages: pages, labels: labels, tags: [], content: content)
    }

    // MARK: - Helpers

    private func send(_ method: String, _ params: [String: Any] = [:], to connector: LibraryConnector? = nil) throws -> [String: Any] {
        let line = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 7, "method": method, "params": params] as [String: Any])
        let answer = try #require((connector ?? self.connector).answer(to: String(decoding: line, as: UTF8.self)))
        #expect(!answer.contains("\n"))   // one message per line
        let message = try #require(try JSONSerialization.jsonObject(with: Data(answer.utf8)) as? [String: Any])
        #expect(message["id"] as? Int == 7)
        return message
    }

    private func call(_ tool: String, _ arguments: [String: Any], to connector: LibraryConnector? = nil) throws -> (text: String, failed: Bool) {
        let result = try #require(try send("tools/call", ["name": tool, "arguments": arguments], to: connector)["result"] as? [String: Any])
        let content = try #require(result["content"] as? [[String: Any]])
        return (try #require(content.first?["text"] as? String), try #require(result["isError"] as? Bool))
    }

    /// The number the connector gives a file.
    private func number(of path: String) throws -> Int {
        let db = try IndexDatabase(readOnlyAt: indexURL)
        defer { db.close() }
        return Int(try #require(try db.listFiles(inside: nil).first { $0.path == path }).id)
    }

    // MARK: - The protocol

    @Test func startsWithInitialize() throws {
        let result = try #require(try send("initialize", ["protocolVersion": "2025-06-18"])["result"] as? [String: Any])
        #expect(result["protocolVersion"] as? String == "2025-06-18")
        #expect(result["resultType"] == nil)
        let newer = try #require(try send("initialize", ["protocolVersion": "2099-01-01"])["result"] as? [String: Any])
        #expect(newer["protocolVersion"] as? String == "2025-11-25")
        #expect(connector.answer(to: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
    }

    @Test func answersClientsThatSendTheirVersionEachTime() throws {
        let meta = ["_meta": ["io.modelcontextprotocol/protocolVersion": "2026-07-28"]]
        let found = try #require(try send("server/discover", meta)["result"] as? [String: Any])
        #expect(found["supportedVersions"] as? [String] == ["2026-07-28"])
        #expect(found["resultType"] as? String == "complete")
        let error = try #require(try send("tools/list", ["_meta": ["io.modelcontextprotocol/protocolVersion": "1900-01-01"]])["error"] as? [String: Any])
        #expect(error["code"] as? Int == -32022)
    }

    @Test func refusesWhatItDoesNotKnow() throws {
        #expect((try send("resources/list")["error"] as? [String: Any])?["code"] as? Int == -32601)
        #expect((try send("tools/call", ["name": "delete_file"])["error"] as? [String: Any])?["code"] as? Int == -32602)
        #expect(connector.answer(to: "nonsense")?.contains("-32700") == true)
    }

    @Test func manifestMatches() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Connector/manifest.json").standardizedFileURL
        let manifest = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(manifest["version"] as? String == LibraryConnector.version)
        let listed = try #require(manifest["tools"] as? [[String: String]])
        #expect(listed.map { $0["name"] } == LibraryConnector.tools.map { $0["name"] as? String })
        #expect(listed.map { $0["description"] } == LibraryConnector.tools.map { $0["title"] as? String })
    }

    // MARK: - Searching and reading

    @Test func findsPassagesWithTheirPages() throws {
        let found = try call("search_library", ["query": "volcano NEAR/5 place"])
        #expect(!found.failed)
        #expect(found.text.hasPrefix("1 file matches."))
        #expect(found.text.contains("PDF page 3, printed page 36: She reads the volcano as a place, not a person."))   // nothing from page 1
        #expect(try call("search_library", ["query": "volcano", "limit": 1]).text.hasPrefix("The first 1 files; more match."))
        #expect(try call("search_library", ["query": "name:scan"]).text.contains("Document, no text, in /Books"))
        #expect(try call("search_library", ["query": "bewilderment"]).text.hasPrefix("No files match in /Books."))
    }

    @Test func passagesLeadToThePartsThatHoldThem() throws {
        let file = try number(of: "/Books/novel.epub")
        let found = try call("search_in_file", ["file": file, "query": "volcano"]).text
        let match = try #require(found.firstMatch(of: #/- part (\d+) of/#))
        let part = try #require(Int(match.1))
        #expect(part > 1)
        #expect(try call("read_pages", ["file": file, "from": part]).text.contains(" volcano "))
        #expect(try call("search_in_file", ["file": file, "query": "volcano", "from": part + 1]).text.contains("No passages"))
    }

    @Test func showsThePassagesWithMostOfTheWords() throws {
        let filler = String(repeating: "and so on ", count: 200)
        let db = try IndexDatabase(fileURL: indexURL)
        try db.save([record("/Books/essay.txt", content: "etna " + filler + "etna " + filler + "etna is a lyric crater " + filler + "etna")])
        db.close()
        let found = try call("search_library", ["query": "etna lyric crater", "passages": 1]).text
        #expect(found.contains("etna is a lyric crater"))
    }

    @Test func longAnswersAreCut() throws {
        let db = try IndexDatabase(fileURL: indexURL)
        try db.save((0..<30).map { record("/Books/\($0).txt", content: String(repeating: "etna and the usual words ", count: 1_000)) })
        db.close()
        let found = try call("search_library", ["query": "etna", "limit": 30, "passages": 10]).text
        #expect(found.utf16.count < LibraryConnector.mostText + 10_000)
        #expect(found.contains("because of the length"))
    }

    @Test func partsCoverTheWholeText() {
        for text in [String(repeating: "word ", count: 5_000), String(repeating: "👩‍👩‍👧", count: 3_000), "short", ""] {
            let whole = text as NSString
            let parts = LibraryConnector.parts(of: whole)
            #expect(parts.map { whole.substring(with: $0) }.joined() == text)
            #expect(parts.allSatisfy { (1...4_000).contains($0.length) })
        }
    }

    @Test func readsPages() throws {
        let file = try number(of: "/Books/Vesuvius at Home.pdf")
        let pages = try call("read_pages", ["file": file, "from": 2, "to": 9]).text
        #expect(pages.contains("--- PDF page 2, printed page ii ---\n(No text"))
        #expect(pages.contains("--- PDF page 3, printed page 36 ---\nShe reads the volcano\nas a place"))
        #expect(!pages.contains("Title"))
        #expect(try call("read_pages", ["file": file, "from": 4]).failed)
        #expect(try call("read_pages", ["file": file, "from": 0]).failed)
        let scan = try call("read_pages", ["file": try number(of: "/Books/scan.pdf"), "from": 1])
        #expect(scan.failed && scan.text.contains("OCR"))
    }

    // MARK: - Only the chosen folders

    @Test func otherFoldersAreOutOfReach() throws {
        let found = try call("search_library", ["query": "volcano"]).text
        #expect(found.hasPrefix("2 files match."))
        #expect(!found.contains("letter") && !found.contains("other.txt"))
        for path in ["/Private/letter.txt", "/Books 2/other.txt"] {
            let file = try number(of: path)
            for (tool, arguments) in [("read_pages", ["file": file, "from": 1]), ("search_in_file", ["file": file, "query": "volcano"])] as [(String, [String: Any])] {
                let refused = try call(tool, arguments)
                #expect(refused.failed && !refused.text.contains("volcano"))
            }
        }
    }

    @Test func withoutFoldersNothingIsSearched() throws {
        for folders in [[], ["${user_config.folders}"], [""]] {
            let none = LibraryConnector(folders: folders, indexURL: indexURL)
            let found = try call("search_library", ["query": "volcano"], to: none)
            #expect(found.failed && found.text.contains("No folders are chosen"))
        }
    }

    @Test func explainsMistakes() throws {
        #expect(try call("search_library", ["query": " "]).text == "query is missing")
        #expect(try call("search_library", ["query": "kafka OR -draft"]).failed)
        #expect(try call("search_library", ["query": "folder:reading"]).failed)
        #expect(try call("read_pages", ["file": "x", "from": 1]).text == "file has to be a whole number")
        let missing = LibraryConnector(folders: ["/Books"], indexURL: folder.appendingPathComponent("none.sqlite"))
        #expect(try call("search_library", ["query": "volcano"], to: missing).text.contains("no index yet"))
    }
}
