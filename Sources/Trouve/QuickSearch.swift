import AppKit
import Carbon.HIToolbox
import Observation
import SwiftUI
import TrouveCore

/// Quick search: a small floating search panel over whatever app you're in, opened by a hotkey
/// (off until one is picked in Settings) or Go ▸ Quick Search. It searches the database you used
/// last, shows the top results with an excerpt, and ↩ opens the file in Trouvé's main window with
/// the search and the first match showing. The panel is made when first needed and holds no
/// results while hidden.

// MARK: - The hotkey

/// Which key opens the panel (Settings ▸ General).
enum QuickSearchKey: String, CaseIterable, Identifiable {
    case off, optionSpace, controlSpace, commandOptionSpace
    var id: String { rawValue }

    var title: String {
        switch self {
        case .optionSpace: "⌥Space"
        case .controlSpace: "⌃Space"
        case .commandOptionSpace: "⌥⌘Space"
        case .off: "Off"
        }
    }

    /// Carbon's modifier bits.
    var modifiers: UInt32 {
        switch self {
        case .optionSpace: UInt32(optionKey)
        case .controlSpace: UInt32(controlKey)
        case .commandOptionSpace: UInt32(cmdKey | optionKey)
        case .off: 0
        }
    }

    /// The key chosen in Settings. The first time there's none: it's off, so a new install claims
    /// no system-wide key, but someone who had Trouvé 0.2 or earlier keeps ⌥Space, its default
    /// then. The answer is saved, as a new install soon looks like an old one. (First called
    /// before any window opens, so before the keys that mark an old install are written.)
    static func saved() -> QuickSearchKey {
        let defaults = UserDefaults.standard
        if let chosen = defaults.string(forKey: DefaultsKey.quickSearchKey).flatMap(QuickSearchKey.init) {
            return chosen
        }
        let ranBefore = defaults.object(forKey: DefaultsKey.openDatabases) != nil
            || defaults.object(forKey: DefaultsKey.currentDatabase) != nil
        let key: QuickSearchKey = ranBefore ? .optionSpace : .off
        defaults.set(key.rawValue, forKey: DefaultsKey.quickSearchKey)
        return key
    }
}

/// One system-wide hotkey (Carbon's RegisterEventHotKey: needs no Accessibility permission).
@MainActor
final class GlobalHotKey {
    private var ref: EventHotKeyRef?
    private static var installed = false
    static var onPress: (@MainActor () -> Void)?

    /// Registers the key (replacing the one before). False if another app already has it.
    @discardableResult
    func register(_ key: QuickSearchKey) -> Bool {
        unregister()
        guard key != .off else { return true }
        Self.installHandlerOnce()
        let id = EventHotKeyID(signature: OSType(0x54524F55), id: 1)   // 'TROU'
        let status = RegisterEventHotKey(UInt32(kVK_Space), key.modifiers, id,
                                         GetApplicationEventTarget(), 0, &ref)
        return status == noErr
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
    }

    private static func installHandlerOnce() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { GlobalHotKey.onPress?() } }
            return noErr
        }, 1, &spec, nil, nil)
    }
}

// MARK: - The panel

/// A borderless panel that can take the keyboard without making Trouvé the front app, and
/// that hands the keys the search box shouldn't get (arrows, ↩, Esc) to `onKey`.
@MainActor
final class QuickSearchPanel: NSPanel {
    var onKey: ((NSEvent) -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKey?(event) == true { return }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // ⌘↩ and the like come here before they reach sendEvent's keys.
        if event.type == .keyDown, event.modifierFlags.contains(.command), onKey?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
final class QuickSearchController {
    static let shared = QuickSearchController()

    private let hotKey = GlobalHotKey()
    private let model = QuickSearchModel()
    private var panel: QuickSearchPanel?
    private var resignObserver: NSObjectProtocol?

    /// Called at launch.
    func start() {
        GlobalHotKey.onPress = { [weak self] in self?.toggle() }
        model.onChange = { [weak self] in self?.resize() }
        model.onFinish = { [weak self] in self?.close() }
        applySetting()
    }

    /// Registers the key chosen in Settings.
    func applySetting() {
        let key = QuickSearchKey.saved()
        model.hotKeyTaken = !hotKey.register(key)
    }

    func toggle() {
        if panel?.isVisible == true { close() } else { show() }
    }

    private func show() {
        let panel = panel ?? makePanel()
        self.panel = panel
        model.prepare()
        resize(keepingTop: false)
        panel.makeKeyAndOrderFront(nil)
        model.focusSerial += 1
    }

    func close() {
        panel?.orderOut(nil)
        model.cancel()
    }

    private func makePanel() -> QuickSearchPanel {
        let panel = QuickSearchPanel(contentRect: NSRect(x: 0, y: 0, width: QuickSearchView.width, height: 56),
                                     styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: QuickSearchView(model: model))
        panel.onKey = { [weak self] event in self?.handle(event) ?? false }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        return panel
    }

    /// Makes the panel as tall as what it shows. Opening it puts it on the screen with the pointer,
    /// a little above the middle; after that its top edge stays where it is.
    private func resize(keepingTop: Bool = true) {
        guard let panel else { return }
        let height = model.contentHeight
        var frame = panel.frame
        if keepingTop {
            frame.origin.y += frame.height - height
        } else {
            let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
            let area = screen?.visibleFrame ?? .zero
            frame.origin.x = area.midX - QuickSearchView.width / 2
            frame.origin.y = area.minY + area.height * 0.72 - height
        }
        frame.size = NSSize(width: QuickSearchView.width, height: height)
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
    }

    private func handle(_ event: NSEvent) -> Bool {
        // Not while an input method is composing (the arrows and ↩ belong to it).
        if let field = panel?.firstResponder as? NSTextView, field.hasMarkedText() { return false }
        // ⌃N and ⌃P (next and previous result), as in Emacs and macOS text fields.
        if event.modifierFlags.intersection([.control, .command, .option, .shift]) == .control {
            switch Int(event.keyCode) {
            case kVK_ANSI_N: model.move(by: 1); return true
            case kVK_ANSI_P: model.move(by: -1); return true
            default: break
            }
        }
        switch Int(event.keyCode) {
        case kVK_UpArrow: model.move(by: -1)
        case kVK_DownArrow: model.move(by: 1)
        case kVK_Escape: close()
        case kVK_Return, kVK_ANSI_KeypadEnter: model.commit(event.modifierFlags)
        default: return false
        }
        return true
    }
}

// MARK: - What it shows

@MainActor @Observable
final class QuickSearchModel {
    struct Hit: Identifiable {
        let item: FileItem
        var id: Int64 { item.id }
        var snippet: AttributedString?
        var hits: Int?
        /// The folder it's in, as the last two folder names.
        var place: String {
            if EbookShelves.isEbook(item) { return (["BookOrbit"] + item.tags).joined(separator: " ▸ ") }
            return item.place
        }
    }

    nonisolated static let shown = 6
    static let rowHeight: CGFloat = 64

    var query = "" { didSet { if query != oldValue { scheduleSearch() } } }
    private(set) var hits: [Hit] = []
    /// How many files matched (the panel shows the first few).
    private(set) var total = 0
    private(set) var message: String?
    var selected = 0
    /// Bumped each time the panel opens, to put the cursor in the search box.
    var focusSerial = 0
    /// The hotkey couldn't be registered (another app has it).
    var hotKeyTaken = false
    private(set) var databaseName = ""

    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored var onFinish: (() -> Void)?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var pending: DispatchWorkItem?
    @ObservationIgnored private var session: DatabaseSession?
    @ObservationIgnored private var hitCounting: Task<Void, Never>?

    /// The panel's height: the search box, then the rows and a footer of keys.
    var contentHeight: CGFloat {
        var height: CGFloat = 56
        if !hits.isEmpty {
            height += 1 + 8 + CGFloat(hits.count) * Self.rowHeight + (total > hits.count ? 24 : 0) + 1 + 32
        } else if message != nil {
            height += 1 + 40
        }
        return height
    }

    /// Opening: searches the database used last (the text from last time stays, selected).
    func prepare() {
        session = AppModel.shared.quickSearchSession
        databaseName = session?.displayName ?? ""
        if !query.isEmpty { runSearch() }
    }

    /// Closing: lets go of the results.
    func cancel() {
        pending?.cancel()
        hitCounting?.cancel()
        generation += 1
        hits = []
        total = 0
        message = nil
        selected = 0
        session = nil
    }

    func move(by offset: Int) {
        guard !hits.isEmpty else { return }
        selected = min(max(selected + offset, 0), hits.count - 1)
    }

    /// ↩ opens in Trouvé at the match; ⌥↩ in the file's own app; ⌘↩ shows it in Finder;
    /// ⇧↩ shows every result in the main window. With no results, ↩ just runs the search there.
    func commit(_ flags: NSEvent.ModifierFlags) {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let hit = hits.indices.contains(selected) ? hits[selected] : nil
        if flags.contains(.shift) || hit == nil {
            finish { AppModel.shared.showInMainWindow(search: text, selecting: nil) }
        } else if let hit, EbookShelves.isEbook(hit.item), flags.contains(.command) || flags.contains(.option) {
            // An ebook has no file: ⌥↩ reads it, ⌘↩ shows it in BookOrbit.
            let book = EbookShelves.shared.bookOrbitBook(hit.item)
            finish {
                guard let book else { return }
                if flags.contains(.command) { BookOrbit.shared.showInBookOrbit(book) } else { BookOrbit.shared.open(book) }
            }
        } else if let hit, flags.contains(.command) {
            finish { NSWorkspace.shared.activateFileViewerSelecting([hit.item.url]) }
        } else if let hit, flags.contains(.option) {
            finish { NSWorkspace.shared.open(hit.item.url) }
        } else if let hit {
            finish { AppModel.shared.showInMainWindow(search: text, selecting: hit.item.path) }
        }
    }

    /// A click on a row.
    func open(at index: Int) {
        guard hits.indices.contains(index) else { return }
        selected = index
        commit([])
    }

    private func finish(_ action: () -> Void) {
        onFinish?()
        action()
    }

    // MARK: Searching

    private func scheduleSearch() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.runSearch() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    private func runSearch() {
        hitCounting?.cancel()
        generation += 1
        let current = generation
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let db = session?.db else {
            hits = []; total = 0; message = nil; selected = 0
            onChange?()
            return
        }
        let terms = QueryParser.highlightTerms(from: text)
        let near = QueryParser.nearGroups(from: text)
        // BookOrbit ebooks matching by title or author (up to two rows, so files still lead).
        let ebooks = session?.showsBookOrbit == true ? EbookShelves.shared.items(matching: text) : []
        DispatchQueue.global(qos: .userInitiated).async {
            var found: [FileItem] = []
            var problem: String?
            do {
                found = try db.search(typed: text, inside: nil, limit: 200)
            } catch let error as QueryParser.Problem {
                problem = error.message
            } catch {
                problem = "Search problem: \(error.localizedDescription)"
            }
            let ebookRows = min(ebooks.count, max(2, Self.shown - found.count))
            let top = Array(found.prefix(Self.shown - ebookRows)) + ebooks.prefix(ebookRows)
            let ids = top.map(\.id).filter { $0 > 0 }
            let snippets = db.snippets(for: ids, terms: terms, near: near)
            let rows = top.map { Hit(item: $0, snippet: snippets[$0.id]) }
            let count = found.count + ebooks.count
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard current == self.generation else { return }   // typed on since
                    self.hits = rows
                    self.total = count
                    self.message = problem ?? (rows.isEmpty ? "No matches" : nil)
                    self.selected = 0
                    self.onChange?()
                    self.countHits(in: Set(ids), of: db, typed: text)
                }
            }
        }
    }

    /// Fills in "12 hits" on the rows shown: counting a common word takes seconds, so the rows
    /// don't wait for it. Typing on, or closing the panel, stops it.
    private func countHits(in ids: Set<Int64>, of db: IndexDatabase, typed text: String) {
        guard !ids.isEmpty else { return }
        hitCounting = Task(priority: .utility) { [weak self] in
            let counts = await Self.hitCounts(in: ids, of: db, typed: text)
            guard let self, !Task.isCancelled else { return }
            for index in self.hits.indices { self.hits[index].hits = counts[self.hits[index].id] }
        }
    }

    /// Off the main thread, stopping when the task is cancelled.
    nonisolated private static func hitCounts(in ids: Set<Int64>, of db: IndexDatabase, typed text: String) async -> [Int64: Int] {
        db.hitCounts(for: ids, typed: text, shouldStop: { Task.isCancelled })
    }
}
