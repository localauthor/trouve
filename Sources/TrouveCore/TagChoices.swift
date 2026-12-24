/// The boxes in the Tags window (⌘T): each tag on, off or mixed (nil: only some of the files
/// have it), and which of them you changed. Only those are saved: what the window starts with
/// comes from the index, which may not know yet about a tag just added or removed in Finder.
public struct TagChoices: Equatable, Sendable {
    private let loaded: [String: Bool?]
    /// What you changed: the tags to add (true) and to take off (false).
    public private(set) var changes: [String: Bool] = [:]

    public init(_ loaded: [String: Bool?] = [:]) {
        self.loaded = loaded
    }

    public subscript(tag: String) -> Bool? {
        if let changed = changes[tag] { return changed }
        return loaded[tag] ?? false
    }

    /// A click on the box: mixed → on → off → on … Back to how it was isn't a change.
    public mutating func toggle(_ tag: String) {
        let on = self[tag] != true
        changes[tag] = loaded[tag] == .some(on) ? nil : on
    }

    /// A tag you typed: it's put on the files even if the index says they have it.
    public mutating func turnOn(_ tag: String) {
        changes[tag] = true
    }
}
