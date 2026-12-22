import AppKit

/// Keeps the cursor in the search box while you type.
///
/// While you type, the list changes (results arrive, excerpts and hit counts fill in), and
/// SwiftUI sometimes gives the keyboard to the table or the window as it updates. Whatever
/// takes it, this puts it back, with the cursor where it was, if it happens within two
/// seconds of a key press in the search box. A click, Tab, Esc, Return, the arrows or a ⌘/⌃
/// shortcut mean you moved the keyboard on purpose, so then nothing is put back.
extension WindowState {
    /// Called for every key press in this window, before shortcuts are looked at.
    func noteKey(_ event: NSEvent) {
        // Tab, Esc, Return, Enter, arrows, Home/End, Page Up/Down.
        let navigation: Set<UInt16> = [36, 76, 48, 53, 123, 124, 125, 126, 115, 119, 116, 121]
        guard !navigation.contains(event.keyCode),
              event.modifierFlags.isDisjoint(with: [.command, .control]) else {
            typingInSearch = nil
            return
        }
        // The keyboard was taken from the search box a moment ago (as the list updated, SwiftUI
        // hands it to the window): put it back now, before this key is handled, so it's typed
        // there instead of being lost.
        if !(nsWindow?.firstResponder is NSTextView), let typing = typingInSearch,
           Date.timeIntervalSinceReferenceDate - typing.time < 2,
           nsWindow?.firstResponder is NSTableView || nsWindow?.firstResponder === nsWindow {
            putBackInSearchBox(at: typing.range)
        }
        guard let editor = nsWindow?.firstResponder as? NSTextView else {   // the only text field here is the search box
            typingInSearch = nil
            return
        }
        typingInSearch = (Date.timeIntervalSinceReferenceDate, editor.selectedRange)
        // The key hasn't been typed yet: note where the cursor ends up.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.typingInSearch != nil,
                  let editor = self.nsWindow?.firstResponder as? NSTextView else { return }
            self.typingInSearch?.range = editor.selectedRange
        }
    }

    func watchFirstResponder() {
        firstResponderObservation = nsWindow?.observe(\.firstResponder, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.firstResponderChanged() }
        }
    }

    private func firstResponderChanged() {
        guard let typing = typingInSearch, Date.timeIntervalSinceReferenceDate - typing.time < 2,
              let window = nsWindow, window.attachedSheet == nil else { return }
        let responder = window.firstResponder
        // Taken by the table, the sidebar or the window itself (not by another text field).
        guard responder is NSTableView || responder === window else { return }
        // After SwiftUI has finished the update that took it.
        DispatchQueue.main.async { [weak self] in
            guard let self, let typing = self.typingInSearch,
                  Date.timeIntervalSinceReferenceDate - typing.time < 2,
                  let window = self.nsWindow, !(window.firstResponder is NSText) else { return }
            self.putBackInSearchBox(at: typing.range)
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
        typingInSearch = (Date.timeIntervalSinceReferenceDate, editor.selectedRange)
    }

    private func putBackInSearchBox(at range: NSRange) {
        guard let window = nsWindow, let field = searchField else { return }
        window.makeFirstResponder(field)
        if let editor = field.currentEditor() {
            let length = field.stringValue.utf16.count
            let location = min(range.location, length)
            editor.selectedRange = NSRange(location: location, length: min(range.length, length - location))
        }
    }
}
