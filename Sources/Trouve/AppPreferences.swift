import Foundation
import Observation

/// Settings shared by every window and every database: the layout of the preview,
/// recent searches and keyboard shortcuts. Remembered between launches.
@MainActor @Observable
final class AppPreferences {
    /// Preview under the file list (true) or to its right (false). Below is the default.
    var previewBelow = UserDefaults.standard.object(forKey: DefaultsKey.previewBelow) as? Bool ?? true {
        didSet { UserDefaults.standard.set(previewBelow, forKey: DefaultsKey.previewBelow) }
    }
    /// The file's details (name, kind, size, tags…) beside or under the preview.
    var showInfo = UserDefaults.standard.object(forKey: DefaultsKey.showInfo) as? Bool ?? true {
        didSet { UserDefaults.standard.set(showInfo, forKey: DefaultsKey.showInfo) }
    }
    /// Show files other than PDFs as their indexed text (true) or with Quick Look (false).
    var previewAsText = UserDefaults.standard.bool(forKey: DefaultsKey.previewAsText) {
        didSet { UserDefaults.standard.set(previewAsText, forKey: DefaultsKey.previewAsText) }
    }
    /// Text excerpts, with the search words highlighted, under each search result in the list.
    var showSearchExcerpts = UserDefaults.standard.object(forKey: DefaultsKey.showSearchExcerpts) as? Bool ?? true {
        didSet { UserDefaults.standard.set(showSearchExcerpts, forKey: DefaultsKey.showSearchExcerpts) }
    }
    /// The key that opens the quick search panel from any app (see QuickSearch.swift).
    var quickSearchKey = QuickSearchKey.saved() {
        didSet {
            UserDefaults.standard.set(quickSearchKey.rawValue, forKey: DefaultsKey.quickSearchKey)
            QuickSearchController.shared.applySetting()
        }
    }
    /// Newest first (see RecentSearches.swift).
    var recentSearches = UserDefaults.standard.stringArray(forKey: DefaultsKey.recentSearches) ?? [] {
        didSet { UserDefaults.standard.set(recentSearches, forKey: DefaultsKey.recentSearches) }
    }
    /// Keyboard shortcuts, as set in Settings ▸ Shortcuts.
    private(set) var shortcuts = ShortcutAction.loadSaved()

    // MARK: - Keyboard shortcuts (editing them in Settings)

    func shortcuts(for action: ShortcutAction) -> [Shortcut] {
        shortcuts[action] ?? []
    }

    /// Adds a shortcut to an action. If another action that's active at the same time
    /// already had it, it's taken away from that one. Returns a note to show, if any.
    func addShortcut(_ shortcut: Shortcut, to action: ShortcutAction) -> String? {
        guard !shortcuts(for: action).contains(shortcut) else { return nil }
        var notes: [String] = []
        for other in ShortcutAction.allCases
        where other != action && other.overlaps(action) && shortcuts(for: other).contains(shortcut) {
            shortcuts[other]?.removeAll { $0 == shortcut }
            notes.append("\(shortcut.display) was removed from “\(other.title)”.")
        }
        if action.scope == .menu { shortcuts[action] = [] }   // a menu item holds one shortcut
        shortcuts[action, default: []].append(shortcut)
        if let warning = shortcut.conflictWarning { notes.append(warning) }
        ShortcutAction.save(shortcuts)
        return notes.isEmpty ? nil : notes.joined(separator: " ")
    }

    func removeShortcut(_ shortcut: Shortcut, from action: ShortcutAction) {
        shortcuts[action]?.removeAll { $0 == shortcut }
        ShortcutAction.save(shortcuts)
    }

    func resetShortcuts() {
        UserDefaults.standard.removeObject(forKey: DefaultsKey.shortcuts)
        shortcuts = ShortcutAction.loadSaved()
    }
}
