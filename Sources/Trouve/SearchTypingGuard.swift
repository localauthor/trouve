import AppKit

/// The text field you're typing in: the search box, the find box above the preview, or a comment.
struct Typing {
    /// When you last pressed a key in it.
    var time = Date.timeIntervalSinceReferenceDate
    weak var field: NSTextField?
    /// Where the cursor was.
    var range: NSRange

    var isRecent: Bool { Date.timeIntervalSinceReferenceDate - time < 2 }
}

/// Keeps the cursor in the text field while you type.
///
/// While you type, the list changes (results arrive, excerpts and hit counts fill in), and
/// SwiftUI sometimes gives the keyboard to the table or the window as it updates. Whatever
/// takes it, this puts it back, with the cursor where it was, if it happens within two
/// seconds of a key press in the field. A click, Tab, Esc, Return, the arrows or a ⌘/⌃
/// shortcut mean you moved the keyboard on purpose, so then nothing is put back.
extension WindowState {
    /// Called for every key press in this window, before shortcuts are looked at.
    func noteKey(_ event: NSEvent) {
        // Tab, Esc, Return, Enter, arrows, Home/End, Page Up/Down.
        let navigation: Set<UInt16> = [36, 76, 48, 53, 123, 124, 125, 126, 115, 119, 116, 121]
        guard !navigation.contains(event.keyCode),
              event.modifierFlags.isDisjoint(with: [.command, .control]) else {
            typing = nil
            return
        }
        // The keyboard was taken from the field a moment ago (as the list updated, SwiftUI
        // hands it to the window): put it back now, before this key is handled, so it's typed
        // there instead of being lost.
        if !(nsWindow?.firstResponder is NSTextView), let typing, typing.isRecent,
           nsWindow?.firstResponder is NSTableView || nsWindow?.firstResponder === nsWindow {
            putBack(typing)
        }
        // A text field is typed in through an editor it shares with the window's other fields.
        guard let editor = nsWindow?.firstResponder as? NSTextView, let field = editor.delegate as? NSTextField else {
            typing = nil
            return
        }
        typing = Typing(field: field, range: editor.selectedRange)
        // The key hasn't been typed yet: note where the cursor ends up.
        DispatchQueue.main.async { [weak self] in
            guard let self, let editor = self.typing?.field?.currentEditor() else { return }
            self.typing?.range = editor.selectedRange
        }
    }

    func watchFirstResponder() {
        firstResponderObservation = nsWindow?.observe(\.firstResponder, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.firstResponderChanged() }
        }
    }

    private func firstResponderChanged() {
        guard let typing, typing.isRecent,
              let window = nsWindow, window.attachedSheet == nil else { return }
        let responder = window.firstResponder
        // Taken by the table, the sidebar or the window itself (not by another text field).
        guard responder is NSTableView || responder === window else { return }
        // After SwiftUI has finished the update that took it.
        DispatchQueue.main.async { [weak self] in
            guard let self, let typing = self.typing, typing.isRecent,
                  let window = self.nsWindow, !(window.firstResponder is NSText) else { return }
            self.putBack(typing)
        }
    }

    /// Puts the keyboard in the search box, with its text selected (as ⌘F does in other apps).
    func focusSearchField() {
        // In the toolbar's » menu the box has no window: lay the toolbar out again, then look once more.
        guard let field = searchField else { return }
        guard let window = field.window else {
            refreshToolbar()
            DispatchQueue.main.async { [weak self] in
                if self?.searchField?.window != nil { self?.focusSearchField() } else { NSSound.beep() }
            }
            return
        }
        window.makeFirstResponder(field)
        guard let editor = field.currentEditor() else { return }
        editor.selectAll(nil)
        // As if you had typed there: if the list updates now and takes the keyboard, it's put back.
        typing = Typing(field: field, range: editor.selectedRange)
    }

    private func putBack(_ typing: Typing) {
        // (Its file may no longer be the one shown, and a comment's field gone with it.)
        guard let window = nsWindow, let field = typing.field, field.window === window else { return }
        window.makeFirstResponder(field)
        if let editor = field.currentEditor() {
            let length = field.stringValue.utf16.count
            let location = min(typing.range.location, length)
            editor.selectedRange = NSRange(location: location, length: min(typing.range.length, length - location))
        }
    }
}
