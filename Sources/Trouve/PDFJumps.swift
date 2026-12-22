import PDFKit

/// Back and Forward inside one PDF: through its jumps (the outline menu, Go to Page, links,
/// and stepping between search matches), not through scrolling. Shown as ‹ › in the PDF's
/// bottom left corner when the pointer goes there, and in the Go menu (⌥⌘← and ⌥⌘→).
/// (Back and Forward between files is separate: see WindowState+History.swift.)
struct PDFJumps {
    /// A place in the PDF: the page and the point at the view's top left on it.
    struct Spot {
        var page: Int
        var point: NSPoint

        /// Far enough apart that moving between them was a jump, not a nudge.
        func isFar(from other: Spot) -> Bool {
            page != other.page || abs(point.y - other.point.y) > 100
        }
    }

    private(set) var back: [Spot] = []
    private(set) var forward: [Spot] = []
    static let limit = 100

    var isEmpty: Bool { back.isEmpty && forward.isEmpty }

    /// You jumped from `from`: Back returns there, and what you had gone back from is dropped.
    mutating func jumped(from: Spot) {
        back.append(from)
        if back.count > Self.limit { back.removeFirst() }
        forward.removeAll()
    }

    /// Back (-1) or Forward (+1) from `here`: the spot to go to.
    mutating func move(by offset: Int, from here: Spot) -> Spot? {
        if offset < 0 {
            guard let spot = back.popLast() else { return nil }
            forward.append(here)
            return spot
        } else {
            guard let spot = forward.popLast() else { return nil }
            back.append(here)
            return spot
        }
    }
}

extension TrouvePDFView {
    var canGoBackInPDF: Bool { !jumps.back.isEmpty }
    var canGoForwardInPDF: Bool { !jumps.forward.isEmpty }

    /// Runs a jump (it moves the view), so Back can return to where you were.
    func jump(_ move: () -> Void) {
        let from = spot()
        move()
        // PDFKit may only finish moving after this run loop pass.
        DispatchQueue.main.async { [weak self] in self?.noteJump(from: from) }
    }

    /// After something that may have moved the view (a click on a link), see whether it did.
    func noteJump(from: PDFJumps.Spot?) {
        guard let from, let to = spot(), from.isFar(from: to) else { return }
        jumps.jumped(from: from)
        jumpsChanged()
    }

    func goBackInPDF() { moveInPDF(by: -1) }
    func goForwardInPDF() { moveInPDF(by: 1) }

    private func moveInPDF(by offset: Int) {
        guard let here = spot(), let spot = jumps.move(by: offset, from: here) else { return }
        show(spot)
        jumpsChanged()
    }

    /// Where the view is now.
    func spot() -> PDFJumps.Spot? {
        guard let document else { return nil }
        let corner = NSPoint(x: bounds.minX, y: bounds.maxY)
        guard let page = page(for: corner, nearest: true) else { return nil }
        return PDFJumps.Spot(page: document.index(for: page), point: convert(corner, to: page))
    }

    private func show(_ spot: PDFJumps.Spot) {
        guard let document, document.pageCount > 0,
              let page = document.page(at: min(spot.page, document.pageCount - 1)) else { return }
        go(to: PDFDestination(page: page, at: spot.point))
    }
}

/// The ‹ › buttons in the PDF's bottom left corner. The view covers the corner: the buttons
/// fade in when the pointer comes into it, if there's a jump to go back or forward to.
/// Apart from the buttons while they show, clicks and scrolls go through to the PDF.
final class PDFJumpButtons: NSView {
    private let pill = NSView()
    private let backButton = NSButton()
    private let forwardButton = NSButton()
    var goBack: (() -> Void)?
    var goForward: (() -> Void)?
    private var inside = false
    /// The pointer's corner is bigger than the buttons, so they show before you reach them.
    static let cornerSize = NSSize(width: 150, height: 90)

    init() {
        super.init(frame: .zero)
        pill.wantsLayer = true
        // Solid, like the page badge: over a white page a material turns light grey.
        pill.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
        pill.layer?.cornerRadius = 6
        pill.layer?.borderWidth = 0.5
        pill.layer?.borderColor = NSColor.white.withAlphaComponent(0.2).cgColor
        pill.alphaValue = 0
        pill.translatesAutoresizingMaskIntoConstraints = false
        addSubview(pill)

        configure(backButton, symbol: "chevron.left", label: "Back in PDF",
                  help: "Back to where you were before the jump (⌥⌘←)", action: #selector(back))
        configure(forwardButton, symbol: "chevron.right", label: "Forward in PDF",
                  help: "Forward again (⌥⌘→)", action: #selector(forward))
        let stack = NSStackView(views: [backButton, forwardButton])
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        pill.addSubview(stack)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.cornerSize.width),
            heightAnchor.constraint(equalToConstant: Self.cornerSize.height),
            pill.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            pill.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            stack.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -4),
            stack.topAnchor.constraint(equalTo: pill.topAnchor, constant: 3),
            stack.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -3),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func configure(_ button: NSButton, symbol: String, label: String, help: String, action: Selector) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
        button.isBordered = false
        button.contentTintColor = .white
        button.toolTip = help
        button.target = self
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 26).isActive = true
        button.heightAnchor.constraint(equalToConstant: 24).isActive = true
    }

    @objc private func back() { goBack?() }
    @objc private func forward() { goForward?() }

    /// What there is to go back and forward to.
    func update(canGoBack: Bool, canGoForward: Bool) {
        backButton.isEnabled = canGoBack
        forwardButton.isEnabled = canGoForward
        backButton.contentTintColor = NSColor.white.withAlphaComponent(canGoBack ? 1 : 0.3)
        forwardButton.contentTintColor = NSColor.white.withAlphaComponent(canGoForward ? 1 : 0.3)
        // Nothing left to go to (a new PDF): they go away.
        setShown(inside && (canGoBack || canGoForward))
    }

    private var shown: Bool { pill.alphaValue > 0 }

    private func setShown(_ show: Bool) {
        guard show != (pill.alphaValue == 1) else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = show ? 0.12 : 0.25
            pill.animator().alphaValue = show ? 1 : 0
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        inside = true
        setShown(backButton.isEnabled || forwardButton.isEnabled)
    }

    override func mouseExited(with event: NSEvent) {
        inside = false
        setShown(false)
    }

    /// Only the buttons take clicks, and only while they show.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard shown, let hit = super.hitTest(point), hit !== self, hit !== pill else { return nil }
        return hit
    }

    // VoiceOver finds the buttons even while they're hidden.
    override func isAccessibilityElement() -> Bool { false }
}
