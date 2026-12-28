import PDFKit

/// The PDF's outline (its table of contents) as a menu, for the page badge: one item for each
/// entry, with its page number on the right; an entry's children in a submenu, built only
/// when it opens, so a book with a thousand entries opens at once. The entry you're in
/// (the deepest one at or before the current page) is ticked, the ones above it dashed.
@MainActor
final class PDFOutlineMenu: NSObject, NSMenuDelegate {
    /// Kept alive by the badge while the menu is open: NSMenu holds its delegate weakly.
    private weak var view: TrouvePDFView?
    private let document: PDFDocument
    /// The entries from the top down to the one you're in.
    private let path: [PDFOutline]
    let menu: NSMenu

    /// Without an outline, the menu has only the items below it. Nil with no PDF.
    init?(view: TrouvePDFView) {
        guard let document = view.document else { return nil }
        let root = document.outlineRoot ?? PDFOutline()
        self.view = view
        self.document = document
        let current = view.currentPage.map { document.index(for: $0) } ?? 0
        path = Self.path(to: current, under: root, in: document)
        menu = OutlineMenu(outline: root)
        super.init()
        menu.autoenablesItems = false
        fill(menu as! OutlineMenu)
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        let edit = NSMenuItem(title: "Edit Outline…", action: #selector(editOutline), keyEquivalent: "")
        edit.target = self
        edit.isEnabled = document.documentURL != nil
        menu.addItem(edit)
        let goTo = NSMenuItem(title: "Go to Page…", action: #selector(askForPage), keyEquivalent: "g")
        goTo.keyEquivalentModifierMask = [.command, .option]
        goTo.target = self
        menu.addItem(goTo)
    }

    // MARK: Building

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let menu = menu as? OutlineMenu, menu.items.isEmpty else { return }
        fill(menu)
    }

    private func fill(_ menu: OutlineMenu) {
        let children = (0..<menu.outline.numberOfChildren).compactMap { menu.outline.child(at: $0) }
        let rows = children.map { (outline: $0, title: Self.title(of: $0), page: pageLabel(of: $0)) }
        let font = NSFont.menuFont(ofSize: 0)
        // The page numbers line up on one right tab, just past the widest title.
        let widest = rows.map { ($0.title as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let pages = rows.map { (($0.page ?? "") as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let style = NSMutableParagraphStyle()
        style.tabStops = [NSTextTab(textAlignment: .right, location: ceil(widest + 28 + pages))]
        style.lineBreakMode = .byClipping

        for row in rows {
            let item = NSMenuItem(title: row.title, action: #selector(choose(_:)), keyEquivalent: "")
            let attributed = NSMutableAttributedString(
                string: row.title, attributes: [.font: font, .paragraphStyle: style])
            if let page = row.page {
                attributed.append(NSAttributedString(string: "\t" + page, attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: font.pointSize, weight: .regular),
                    .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style,
                ]))
            }
            item.attributedTitle = attributed
            // A tooltip only where the menu can't show the whole title.
            let full = Self.fullTitle(of: row.outline)
            if full.count > Self.titleLimit { item.toolTip = full }
            item.target = self
            item.representedObject = row.outline
            item.isEnabled = destination(of: row.outline) != nil
            if let index = path.firstIndex(where: { $0 === row.outline }) {
                item.state = index == path.count - 1 ? .on : .mixed
            }
            if row.outline.numberOfChildren > 0 {
                let submenu = OutlineMenu(outline: row.outline)
                submenu.autoenablesItems = false
                submenu.delegate = self
                item.submenu = submenu
            }
            menu.addItem(item)
        }
    }

    // MARK: Entries

    private func destination(of outline: PDFOutline) -> PDFDestination? {
        outline.destination ?? (outline.action as? PDFActionGoTo)?.destination
    }

    /// The page as the badge shows it: printed ("xii", "54") if the PDF has labels, else its number.
    private func pageLabel(of outline: PDFOutline) -> String? {
        guard let page = destination(of: outline)?.page else { return nil }
        if let label = page.label?.trimmingCharacters(in: .whitespaces), !label.isEmpty { return label }
        return String(document.index(for: page) + 1)
    }

    private static let titleLimit = 60

    /// Long titles lose their middle, so both ends still say which entry it is.
    private static func title(of outline: PDFOutline) -> String {
        let title = fullTitle(of: outline)
        guard title.count > titleLimit else { return title.isEmpty ? "Untitled" : title }
        return String(title.prefix(30)) + "…" + String(title.suffix(29))
    }

    private static func fullTitle(of outline: PDFOutline) -> String {
        (outline.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
    }

    /// The deepest entry at or before `page`, with the entries above it: the last one in
    /// reading order that starts on or before the page.
    private static func path(to page: Int, under root: PDFOutline, in document: PDFDocument) -> [PDFOutline] {
        var best: [PDFOutline] = []
        func walk(_ outline: PDFOutline, _ above: [PDFOutline]) {
            for index in 0..<outline.numberOfChildren {
                guard let child = outline.child(at: index) else { continue }
                let here = above + [child]
                let target = child.destination ?? (child.action as? PDFActionGoTo)?.destination
                if let start = target?.page, document.index(for: start) <= page { best = here }
                walk(child, here)
            }
        }
        walk(root, [])
        return best
    }

    // MARK: Actions

    @objc private func choose(_ item: NSMenuItem) {
        guard let outline = item.representedObject as? PDFOutline, let target = destination(of: outline) else { return }
        // Moving the view posts PDFViewPageChanged, which keeps the reading's last page.
        guard let view else { return }
        view.jump { view.go(to: target) }
    }

    @objc private func editOutline() {
        view?.editOutline()
    }

    @objc private func askForPage() {
        view?.askForPage()
    }
}

/// A menu for one outline entry's children.
private final class OutlineMenu: NSMenu {
    let outline: PDFOutline

    init(outline: PDFOutline) {
        self.outline = outline
        super.init(title: "")
    }

    required init(coder: NSCoder) { fatalError("not used") }
}
