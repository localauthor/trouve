import AppKit
import TrouveCore

/// Trouvé ▸ Check for Updates…: compares this copy's version with the newest release on
/// GitHub and says which it is. It runs only when chosen, never by itself, and downloads
/// nothing: the Download button opens the release's page in the browser.
@MainActor
enum UpdateCheck {
    private static var checking = false

    static func run() {
        guard !checking else { return }
        checking = true
        Task {
            defer { checking = false }
            // build.sh and release.sh put the version in the app's Info.plist.
            let text = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            guard let text, let current = Releases.Version(text) else {
                afterTask { show("Couldn’t check for updates", "This copy of Trouvé has no version number.") }
                return
            }
            do {
                let newest = try await newestRelease()
                if let newest, newest > current {
                    afterTask { offer(newest, current: current) }
                } else {
                    afterTask { show("Trouvé is up to date", "You have version \(current).") }
                }
            } catch {
                let message = error.localizedDescription
                afterTask { show("Couldn’t check for updates", message) }
            }
        }
    }

    private static func newestRelease() async throws -> Releases.Version? {
        var request = URLRequest(url: Releases.list, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Trouve", forHTTPHeaderField: "User-Agent")   // GitHub requires one
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Failure(status: status) }
        return try Releases.newest(in: data)
    }

    private struct Failure: LocalizedError {
        let status: Int
        var errorDescription: String? { "GitHub didn’t answer as expected (error \(status)). Try again later." }
    }

    private static func offer(_ newest: Releases.Version, current: Releases.Version) {
        let alert = NSAlert()
        alert.messageText = "Trouvé \(newest) is available"
        alert.informativeText = "You have version \(current). The download page also says what’s new."
        alert.addButton(withTitle: "Download")
        alert.addButton(withTitle: "Later").keyEquivalent = "\u{1b}"   // Esc
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(newest.page)
        }
    }

    private static func show(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        NSApp.activate()
        alert.runModal()
    }

    /// Shows an alert from the run loop rather than from inside the Task: a modal alert run
    /// there would hold up the app's other main-actor work until it's closed.
    private static func afterTask(_ body: @escaping @MainActor @Sendable () -> Void) {
        RunLoop.main.perform { MainActor.assumeIsolated(body) }
    }
}
