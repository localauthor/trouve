import Foundation
import UniformTypeIdentifiers

/// An Automator quick action installed on this Mac: a ".workflow" in a Services folder.
/// Trouvé ships none; it offers whatever the person has made or installed.
public struct QuickAction: Identifiable, Equatable, Sendable {
    public let name: String
    public let workflow: URL
    /// The kinds of file it takes, as type identifiers ("com.adobe.pdf", "public.folder").
    public let fileTypes: [String]

    public var id: URL { workflow }

    public init(name: String, workflow: URL, fileTypes: [String]) {
        self.name = name
        self.workflow = workflow
        self.fileTypes = fileTypes
    }

    /// Reads one workflow's Info.plist. Nil for those Finder wouldn't offer on a file: ones
    /// that take text or nothing, and ones made for another app.
    public init?(workflow: URL) {
        guard let data = try? Data(contentsOf: workflow.appendingPathComponent("Contents/Info.plist")),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let service = (plist["NSServices"] as? [[String: Any]])?.first,
              let types = service["NSSendFileTypes"] as? [String], !types.isEmpty
        else { return nil }
        let app = (service["NSRequiredContext"] as? [String: Any])?["NSApplicationIdentifier"] as? String
        guard app == nil || app == "com.apple.finder" else { return nil }
        let title = (service["NSMenuItem"] as? [String: Any])?["default"] as? String
        self.init(name: title ?? workflow.deletingPathExtension().lastPathComponent,
                  workflow: workflow, fileTypes: types)
    }

    /// Whether it takes every one of these.
    public func accepts(_ types: [UTType]) -> Bool {
        !types.isEmpty && types.allSatisfy { type in
            fileTypes.contains { taken in
                type.identifier == taken || UTType(taken).map(type.conforms(to:)) == true
            }
        }
    }

    /// The quick actions in these folders, by name.
    public static func installed(in folders: [URL]) -> [QuickAction] {
        folders.flatMap { folder in
            (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        }
        .filter { $0.pathExtension == "workflow" }
        .compactMap(QuickAction.init(workflow:))
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
