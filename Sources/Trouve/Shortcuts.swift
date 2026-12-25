import AppKit
import SwiftUI

/// One key combination, like ⌃N or ⌥⌘↓.
struct Shortcut: Codable, Hashable {
    /// The key: a single character ("n", "0") or a name ("down", "tab", "space"…).
    var key: String
    /// Which modifier keys are held (add the values together).
    var modifiers: Int

    static let command = 1, option = 2, control = 4, shift = 8

    init(_ key: String, _ modifiers: Int = 0) {
        self.key = key
        self.modifiers = modifiers
    }

    /// Reads the key combination from a key press. Returns nil for keys we can't use.
    init?(event: NSEvent) {
        if let name = Self.namedKeys[event.keyCode] {
            key = name
        } else if let typed = event.charactersIgnoringModifiers?.lowercased(),
                  typed.count == 1,
                  let scalar = typed.unicodeScalars.first,
                  scalar.value > 32 {
            key = typed
        } else {
            return nil
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var held = 0
        if flags.contains(.command) { held |= Self.command }
        if flags.contains(.option) { held |= Self.option }
        if flags.contains(.control) { held |= Self.control }
        if flags.contains(.shift) { held |= Self.shift }
        modifiers = held
    }

    /// How the shortcut is shown, e.g. "⌥⌘↓".
    var display: String {
        var text = ""
        if modifiers & Self.control != 0 { text += "⌃" }
        if modifiers & Self.option != 0 { text += "⌥" }
        if modifiers & Self.shift != 0 { text += "⇧" }
        if modifiers & Self.command != 0 { text += "⌘" }
        return text + (Self.symbols[key] ?? key.uppercased())
    }

    /// A warning if macOS or a menu already uses this combination.
    var conflictWarning: String? {
        switch (key, modifiers) {
        case ("up", Self.control), ("down", Self.control), ("left", Self.control), ("right", Self.control):
            return "macOS normally uses \(display) for Mission Control or switching desktops, so Trouvé may never see it."
        case ("tab", Self.command), ("q", Self.command), ("w", Self.command), ("h", Self.command), ("m", Self.command):
            return "\(display) is a standard macOS shortcut and may not reach Trouvé."
        case ("f", Self.command), ("o", Self.command), ("y", Self.command), (",", Self.command), ("r", Self.command | Self.shift), ("r", Self.command),
             ("u", Self.control):
            return "\(display) is also a menu shortcut; your setting takes priority over the menu."
        default:
            return nil
        }
    }

    /// The same combination for a menu item's `.keyboardShortcut`. Nil for keys a menu can't take.
    var menuShortcut: KeyboardShortcut? {
        let equivalent: KeyEquivalent
        switch key {
        case "up": equivalent = .upArrow
        case "down": equivalent = .downArrow
        case "left": equivalent = .leftArrow
        case "right": equivalent = .rightArrow
        case "tab": equivalent = .tab
        case "space": equivalent = .space
        case "return": equivalent = .return
        case "delete": equivalent = .delete
        case "forwarddelete": equivalent = .deleteForward
        case "escape": equivalent = .escape
        case "home": equivalent = .home
        case "end": equivalent = .end
        case "pageup": equivalent = .pageUp
        case "pagedown": equivalent = .pageDown
        default:
            guard key.count == 1, let character = key.first else { return nil }
            equivalent = KeyEquivalent(character)
        }
        var flags: EventModifiers = []
        if modifiers & Self.command != 0 { flags.insert(.command) }
        if modifiers & Self.option != 0 { flags.insert(.option) }
        if modifiers & Self.control != 0 { flags.insert(.control) }
        if modifiers & Self.shift != 0 { flags.insert(.shift) }
        return KeyboardShortcut(equivalent, modifiers: flags)
    }

    /// Keys identified by their position on the keyboard rather than the letter they type.
    private static let namedKeys: [UInt16: String] = [
        126: "up", 125: "down", 123: "left", 124: "right",
        48: "tab", 49: "space", 36: "return", 76: "return", 51: "delete", 117: "forwarddelete",
        53: "escape", 115: "home", 119: "end", 116: "pageup", 121: "pagedown",
        122: "f1", 120: "f2", 99: "f3", 118: "f4", 96: "f5", 97: "f6",
        98: "f7", 100: "f8", 101: "f9", 109: "f10", 103: "f11", 111: "f12"
    ]

    private static let symbols: [String: String] = [
        "up": "↑", "down": "↓", "left": "←", "right": "→", "tab": "⇥", "space": "Space",
        "return": "↩", "delete": "⌫", "forwarddelete": "⌦", "escape": "⎋",
        "home": "↖", "end": "↘", "pageup": "⇞", "pagedown": "⇟"
    ]
}

/// Everything you can give a keyboard shortcut in Settings ▸ Shortcuts.
enum ShortcutAction: String, CaseIterable, Codable, Identifiable {
    // In the sidebar
    case folderDown, folderUp, unfold, fold, unfoldAll, foldAll
    // Anywhere in the window
    case parentFolder, nextFolder, previousFolder, allFiles, focusSidebar, focusList, nextPane, previousPane
    // In the file list
    case nextFile, previousFile, quickLook, rename, trash
    // Menu items (View menu): one shortcut each
    case toggleSidebar, showInfo, readingView

    var id: String { rawValue }

    /// Where the shortcut works.
    enum Scope { case sidebar, list, window, menu }

    var scope: Scope {
        switch self {
        case .folderDown, .folderUp, .unfold, .fold, .unfoldAll, .foldAll: return .sidebar
        case .nextFile, .previousFile, .quickLook, .rename, .trash: return .list
        case .toggleSidebar, .showInfo, .readingView: return .menu
        default: return .window
        }
    }

    var title: String {
        switch self {
        case .folderDown: return "Next folder"
        case .folderUp: return "Previous folder"
        case .unfold: return "Unfold folder (again: go into it)"
        case .fold: return "Fold folder (again: go to its parent)"
        case .unfoldAll: return "Unfold everything inside"
        case .foldAll: return "Fold everything inside"
        case .parentFolder: return "Go to parent folder"
        case .nextFolder: return "Next folder"
        case .previousFolder: return "Previous folder"
        case .allFiles: return "Go to All Files"
        case .focusSidebar: return "Move to sidebar"
        case .focusList: return "Move to file list"
        case .nextPane: return "Move to next pane (sidebar → list → search)"
        case .previousPane: return "Move to previous pane"
        case .nextFile: return "Next file (↓ always works too)"
        case .previousFile: return "Previous file (↑ always works too)"
        case .quickLook: return "Quick Look"
        case .rename: return "Rename"
        case .trash: return "Move to Trash"
        case .toggleSidebar: return "Show / Hide Sidebar"
        case .showInfo: return "Show / Hide Info"
        case .readingView: return "Reading View"
        }
    }

    var defaultShortcuts: [Shortcut] {
        let cmd = Shortcut.command, opt = Shortcut.option, ctrl = Shortcut.control, shift = Shortcut.shift
        switch self {
        case .folderDown: return [Shortcut("down"), Shortcut("n", ctrl)]
        case .folderUp: return [Shortcut("up"), Shortcut("p", ctrl)]
        case .unfold: return [Shortcut("right"), Shortcut("f", ctrl)]
        case .fold: return [Shortcut("left"), Shortcut("b", ctrl)]
        case .unfoldAll: return [Shortcut("right", opt)]
        case .foldAll: return [Shortcut("left", opt)]
        case .parentFolder: return [Shortcut("up", cmd)]
        case .nextFolder: return [Shortcut("down", opt | cmd)]
        case .previousFolder: return [Shortcut("up", opt | cmd)]
        case .allFiles: return [Shortcut("0", cmd)]
        case .focusSidebar: return [Shortcut("1", cmd)]
        case .focusList: return [Shortcut("2", cmd)]
        case .nextPane: return [Shortcut("tab")]
        case .previousPane: return [Shortcut("tab", shift)]
        case .nextFile: return [Shortcut("n", ctrl)]
        case .previousFile: return [Shortcut("p", ctrl)]
        case .quickLook: return [Shortcut("space")]
        case .rename: return [Shortcut("return")]
        case .trash: return [Shortcut("delete", cmd)]
        case .toggleSidebar: return [Shortcut("s", ctrl | opt)]
        case .showInfo: return [Shortcut("i", ctrl | opt)]
        case .readingView: return [Shortcut("r", ctrl | opt)]
        }
    }

    /// The sections shown in Settings.
    static let groups: [(title: String, actions: [ShortcutAction])] = [
        ("Folders (when the sidebar is active)", [.folderDown, .folderUp, .unfold, .fold, .unfoldAll, .foldAll]),
        ("Anywhere in the window", [.parentFolder, .nextFolder, .previousFolder, .allFiles,
                                    .focusSidebar, .focusList, .nextPane, .previousPane]),
        ("File list (when the list is active)", [.nextFile, .previousFile, .quickLook, .rename, .trash]),
        ("View menu (one shortcut each)", [.toggleSidebar, .showInfo, .readingView])
    ]

    /// Can two actions be active at the same moment? (Then they can't share a shortcut.)
    func overlaps(_ other: ShortcutAction) -> Bool {
        scope == other.scope || scope == .window || other.scope == .window || scope == .menu || other.scope == .menu
    }

    /// Does this action respond in `pane`? While you type in the search box (or work in
    /// a PDF), only ⌘ shortcuts and Tab are taken, so ⌃F, ⌃B, arrows etc. keep working there.
    func isActive(in pane: WindowState.Pane, for shortcut: Shortcut) -> Bool {
        switch scope {
        case .sidebar: return pane == .sidebar
        case .list: return pane == .list
        case .menu: return false   // handled by the menu bar, not by KeyboardRouter
        case .window:
            let typingArea = pane == .search || pane == .preview
            return !typingArea || shortcut.modifiers & Shortcut.command != 0 || shortcut.key == "tab"
        }
    }

    // MARK: - Saving

    static func loadSaved() -> [ShortcutAction: [Shortcut]] {
        var result = Dictionary(uniqueKeysWithValues: allCases.map { ($0, $0.defaultShortcuts) })
        if let data = UserDefaults.standard.data(forKey: DefaultsKey.shortcuts),
           let saved = try? JSONDecoder().decode([String: [Shortcut]].self, from: data) {
            for (name, shortcuts) in saved {
                if let action = ShortcutAction(rawValue: name) { result[action] = shortcuts }
            }
        }
        return result
    }

    static func save(_ shortcuts: [ShortcutAction: [Shortcut]]) {
        let byName = Dictionary(uniqueKeysWithValues: shortcuts.map { ($0.key.rawValue, $0.value) })
        UserDefaults.standard.set(try? JSONEncoder().encode(byName), forKey: DefaultsKey.shortcuts)
    }
}

/// Watches every key press in our windows and runs the matching action.
@MainActor
final class KeyboardRouter {
    static let shared = KeyboardRouter()
    private var monitor: Any?
    private var mouseMonitor: Any?

    func install() {
        guard monitor == nil else { return }
        // A click means you moved the keyboard yourself (see SearchTypingGuard.swift).
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
            MainActor.assumeIsolated {
                let state = AppModel.shared.windowState(for: event.window)
                state?.typing = nil
                state?.endRenameOnClick(event)
            }
            return event
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Local monitors are called on the main thread.
            let used = MainActor.assumeIsolated { self?.handle(event) ?? false }
            return used ? nil : event   // nil = "we used this key press"
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        let model = AppModel.shared
        guard let state = model.windowState(for: event.window),   // not in Settings or other windows
              event.window?.attachedSheet == nil else { return false }   // not while a sheet is open
        state.noteKey(event)
        // Editing a file's name: its keys are its own (only ⌘ shortcuts still work).
        if state.isTypingName && !event.modifierFlags.contains(.command) { return false }
        guard let shortcut = Shortcut(event: event) else { return false }

        let pane = state.currentPane()
        if pane == .search, state.handleSearchBoxKey(event) { return true }
        if state.handlePreviewScrollKey(shortcut, from: pane) { return true }
        for action in ShortcutAction.allCases
        where action.isActive(in: pane, for: shortcut) && model.preferences.shortcuts(for: action).contains(shortcut) {
            if state.perform(action, from: pane) { return true }
        }
        return false
    }
}
