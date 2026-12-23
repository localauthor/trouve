import PDFKit
import SwiftUI
import TrouveCore

/// The colours a highlight can be.
enum HighlightColor: String, CaseIterable {
    case yellow, green, blue, pink

    var title: String { rawValue.capitalized }

    var components: [Double] {
        switch self {
        case .yellow: [1.0, 0.89, 0.29]
        case .green: [0.6, 0.88, 0.47]
        case .blue: [0.55, 0.78, 1.0]
        case .pink: [1.0, 0.62, 0.78]
        }
    }

    var color: NSColor { NSColor(srgbRed: components[0], green: components[1], blue: components[2], alpha: 1) }

    /// The colour new highlights get: the one last picked.
    static var current: HighlightColor {
        get { UserDefaults.standard.string(forKey: "highlightColor").flatMap(HighlightColor.init) ?? .yellow }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "highlightColor") }
    }
}

/// Highlights and notes in the preview's PDF: shown at once, saved into the file in the
/// background by `PDFUpdate` (which appends them, and checks the result before it replaces
/// the file). If saving fails, the change is taken back and the reason shown.
///
/// The file is watched: when another app (PDF Expert) saves it, the preview reloads, staying
/// where it was.
@MainActor
final class PDFMarks {
    private weak var view: TrouvePDFView?

    /// Whether the PDF in the view can be changed.
    enum Editability: Equatable {
        case checking
        case editable
        case refused(String)
    }
    private(set) var editability = Editability.checking

    private var url: URL?
    /// The file as Trouvé last read or saved it, to tell another app's saves from its own.
    private var known: PDFUpdate.Fingerprint?
    /// The last save: each waits for the one before.
    private var lastSave: Task<Void, Never>?
    private var saving = 0
    /// Counts the changes made in the view, so a reload that read the file before a change
    /// was made can tell, and not hide it.
    private var changesMade = 0
    private var watcher: DispatchSourceFileSystemObject?
    private var checkAfterEvent: DispatchWorkItem?
    private var notePopover: NSPopover?

    init(view: TrouvePDFView) {
        self.view = view
    }

    // MARK: The document

    /// A different PDF is in the view.
    func documentChanged() {
        let url = view?.document?.documentURL
        guard url != self.url else { return }
        self.url = url
        editability = .checking
        known = nil
        stopWatching()
        notePopover?.close()
        guard let url else { return }
        check(url)
        watch(url)
    }

    private func check(_ url: URL) {
        Task {
            let (refusal, fingerprint) = await Task.detached(priority: .utility) {
                (PDFUpdate.refusal(for: url), PDFUpdate.Fingerprint(url))
            }.value
            guard self.url == url else { return }
            editability = refusal.map(Editability.refused) ?? .editable
            known = fingerprint
        }
    }

    /// Opens the file again (another app changed it), keeping the page and place in view.
    func reload() {
        guard let url, let view else { return }
        let changesBefore = changesMade
        Task {
            let opened = await Task.detached(priority: .userInitiated) {
                (PDFBox(document: PDFDocument(url: url)), PDFUpdate.Fingerprint(url))
            }.value
            guard self.url == url, let document = opened.0.document, let old = view.document else { return }
            // A change made (or still being saved) since the file was read isn't in what was
            // read: showing it would hide the change. Read it again once the saves are done.
            guard saving == 0, changesMade == changesBefore else {
                reloadAfterSaves()
                return
            }
            // Where the view is: the page in the middle and the point at its top left.
            let corner = NSPoint(x: view.bounds.minX, y: view.bounds.maxY)
            let page = view.page(for: corner, nearest: true)
            let index = page.map { old.index(for: $0) } ?? 0
            let point = page.map { view.convert(corner, to: $0) } ?? .zero
            view.replaceDocument(document)
            if let page = document.page(at: min(index, document.pageCount - 1)) {
                view.go(to: PDFDestination(page: page, at: point))   // not a jump to go back from
            }
            known = opened.1
            check(url)
        }
    }

    /// Reloads once every save under way has finished.
    private func reloadAfterSaves() {
        let pending = lastSave
        let url = url
        Task {
            await pending?.value
            guard self.url == url else { return }
            if saving == 0 { reload() } else { reloadAfterSaves() }
        }
    }

    // MARK: Watching the file

    private func watch(_ url: URL) {
        let descriptor = open(url.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor,
                                                               eventMask: [.write, .extend, .delete, .rename], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.fileEvent() }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        watcher = source
    }

    private func stopWatching() {
        watcher?.cancel()
        watcher = nil
        checkAfterEvent?.cancel()
    }

    /// The file was written, or replaced (a safe save swaps in a new file, so watch that).
    private func fileEvent() {
        checkAfterEvent?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let url = self.url else { return }
                self.stopWatching()
                self.watch(url)
                guard self.saving == 0, self.known != PDFUpdate.Fingerprint(url),
                      FileManager.default.fileExists(atPath: url.path) else { return }
                self.reload()
            }
        }
        checkAfterEvent = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    // MARK: Changes

    /// Highlights the selected text, on each page it's on.
    func highlightSelection(_ color: HighlightColor = .current) {
        guard let view, let document = view.document, let selection = view.currentSelection,
              !(selection.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { NSSound.beep(); return }
        guard canChange() else { return }
        HighlightColor.current = color
        let author = NSFullUserName()
        for page in selection.pages {
            let lines = selection.selectionsByLine()
                .filter { $0.pages.first === page }
                .map { $0.bounds(for: page) }
                .filter { $0.width > 0.5 && $0.height > 0.5 }
            guard let first = lines.first else { continue }
            let bounds = lines.dropFirst().reduce(first) { $0.union($1) }
            let name = UUID().uuidString
            let annotation = PDFAnnotation(bounds: bounds, forType: .highlight, withProperties: nil)
            annotation.color = color.color
            // Each line's corners (top left, top right, bottom left, bottom right), from the annotation's corner.
            annotation.quadrilateralPoints = lines.flatMap { line in
                [NSPoint(x: line.minX, y: line.maxY), NSPoint(x: line.maxX, y: line.maxY),
                 NSPoint(x: line.minX, y: line.minY), NSPoint(x: line.maxX, y: line.minY)]
                    .map { NSValue(point: NSPoint(x: $0.x - bounds.minX, y: $0.y - bounds.minY)) }
            }
            annotation.setValue(name, forAnnotationKey: Self.nameKey)
            annotation.userName = author
            page.addAnnotation(annotation)
            save(.addHighlight(page: document.index(for: page), lines: lines, color: color.components, author: author, name: name)) {
                page.removeAnnotation(annotation)
            }
        }
        view.clearSelection()
    }

    /// Opens the note editor for a new note at `point` (in the view).
    func addNote(at point: NSPoint) {
        guard let view, let document = view.document, let page = view.page(for: point, nearest: true), canChange() else { return }
        let spot = view.convert(point, to: page)
        showNoteEditor(text: "", title: "New Note", at: NSRect(origin: point, size: .zero), canDelete: false) { [weak self] text in
            guard let self, !text.isEmpty else { return }
            let name = UUID().uuidString
            let note = PDFAnnotation(bounds: NSRect(x: spot.x, y: spot.y - 20, width: 20, height: 20), forType: .text, withProperties: nil)
            note.contents = text
            note.iconType = .comment
            note.color = NSColor(srgbRed: 1, green: 0.86, blue: 0.2, alpha: 1)
            note.userName = NSFullUserName()
            note.setValue(name, forAnnotationKey: Self.nameKey)
            page.addAnnotation(note)
            self.save(.addNote(page: document.index(for: page), point: spot, text: text, author: NSFullUserName(), name: name)) {
                page.removeAnnotation(note)
            }
        } delete: {}
    }

    /// Opens the note editor for a highlight's or note's text.
    func editNote(of annotation: PDFAnnotation) {
        guard let view, let page = annotation.page, let document = view.document, canChange() else { return }
        let isNote = annotation.type == "Text"
        let old = annotation.contents ?? ""
        showNoteEditor(text: old, title: isNote ? "Note" : "Note on Highlight", at: view.convert(annotation.bounds, from: page),
                       canDelete: isNote || !old.isEmpty) { [weak self] text in
            guard let self, text != old else { return }
            if isNote && text.isEmpty { self.remove(annotation); return }
            let mark = Self.mark(annotation)
            annotation.contents = text
            self.save(.setText(page: document.index(for: page), mark: mark, text: text)) { annotation.contents = old }
        } delete: { [weak self] in
            guard let self else { return }
            if isNote {
                self.remove(annotation)
            } else {
                let mark = Self.mark(annotation)
                annotation.contents = nil
                self.save(.setText(page: document.index(for: page), mark: mark, text: "")) { annotation.contents = old }
            }
        }
    }

    /// Takes a highlight or note out of the PDF (with its pop-up, if it has one).
    func remove(_ annotation: PDFAnnotation) {
        guard let view, let page = annotation.page, let document = view.document, canChange() else { return }
        let mark = Self.mark(annotation)
        let popup = annotation.popup
        page.removeAnnotation(annotation)
        if let popup { page.removeAnnotation(popup) }
        save(.remove(page: document.index(for: page), mark: mark)) {
            page.addAnnotation(annotation)
            if let popup { page.addAnnotation(popup) }
        }
    }

    /// Saves one change; if that fails, `undo` takes it back in the view and the reason shows.
    private func save(_ edit: PDFEdit, undo: @escaping () -> Void) {
        guard let url else { undo(); return }
        let previous = lastSave
        saving += 1
        changesMade += 1
        lastSave = Task {
            await previous?.value
            let expected = known
            let outcome = await Task.detached(priority: .userInitiated) { () -> (problem: PDFUpdate.Problem?, changedFirst: Bool, now: PDFUpdate.Fingerprint) in
                let before = PDFUpdate.Fingerprint(url)
                do {
                    try PDFUpdate.apply(edit, to: url, backups: PDFBackups())
                    return (nil, before != expected, PDFUpdate.Fingerprint(url))
                } catch {
                    return (error as? PDFUpdate.Problem ?? .io("\(error)"), before != expected, PDFUpdate.Fingerprint(url))
                }
            }.value
            saving -= 1
            guard self.url == url else { return }
            known = outcome.now
            if let problem = outcome.problem {
                undo()
                Self.show(problem.message)
                if problem == .markNotFound { reload() }
            } else if outcome.changedFirst {
                reload()   // another app's changes are in the file too: show them
            }
        }
    }

    /// Whether this PDF may be changed; if not, says why. The first change ever is explained first.
    private func canChange() -> Bool {
        switch editability {
        case .checking:
            NSSound.beep()
            return false
        case .refused(let why):
            Self.show(PDFUpdate.Problem.cantEdit(why).message)
            return false
        case .editable:
            break
        }
        let key = "pdfMarksExplained"
        guard !UserDefaults.standard.bool(forKey: key) else { return true }
        let alert = NSAlert()
        alert.messageText = "Highlights and notes are saved into the PDF"
        alert.informativeText = """
            They’re added to the end of the file, as PDF Expert adds them, so other apps show them \
            too. Nothing already in the PDF is changed. Before Trouvé first changes a PDF, it keeps \
            a copy of it for 30 days (see Settings ▸ Reading).
            """
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        UserDefaults.standard.set(true, forKey: key)
        return true
    }

    // MARK: Copying

    /// Copies this PDF's highlights and notes (Edit ▸ Copy Highlights and Notes).
    func copyMarks() {
        guard let url else { NSSound.beep(); return }
        Self.copyMarks(of: [url], after: lastSave)
    }

    /// Puts the highlights and notes of these PDFs on the clipboard, each file under its name,
    /// in the format chosen in Settings ▸ General. `pending` is a save to wait for, so a
    /// highlight just made is in the file first.
    static func copyMarks(of urls: [URL], after pending: Task<Void, Never>? = nil) {
        let format = UserDefaults.standard.string(forKey: DefaultsKey.highlightCopyFormat)
            .flatMap(HighlightExport.Format.init) ?? .markdown
        Task {
            await pending?.value
            let text = await Task.detached(priority: .userInitiated) {
                urls.compactMap { url -> String? in
                    guard let document = PDFDocument(url: url) else { return nil }
                    let items = HighlightExport.items(in: document)
                    guard !items.isEmpty else { return nil }
                    return HighlightExport.text(items, title: url.deletingPathExtension().lastPathComponent,
                                                format: format)
                }.joined(separator: "\n")
            }.value
            guard !text.isEmpty else {
                show(urls.count == 1 ? "This PDF has no highlights or notes." : "These PDFs have no highlights or notes.")
                return
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    // MARK: Menu

    /// The Edit menu item that highlights (⌃U). It's a menu item so you can give it another
    /// shortcut in System Settings ▸ Keyboard ▸ Keyboard Shortcuts ▸ App Shortcuts.
    static let highlightMenuTitle = "Highlight Selection"

    private static func highlightMenuItem() -> NSMenuItem? {
        func find(in menu: NSMenu) -> NSMenuItem? {
            for item in menu.items {
                if item.title == highlightMenuTitle { return item }
                if let submenu = item.submenu, let found = find(in: submenu) { return found }
            }
            return nil
        }
        return NSApp.mainMenu.flatMap(find)
    }

    /// The context menu's items for a right-click at `point` (in the view).
    func menuItems(at point: NSPoint) -> [NSMenuItem] {
        guard let view, view.document != nil else { return [] }
        if case .refused(let why) = editability {
            let item = NSMenuItem(title: "Can’t Highlight: \(why.prefix(1).uppercased() + why.dropFirst())", action: nil, keyEquivalent: "")
            item.isEnabled = false
            return [item]
        }
        let enabled = editability == .editable
        var items: [NSMenuItem] = []
        if let annotation = annotation(at: point), annotation.type == "Highlight" || annotation.type == "Text" {
            if annotation.type == "Highlight" {
                let hasNote = !(annotation.contents ?? "").isEmpty
                items.append(ActionItem(hasNote ? "Edit Note…" : "Add Note…") { [weak self] in self?.editNote(of: annotation) })
                items.append(ActionItem("Remove Highlight") { [weak self] in self?.remove(annotation) })
            } else {
                items.append(ActionItem("Edit Note…") { [weak self] in self?.editNote(of: annotation) })
                items.append(ActionItem("Remove Note") { [weak self] in self?.remove(annotation) })
            }
        } else {
            if let selection = view.currentSelection, !(selection.string ?? "").isEmpty {
                let highlight = ActionItem("Highlight") { [weak self] in self?.highlightSelection() }
                // Shows the Edit menu's shortcut (⌃U, or what's set in System Settings for it).
                if let menuItem = Self.highlightMenuItem() {
                    highlight.keyEquivalent = menuItem.keyEquivalent
                    highlight.keyEquivalentModifierMask = menuItem.keyEquivalentModifierMask
                }
                items.append(highlight)
                let colours = NSMenuItem(title: "Highlight in", action: nil, keyEquivalent: "")
                let submenu = NSMenu()
                for color in HighlightColor.allCases {
                    let item = ActionItem(color.title) { [weak self] in self?.highlightSelection(color) }
                    item.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
                        .withSymbolConfiguration(.init(paletteColors: [color.color]))
                    item.state = color == .current ? .on : .off
                    item.isEnabled = enabled
                    submenu.addItem(item)
                }
                colours.submenu = submenu
                items.append(colours)
            }
            items.append(ActionItem("Add Note Here…") { [weak self] in self?.addNote(at: point) })
        }
        for item in items { item.isEnabled = enabled }
        return items
    }

    /// The highlight or note at `point` (in the view), if any.
    func annotation(at point: NSPoint) -> PDFAnnotation? {
        guard let view, let page = view.page(for: point, nearest: false) else { return nil }
        let spot = view.convert(point, to: page)
        // The topmost: the last drawn.
        return page.annotations.last { annotation in
            guard annotation.type == "Highlight" || annotation.type == "Text", annotation.bounds.contains(spot) else { return false }
            guard annotation.type == "Highlight", let quads = annotation.quadrilateralPoints, quads.count >= 4 else { return true }
            // Only on the highlighted lines, not the gaps beside them.
            let origin = annotation.bounds.origin
            return stride(from: 0, to: quads.count - 3, by: 4).contains { index in
                let corners = quads[index..<index + 4].map(\.pointValue)
                let xs = corners.map(\.x), ys = corners.map(\.y)
                return NSRect(x: xs.min()! + origin.x, y: ys.min()! + origin.y,
                              width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!).contains(spot)
            }
        }
    }

    // MARK: Note editor

    private func showNoteEditor(text: String, title: String, at rect: NSRect, canDelete: Bool,
                                save: @escaping (String) -> Void, delete: @escaping () -> Void) {
        guard let view else { return }
        notePopover?.close()
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: NoteEditor(
            title: title, text: text, canDelete: canDelete,
            save: { [weak popover] in save($0.trimmingCharacters(in: .whitespacesAndNewlines)); popover?.close() },
            delete: { [weak popover] in delete(); popover?.close() },
            cancel: { [weak popover] in popover?.close() }))
        notePopover = popover
        popover.show(relativeTo: rect.insetBy(dx: -2, dy: -2), of: view, preferredEdge: .maxY)
    }

    // MARK: Helpers

    static let nameKey = PDFAnnotationKey(rawValue: "/NM")

    static func mark(_ annotation: PDFAnnotation) -> PDFMarkID {
        PDFMarkID(subtype: annotation.type ?? "", rect: annotation.bounds,
                  uniqueName: annotation.value(forAnnotationKey: nameKey) as? String)
    }

    static func show(_ message: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.runModal()
    }
}

/// Carries a PDF opened on a background thread to the main thread, where it's only used from then on.
private struct PDFBox: @unchecked Sendable {
    let document: PDFDocument?
}

/// A menu item that runs a closure.
private final class ActionItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func run() { handler() }
}

private struct NoteEditor: View {
    let title: String
    @State var text: String
    let canDelete: Bool
    let save: (String) -> Void
    let delete: () -> Void
    let cancel: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            TextEditor(text: $text)
                .font(.body)
                .frame(width: 260, height: 110)
                .focused($focused)
                .scrollContentBackground(.hidden)
                .padding(4)
                .background(.background, in: .rect(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.separator))
            HStack {
                if canDelete {
                    Button("Delete", role: .destructive, action: delete)
                }
                Spacer()
                Button("Cancel", role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save(text) }
                    .keyboardShortcut(.return, modifiers: .command)   // Return makes a new line
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
        .onAppear { focused = true }
    }
}
