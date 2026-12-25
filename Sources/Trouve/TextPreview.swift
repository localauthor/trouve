import AppKit
import SwiftUI
import TrouveCore

/// The Text side of the preview's Preview | Text switch, with the search words highlighted
/// (see TextFindModel). Word, RTF and ODT files keep their formatting; everything else is
/// the file's text as Trouvé indexed it, plain. When the file changes, the new text takes the
/// old one's place, and the view stays where it is.
struct TextPreview: View {
    let item: FileItem
    let db: IndexDatabase
    let find: TextFindModel
    @State private var text: LoadedText?

    var body: some View {
        Group {
            if let text {
                if text.string.length == 0 {
                    ContentUnavailableView("No Text", systemImage: "doc.plaintext",
                                           description: Text("Trouvé has no text for this file."))
                } else {
                    IndexedTextView(text: text.string, path: text.path, find: find)
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: item.version) {
            let path = item.path, url = item.url, db = db
            if text?.path != path { text = nil }
            let loaded = await Task.detached(priority: .userInitiated) {
                if let formatted = TextExtractor.formattedText(for: url) { return LoadedText(path: path, string: formatted) }
                // A result from another database isn't in this index: read the file itself.
                let indexed = (try? db.content(ofPath: path)) ?? ""
                let plain = indexed.isEmpty ? TextExtractor.text(for: url).text : indexed
                return LoadedText(path: path, string: Self.styled(plain))
            }.value
            if !Task.isCancelled { text = loaded }
        }
    }
}

extension TextPreview {
    /// Plain text set for reading: a slightly larger font, and some room between lines.
    nonisolated static func styled(_ text: String) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = 1.25
        paragraph.paragraphSpacing = 6
        return NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 14),
            .foregroundColor: NSColor.textColor,
            .paragraphStyle: paragraph,
        ])
    }
}

/// Carries text made on a background thread to the main thread, where it's only used from then on.
private struct LoadedText: @unchecked Sendable {
    /// The file it's from.
    let path: String
    let string: NSAttributedString
}

/// A read-only NSTextView: select and copy with the mouse, scroll through long texts.
private struct IndexedTextView: NSViewRepresentable {
    let text: NSAttributedString
    let path: String
    let find: TextFindModel

    func makeCoordinator() -> Coordinator { Coordinator(find: find) }

    final class Coordinator {
        let find: TextFindModel
        var shown: NSAttributedString?
        var path: String?
        init(find: TextFindModel) { self.find = find }
    }

    func makeNSView(context: Context) -> NSScrollView {
        // TextKit 1, because highlights are drawn with the layout manager's temporary attributes.
        let textView = NSTextView(usingTextLayoutManager: false)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.textContainerInset = NSSize(width: 20, height: 16)
        // Black text in a Word file stays readable in Dark Mode, as in TextEdit.
        textView.usesAdaptiveColorMappingForDarkAppearance = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.layoutManager?.allowsNonContiguousLayout = true   // long texts open quickly

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else { return }
        let shown = context.coordinator
        if shown.shown !== text {
            let sameFile = shown.path == path
            let same = sameFile && shown.shown?.isEqual(to: text) == true
            shown.shown = text
            shown.path = path
            if same { return }   // only the file's date changed, say
            let place = textView.visibleRect
            textView.textStorage?.setAttributedString(text)
            if sameFile {
                // Down to there the text has to be laid out, or it's too short to scroll that far.
                if let layout = textView.layoutManager, let container = textView.textContainer {
                    layout.ensureLayout(forBoundingRect: NSRect(x: 0, y: 0, width: place.width, height: place.maxY), in: container)
                }
                textView.scroll(place.origin)
            } else {
                textView.scrollToBeginningOfDocument(nil)
            }
            find.textView = textView
            find.textChanged(sameFile: sameFile)
        } else if find.textView !== textView {
            find.textView = textView
        }
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        if coordinator.find.textView === scrollView.documentView { coordinator.find.textView = nil }
    }
}

/// Finding words in the text preview, like PDFFindModel does for PDFs: every match of the
/// search words (or the words typed in the bar's own box) is highlighted, and the view
/// jumps to the first one.
@MainActor
final class TextFindModel: ObservableObject, PreviewFind {
    @Published var findText = "" { didSet { if findText != oldValue { scheduleFind() } } }
    @Published private(set) var matchCount = 0
    @Published private(set) var currentIndex: Int?
    @Published private(set) var isFinding = false

    /// The words from the main search box (set by WindowState).
    var searchTerms: [String] = [] {
        didSet { if searchTerms != oldValue && findText.isEmpty { scheduleFind() } }
    }
    /// The search's NEAR groups (set by WindowState): only the places where their words are
    /// close are shown, not every match of each word.
    var nearGroups: [QueryParser.NearGroup] = [] {
        didSet { if nearGroups != oldValue && findText.isEmpty { scheduleFind() } }
    }
    /// The text view in the preview (set by IndexedTextView).
    weak var textView: NSTextView?

    /// Each match: its word's range, or for a NEAR spot the ranges of its words.
    private var matches: [NearSpots.Spot] = []
    private var findTask: Task<Void, Never>?
    private enum AfterFinding {
        case goToFirst
        /// The match you were at, for › to go on from.
        case stay(at: Int?)
    }
    private var afterFinding = AfterFinding.goToFirst
    /// Enough for any real reading; stops a one-letter search from highlighting a whole book.
    nonisolated private static let maxMatches = 10_000

    var terms: [String] {
        let typed = findText.trimmingCharacters(in: .whitespacesAndNewlines)
        return typed.isEmpty ? searchTerms : [typed]
    }
    var canStep: Bool { matchCount > 0 }

    func next() { step(by: 1) }
    func previous() { step(by: -1) }

    /// A new text was shown. For the same file, changed, the view stays where it is.
    func textChanged(sameFile: Bool) { scheduleFind(immediately: true, stayingPut: sameFile) }

    private func step(by offset: Int) {
        guard !matches.isEmpty else { return }
        let start = currentIndex ?? (offset > 0 ? -1 : 0)
        show((start + offset + matches.count) % matches.count)
    }

    private func show(_ index: Int) {
        guard matches.indices.contains(index), let view = textView else { return }
        currentIndex = index
        let spot = matches[index]
        guard let first = spot.first, let last = spot.last else { return }
        let range = NSRange(location: first.location, length: NSMaxRange(last) - first.location)
        view.setSelectedRange(range)
        let previous = view.enclosingScrollView?.contentView.bounds.origin
        view.scrollRangeToVisible(range)   // lays out the text down to the match
        if let previous, let scrollView = view.enclosingScrollView,
           let layout = view.layoutManager, let container = view.textContainer {
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let origin = view.textContainerOrigin
            let rect = layout.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: origin.x, dy: origin.y)
            scrollView.showComfortably(rect, from: previous)
        }
        view.showFindIndicator(for: range)
    }

    /// Finds again, a moment later unless `immediately`, so typing doesn't restart it on every key.
    /// Then goes to the first match, unless `stayingPut`.
    private func scheduleFind(immediately: Bool = false, stayingPut: Bool = false) {
        findTask?.cancel()
        if !stayingPut {
            afterFinding = .goToFirst
        } else if !isFinding {   // a find that's cut short ends as it would have
            afterFinding = .stay(at: currentIndex)
        }
        clearHighlights()
        let terms = self.terms
        let near = findText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nearGroups : []
        guard let view = textView, !terms.isEmpty, !view.string.isEmpty else {
            isFinding = false
            return
        }
        isFinding = true
        findTask = Task {
            if !immediately {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
            }
            let text = view.string
            let found = await Task.detached(priority: .userInitiated) { () -> [NearSpots.Spot] in
                if near.isEmpty { return Self.ranges(of: terms, in: text).map { [$0] } }
                let others = NearSpots.terms(terms, outside: near)
                return NearSpots.spots(near: near, terms: others, in: text, limit: Self.maxMatches)
            }.value
            guard !Task.isCancelled, textView === view else { return }
            isFinding = false
            highlight(found)
            switch afterFinding {
            case .goToFirst: show(0)
            case .stay(let match): currentIndex = match.flatMap { found.indices.contains($0) ? $0 : nil }
            }
        }
    }

    private func highlight(_ found: [NearSpots.Spot]) {
        matches = found
        matchCount = found.count
        guard let layout = textView?.layoutManager else { return }
        let colour = NSColor.systemYellow.withAlphaComponent(0.5)
        for range in found.joined() {
            layout.addTemporaryAttribute(.backgroundColor, value: colour, forCharacterRange: range)
        }
    }

    private func clearHighlights() {
        matches = []
        matchCount = 0
        currentIndex = nil
        if let view = textView, let layout = view.layoutManager, let length = view.textStorage?.length {
            layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: length))
        }
    }

    /// Where `terms` occur in `text`, in reading order. Capitals and accents don't matter,
    /// as in the main search.
    nonisolated static func ranges(of terms: [String], in text: String) -> [NSRange] {
        let string = text as NSString
        var found: [NSRange] = []
        for term in terms where !term.isEmpty {
            var rest = NSRange(location: 0, length: string.length)
            while found.count < maxMatches {
                let match = string.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], range: rest)
                guard match.location != NSNotFound else { break }
                found.append(match)
                let end = NSMaxRange(match)
                rest = NSRange(location: end, length: string.length - end)
            }
        }
        return found.sorted { $0.location < $1.location }
    }
}
