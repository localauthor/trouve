import PDFKit
import SwiftUI

/// The preview's PDF view, with Go to Page (⌥⌘G): type a page number or the page's label
/// as printed ("xii", "214"); and highlights and notes (⌃U, or right-click; see PDFMarks.swift).
final class TrouvePDFView: PDFView {
    private var pagePopover: NSPopover?
    private(set) lazy var marks = PDFMarks(view: self)
    /// Tells the preview the PDF was opened again (see `replaceDocument`).
    var documentReplaced: ((PDFDocument) -> Void)?

    // No `override var document`: PDFKit reads `document` off the main thread (while it loads
    // a page's text notes on its text-extraction queue), and a Swift override of it is
    // main-actor-isolated, so that read trapped. The marks hear of a new document from
    // PDFKit's own notification instead.
    /// The page you're on, bottom right: its printed number ("54") over which page it is
    /// ("68 of 153"); for a PDF without its own numbers, just "68 of 153".
    private let pageBadge = PageBadge()
    /// Back and Forward through the jumps made in this PDF (see PDFJumps.swift).
    var jumps = PDFJumps()
    private let jumpButtons = PDFJumpButtons()

    override init(frame: NSRect) {
        super.init(frame: frame)
        setUp()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    private func setUp() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(documentDidChange(_:)), name: .PDFViewDocumentChanged, object: self)
        NotificationCenter.default.addObserver(
            self, selector: #selector(pageDidChange(_:)), name: .PDFViewPageChanged, object: self)
        pageBadge.translatesAutoresizingMaskIntoConstraints = false
        addSubview(pageBadge)
        NSLayoutConstraint.activate([
            pageBadge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            pageBadge.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
        ])
        pageBadge.isHidden = true
        pageBadge.openMenu = { [weak self] in self?.showOutline() }
        jumpButtons.translatesAutoresizingMaskIntoConstraints = false
        addSubview(jumpButtons)
        NSLayoutConstraint.activate([
            jumpButtons.leadingAnchor.constraint(equalTo: leadingAnchor),
            jumpButtons.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        jumpButtons.goBack = { [weak self] in self?.goBackInPDF() }
        jumpButtons.goForward = { [weak self] in self?.goForwardInPDF() }
    }

    /// The buttons show what there is to go back and forward to.
    func jumpsChanged() {
        jumpButtons.update(canGoBack: canGoBackInPDF, canGoForward: canGoForwardInPDF)
    }

    /// Nonisolated, so PDFKit may post it from any thread; the work is done on the main one.
    @objc nonisolated private func documentDidChange(_ notification: Notification) {
        onMain { view in
            view.marks.documentChanged()
            view.jumps = PDFJumps()   // a new PDF: its own jumps
            view.jumpsChanged()
            view.pageBadge.hasOutline = (view.document?.outlineRoot?.numberOfChildren ?? 0) > 0
            view.showPage()
        }
    }

    @objc nonisolated private func pageDidChange(_ notification: Notification) {
        onMain { $0.showPage() }
    }

    nonisolated private func onMain(_ work: @escaping @MainActor (TrouvePDFView) -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { work(self) }
        } else {
            DispatchQueue.main.async { [weak self] in if let self { work(self) } }
        }
    }

    private func showPage() {
        guard let document, let page = currentPage, document.pageCount > 0 else {
            pageBadge.isHidden = true
            return
        }
        let number = document.index(for: page) + 1
        if let label = page.label?.trimmingCharacters(in: .whitespaces), !label.isEmpty, label != String(number) {
            pageBadge.show(label, "\(number) of \(document.pageCount)")
        } else {
            pageBadge.show(nil, "\(number) of \(document.pageCount)")
        }
        pageBadge.isHidden = false
        // PDFKit may add views of its own: keep the badge on top.
        if subviews.last !== pageBadge { addSubview(pageBadge, positioned: .above, relativeTo: nil) }
        if subviews.last !== jumpButtons { addSubview(jumpButtons, positioned: .above, relativeTo: nil) }
    }

    /// Opens Edit Outline with an entry for the selected heading, or the page you're on.
    func addToOutline() {
        guard let url = document?.documentURL else { return }
        PDFToolPanel.shared.addToOutline(of: url)
    }

    /// The PDF's outline, as a menu just above the badge (see PDFOutlineMenu.swift).
    private func showOutline() {
        guard let outline = PDFOutlineMenu(view: self) else { return }
        let menu = outline.menu
        let size = menu.size
        // Its bottom right just above the badge's top right; popUp places the top left.
        let corner = NSPoint(x: pageBadge.bounds.maxX - size.width, y: pageBadge.bounds.maxY + 6 + size.height)
        pageBadge.isOpen = true
        withExtendedLifetime(outline) {   // the menu holds its delegate weakly
            _ = menu.popUp(positioning: nil, at: corner, in: pageBadge)
        }
        pageBadge.isOpen = false
    }

    /// Shows the file's new version (another app saved it) in place of the old.
    func replaceDocument(_ new: PDFDocument) {
        document = new
        documentReplaced?(new)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        let items = marks.menuItems(at: convert(event.locationInWindow, from: nil))
        guard !items.isEmpty else { return menu }
        if !menu.items.isEmpty { menu.insertItem(.separator(), at: 0) }
        for item in items.reversed() { menu.insertItem(item, at: 0) }
        return menu
    }

    /// A click on a note opens it.
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if event.clickCount == 1, event.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty,
           let note = marks.annotation(at: point), note.type == "Text" {
            marks.editNote(of: note)
            return
        }
        // A click on a link in the PDF jumps (PDFKit follows it before this returns).
        let from = spot()
        super.mouseDown(with: event)
        DispatchQueue.main.async { [weak self] in self?.noteJump(from: from) }
    }

    /// PDFKit calls this each time the mouse moves. Its own choice over a picture is a
    /// pointing hand, so all over a scanned page, text included. This chooses as Preview does: a
    /// text cursor over text, an arrow elsewhere, PDFKit's own cursor over links and form buttons.
    override func setCursorFor(_ area: PDFAreaOfInterest) {
        let point = window.map { convert($0.mouseLocationOutsideOfEventStream, from: nil) }
        if let point, isOverButtons(point) {
            NSCursor.arrow.set()
        } else if let point, marks.annotation(at: point)?.type == "Text" {
            NSCursor.pointingHand.set()   // a click opens the note
        } else if !area.isDisjoint(with: [.linkArea, .controlArea, .iconArea, .popupArea]) {
            super.setCursorFor(area)
        } else if !area.isDisjoint(with: [.textArea, .textFieldArea]) {
            NSCursor.iBeam.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    /// Whether `point` is on the page badge (when it takes clicks) or the Back and Forward buttons.
    private func isOverButtons(_ point: NSPoint) -> Bool {
        guard let superview, let hit = hitTest(convert(point, to: superview)) else { return false }
        return hit.isDescendant(of: pageBadge) || hit.isDescendant(of: jumpButtons)
    }

    /// The PDF shown in the window in front, if any.
    static func inKeyWindow() -> TrouvePDFView? {
        func find(_ view: NSView) -> TrouvePDFView? {
            if let pdf = view as? TrouvePDFView, pdf.document != nil { return pdf }
            for sub in view.subviews { if let found = find(sub) { return found } }
            return nil
        }
        return NSApp.keyWindow?.contentView.flatMap(find)
    }

    func askForPage() {
        guard let document, pagePopover == nil else { return }
        let popover = NSPopover()
        popover.behavior = .transient
        let current = currentPage.map { $0.label ?? String(document.index(for: $0) + 1) } ?? ""
        popover.contentViewController = NSHostingController(rootView: GoToPageField(start: current) { [weak self, weak popover] typed in
            guard let self, let document = self.document else { return false }
            guard let page = Self.page(typed, in: document) else { return false }
            self.jump { self.go(to: page) }
            popover?.close()
            return true
        })
        popover.delegate = PopoverCloser.shared
        PopoverCloser.shared.onClose[ObjectIdentifier(popover)] = { [weak self] in self?.pagePopover = nil }
        pagePopover = popover
        popover.show(relativeTo: NSRect(x: bounds.midX - 1, y: bounds.maxY - 4, width: 2, height: 2), of: self, preferredEdge: .minY)
    }
}

extension TrouvePDFView {
    /// The page called `typed`: its label as printed ("xii", "214") first, then its number.
    static func page(_ typed: String, in document: PDFDocument) -> PDFPage? {
        let typed = typed.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty else { return nil }
        for index in 0..<document.pageCount {
            if let page = document.page(at: index), page.label?.caseInsensitiveCompare(typed) == .orderedSame {
                return page
            }
        }
        guard let number = Int(typed), number >= 1, number <= document.pageCount else { return nil }
        return document.page(at: number - 1)
    }
}

/// Runs something once a popover has closed, and forgets it.
@MainActor
final class PopoverCloser: NSObject, NSPopoverDelegate {
    static let shared = PopoverCloser()
    var onClose: [ObjectIdentifier: () -> Void] = [:]

    func popoverDidClose(_ notification: Notification) {
        guard let popover = notification.object as? NSPopover else { return }
        onClose.removeValue(forKey: ObjectIdentifier(popover))?()
    }
}

private struct GoToPageField: View {
    @State var start: String
    /// Goes to the page typed; false when there's no such page.
    let go: (String) -> Bool
    @State private var unknown = false

    var body: some View {
        HStack(spacing: 8) {
            Text("Go to page")
            TextField("Page", text: $start)
                .frame(width: 70)
                .onSubmit { unknown = !go(start) }
                .onChange(of: start) { unknown = false }
        }
        .padding(10)
        .overlay(alignment: .bottom) {
            if unknown {
                Text("No such page").font(.caption).foregroundStyle(.red).offset(y: 14)
            }
        }
        .padding(.bottom, unknown ? 10 : 0)
    }
}

/// Edit menu items for the PDF in the preview.
struct PDFReadingCommands: View {
    var body: some View {
        Button("Go to Page…") { TrouvePDFView.inKeyWindow()?.askForPage() }
            .keyboardShortcut("g", modifiers: [.command, .option])
        Button("Add to Outline…") {
            if let view = TrouvePDFView.inKeyWindow() { view.addToOutline() } else { PDFToolPanel.shared.addToOpenOutline() }
        }
        Button("Back in PDF") { TrouvePDFView.inKeyWindow()?.goBackInPDF() }
            .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
        Button("Forward in PDF") { TrouvePDFView.inKeyWindow()?.goForwardInPDF() }
            .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
        Button(PDFMarks.highlightMenuTitle) { TrouvePDFView.inKeyWindow()?.marks.highlightSelection() }
            .keyboardShortcut("u", modifiers: .control)
        Button("Copy Highlights and Notes") { TrouvePDFView.inKeyWindow()?.marks.copyMarks() }
    }
}

/// A small dark badge over the PDF, for the page you're on: one or two centred lines.
/// (Solid, not a material: over a white page a material turns light grey.)
/// A click on it opens a menu: the PDF's outline, if it has one, Add to Outline and Go to Page.
private final class PageBadge: NSView {
    private let top = NSTextField(labelWithString: "")
    private let bottom = NSTextField(labelWithString: "")
    /// A faint list icon, so you can tell the PDF has an outline; white under the pointer.
    private let outlineIcon = NSImageView()
    var openMenu: (() -> Void)?
    /// Shows the list icon.
    var hasOutline = false {
        didSet { outlineIcon.isHidden = !hasOutline }
    }
    /// The outline menu is open.
    var isOpen = false { didSet { updateBackground() } }
    private var hovering = false { didSet { updateBackground() } }

    /// `big` (the printed page number) is left out when the PDF has none.
    func show(_ big: String?, _ small: String) {
        top.stringValue = big ?? ""
        top.isHidden = big == nil
        bottom.stringValue = small
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        updateBackground()
        layer?.cornerRadius = 6
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.white.withAlphaComponent(0.2).cgColor
        top.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        bottom.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        top.textColor = .white
        bottom.textColor = NSColor.white.withAlphaComponent(0.9)
        let lines = NSStackView(views: [top, bottom])
        lines.orientation = .vertical
        lines.alignment = .centerX
        lines.spacing = 0
        lines.detachesHiddenViews = true
        outlineIcon.image = NSImage(systemSymbolName: "list.bullet", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        outlineIcon.isHidden = true
        outlineIcon.setAccessibilityElement(false)
        let stack = NSStackView(views: [outlineIcon, lines])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 7
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func accessibilityLabel() -> String? {
        top.isHidden ? "Page \(bottom.stringValue)" : "Page \(top.stringValue), \(bottom.stringValue)"
    }

    private func updateBackground() {
        let lit = hovering || isOpen
        outlineIcon.contentTintColor = NSColor.white.withAlphaComponent(lit ? 1 : 0.55)
        layer?.backgroundColor = (lit ? NSColor(white: 0.22, alpha: 0.85) : NSColor.black.withAlphaComponent(0.72)).cgColor
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) {
        openMenu?()
        // The pointer may have left while the menu was open.
        hovering = window.map { bounds.contains(convert($0.mouseLocationOutsideOfEventStream, from: nil)) } ?? false
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func accessibilityPerformPress() -> Bool {
        openMenu?()
        return true
    }

    override func accessibilityHelp() -> String? {
        hasOutline ? "Shows the table of contents" : "Shows Add to Outline and Go to Page"
    }

    /// The whole badge takes the click, not the text in it.
    override func hitTest(_ point: NSPoint) -> NSView? { !isHidden && frame.contains(point) ? self : nil }
}
