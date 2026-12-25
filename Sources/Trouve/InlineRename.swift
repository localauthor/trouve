import AppKit
import SwiftUI
import TrouveCore

/// A rename under way: the file's name is being edited where it is, in the list or under its
/// cover. What's typed is kept here, so it survives a list that rebuilds while you type.
@MainActor
final class Renaming {
    let item: FileItem
    /// The part you edit, and the extension, which stays as it is.
    let name: RenamedName
    var typed: String
    /// Whether the field has had the keyboard (the name is selected only the first time).
    var started = false
    /// The field on screen.
    weak var field: NSTextField?

    init(item: FileItem) {
        let values = try? item.url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        self.item = item
        name = RenamedName(item.name, isFolder: values?.isDirectory == true && values?.isPackage != true)
        typed = name.base
    }
}

extension WindowState {
    /// Ends the rename under way, if there is one, renaming the file unless `commit` is false.
    func endRename(commit: Bool) {
        guard let edit = renaming else { return }
        renaming = nil
        // The keyboard goes back to the list, if the field still has it.
        if let field = edit.field, field.currentEditor() != nil {
            var view = field.superview
            while let current = view, !(current is NSTableView) { view = current.superview }
            field.window?.makeFirstResponder(view)
            if view == nil { requestFocus(.list) }   // the cover grid
        }
        if commit { rename(edit.item, to: edit.name.name(with: edit.typed)) }
    }

    /// A click anywhere but in the name being edited renames the file, as in Finder.
    func endRenameOnClick(_ event: NSEvent) {
        guard let field = renaming?.field, field.window === event.window,
              !field.bounds.contains(field.convert(event.locationInWindow, from: nil)) else { return }
        endRename(commit: true)
    }

    /// Whether the keyboard is in the name being edited.
    var isTypingName: Bool { renaming?.field?.currentEditor() != nil }
}

/// The name in a text field, with the extension beside it. Return or Tab renames; Esc doesn't.
struct RenameField: View {
    let edit: Renaming
    let state: WindowState   // passed in: table cells mustn't read the environment

    var body: some View {
        HStack(spacing: 2) {
            NameEditor(edit: edit, state: state)
            if let ending = edit.name.ending {
                Text(verbatim: ".\(ending)").foregroundStyle(.secondary).fixedSize()
            }
        }
    }
}

private struct NameEditor: NSViewRepresentable {
    let edit: Renaming
    let state: WindowState

    func makeNSView(context: Context) -> NameTextField {
        let field = NameTextField(string: edit.typed)
        field.edit = edit
        field.delegate = context.coordinator
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.isBordered = true
        field.isBezeled = false
        field.lineBreakMode = .byClipping
        field.cell?.isScrollable = true
        field.setAccessibilityLabel("Name")
        edit.field = field
        return field
    }

    func updateNSView(_ field: NameTextField, context: Context) {}

    /// As wide as the room it's given.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NameTextField, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 200, height: nsView.intrinsicContentSize.height)
    }

    func makeCoordinator() -> Coordinator { Coordinator(edit: edit, state: state) }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        let edit: Renaming
        let state: WindowState
        init(edit: Renaming, state: WindowState) {
            self.edit = edit
            self.state = state
        }

        func controlTextDidChange(_ note: Notification) {
            if let field = note.object as? NSTextField { edit.typed = field.stringValue }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)),
                 #selector(NSResponder.insertBacktab(_:)):
                state.endRename(commit: true)
            case #selector(NSResponder.cancelOperation(_:)):
                state.endRename(commit: false)
            default:
                return false
            }
            return true
        }

        /// The field lost the keyboard by some other way than the ones above.
        func controlTextDidEndEditing(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            DispatchQueue.main.async { [edit, state] in
                // Not if the rename is over, or the list was rebuilt (the new field takes over).
                guard state.renaming === edit, let window = field.window,
                      field.currentEditor() == nil, window.attachedSheet == nil else { return }
                if window.firstResponder is NSText {
                    state.endRename(commit: true)   // you went to another text field
                } else {
                    window.makeFirstResponder(field)   // the list took it as it updated
                }
            }
        }
    }
}

/// Takes the keyboard when it appears, with the whole name selected.
private final class NameTextField: NSTextField {
    var edit: Renaming?
    /// Undo for the typing alone, so none of it is left on the window's list afterwards,
    /// ahead of the rename itself.
    private let typingUndo = UndoManager()

    @objc func undoManager(for view: NSTextView) -> UndoManager? { typingUndo }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let edit = self.edit, let window = self.window else { return }
            window.makeFirstResponder(self)
            guard let editor = self.currentEditor() else { return }
            // Back after the list was rebuilt: go on where you were, at the end.
            if edit.started { editor.selectedRange = NSRange(location: editor.string.utf16.count, length: 0) }
            else { editor.selectAll(nil) }
            edit.started = true
        }
    }
}
