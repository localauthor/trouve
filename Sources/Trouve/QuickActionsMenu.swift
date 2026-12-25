import AppKit
import SwiftUI
import TrouveCore
import UniformTypeIdentifiers

/// The "Quick Actions" submenu of a right-click: the Automator quick actions installed on this
/// Mac that take the files clicked, as in Finder. It comes with the divider that sets it apart
/// from what's above, and both are left out when there are none.
struct QuickActionsMenu: View {
    let urls: [URL]

    var body: some View {
        let actions = QuickActions.taking(urls)
        if !actions.isEmpty {
            Divider()
            Menu("Quick Actions") {
                ForEach(actions) { action in
                    Button(action.name) { QuickActions.run(action, on: urls) }
                }
            }
        }
    }
}

@MainActor
enum QuickActions {
    /// Yours, then those installed for everyone on this Mac.
    private static let folders = [
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Services"),
        URL(fileURLWithPath: "/Library/Services"),
    ]
    /// Menus are built often, so the folders are read at most every few seconds.
    private static var cache: (read: Date, actions: [QuickAction])?

    static func taking(_ urls: [URL]) -> [QuickAction] {
        let types = urls.map { url in
            (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType ?? .data
        }
        if cache.map({ Date().timeIntervalSince($0.read) > 5 }) ?? true {
            cache = (Date(), QuickAction.installed(in: folders))
        }
        return (cache?.actions ?? []).filter { $0.accepts(types) }
    }

    /// Runs it as Finder would, with the files as its input. macOS runs it in another process,
    /// so a slow action doesn't hold up the window.
    static func run(_ action: QuickAction, on urls: [URL]) {
        do {
            let task = try NSUserAutomatorTask(url: action.workflow)
            // Paths, not URLs: a script would get "file:///…%20…" addresses instead of files.
            task.execute(withInput: urls.map(\.path) as NSArray) { @Sendable _, error in
                guard let message = error?.localizedDescription else { return }
                Task { @MainActor in report(action.name, message) }
            }
        } catch {
            report(action.name, error.localizedDescription)
        }
    }

    private static func report(_ name: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = "“\(name)” didn’t finish"
        alert.informativeText = message
        alert.runModal()
    }
}
