import Foundation

/// Saves under way in the background (highlights and notes, Finder comments). Quitting waits
/// for them, so nothing you just did is lost (see AppDelegate).
@MainActor
final class PendingSaves {
    static let shared = PendingSaves()
    private var saves: [UUID: Task<Void, Never>] = [:]

    var isEmpty: Bool { saves.isEmpty }

    @discardableResult
    func run(_ save: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let id = UUID()
        let task = Task {
            await save()
            saves[id] = nil
        }
        saves[id] = task
        return task
    }

    /// Returns once every save is done, also those that start meanwhile.
    func finish() async {
        while let save = saves.values.first { await save.value }
    }
}
