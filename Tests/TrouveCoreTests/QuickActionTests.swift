import Foundation
import Testing
import UniformTypeIdentifiers
@testable import TrouveCore

@Suite struct QuickActionTests {
    /// Writes a workflow with this service entry, as Automator does.
    private func workflow(_ name: String, in folder: URL, service: [String: Any]) throws {
        let contents = folder.appendingPathComponent("\(name).workflow/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: ["NSServices": [service]],
                                                      format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
    }

    @Test func listsOnlyThoseThatTakeFiles() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuickActionTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let finder = ["NSApplicationIdentifier": "com.apple.finder"]
        try workflow("b", in: folder, service: ["NSMenuItem": ["default": "Scale"],
                                                "NSSendFileTypes": ["public.image"]])
        try workflow("a", in: folder, service: ["NSSendFileTypes": ["com.adobe.pdf"], "NSRequiredContext": finder])
        try workflow("Text", in: folder, service: ["NSSendTypes": ["public.utf8-plain-text"]])
        try workflow("No input", in: folder, service: [:])
        try workflow("Mail only", in: folder, service: ["NSSendFileTypes": ["public.item"],
                                                        "NSRequiredContext": ["NSApplicationIdentifier": "com.apple.mail"]])

        let actions = QuickAction.installed(in: [folder, folder.appendingPathComponent("missing")])
        #expect(actions.map(\.name) == ["a", "Scale"])
    }

    @Test func mustTakeEveryFile() {
        let action = QuickAction(name: "Scale", workflow: URL(fileURLWithPath: "/x.workflow"),
                                 fileTypes: ["public.image"])
        #expect(action.accepts([.png, .jpeg]))
        #expect(!action.accepts([.png, .pdf]))
        #expect(!action.accepts([]))
    }
}
