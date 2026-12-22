import PDFKit
import SwiftUI
import TrouveCore

/// Finding words inside the PDF shown in the preview.
///
/// While you search, every match of your search words is highlighted in the PDF and the
/// preview jumps to the first one. The bar above the PDF shows "3 of 17" with ‹ › buttons
/// (also ⌘G / ⇧⌘G), and has its own box for finding other words in that PDF.
@MainActor
final class PDFFindModel: NSObject, ObservableObject, PreviewFind {
    /// Words typed in the bar's own box. When empty, the words of the main search are used.
    @Published var findText = "" { didSet { if findText != oldValue { scheduleFind() } } }
    @Published private(set) var matchCount = 0
    @Published private(set) var currentIndex: Int?   // which match is shown (0-based)
    @Published private(set) var isFinding = false

    /// The PDF viewer in the preview (set by PDFPreview).
    weak var pdfView: PDFView? {
        didSet { if pdfView !== oldValue { scheduleFind(immediately: true) } }
    }
    /// The words from the main search box (set by AppState).
    var searchTerms: [String] = [] {
        didSet { if searchTerms != oldValue && findText.isEmpty { scheduleFind() } }
    }

    /// The search's NEAR groups (set by WindowState): only the places where their words are
    /// close are shown, not every match of each word.
    var nearGroups: [QueryParser.NearGroup] = [] {
        didSet { if nearGroups != oldValue && findText.isEmpty { scheduleFind() } }
    }

    /// Back or Forward between files is returning to this PDF, at this page (0-based):
    /// it opens there (see PageTracker), and finding doesn't jump to the first match.
    var placeToRestore: (path: String, page: Int)?
    /// This find is for a PDF being returned to: it doesn't move the view.
    private var keepingPlace = false

    private var matches: [PDFSelection] = []
    private var nearTask: Task<Void, Never>?
    private var jumpedToFirst = false
    private weak var searchedDocument: PDFDocument?
    private var pending: DispatchWorkItem?

    /// What's being looked for now.
    var terms: [String] {
        let typed = findText.trimmingCharacters(in: .whitespacesAndNewlines)
        return typed.isEmpty ? searchTerms : [typed]
    }

    // MARK: - Moving between matches

    func next() { step(by: 1) }
    func previous() { step(by: -1) }

    var canStep: Bool { matchCount > 0 }

    private func step(by offset: Int) {
        guard !matches.isEmpty else { return }
        let start = currentIndex ?? (offset > 0 ? -1 : 0)
        let index = (start + offset + matches.count) % matches.count
        // A step to another match is a jump you can go back from (see PDFJumps.swift).
        if let view = pdfView as? TrouvePDFView {
            view.jump { show(index) }
        } else {
            show(index)
        }
    }

    private func show(_ index: Int) {
        guard matches.indices.contains(index), let view = pdfView else { return }
        currentIndex = index
        let match = matches[index]
        view.setCurrentSelection(match, animate: false)
        view.go(to: match)
    }

    // MARK: - Finding

    /// Starts a new find a moment later, so typing doesn't restart it on every key.
    func scheduleFind(immediately: Bool = false) {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.startFind() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (immediately ? 0 : 0.3), execute: work)
    }

    private func startFind() {
        pending = nil
        if let old = searchedDocument, old.isFinding { old.cancelFindString() }
        nearTask?.cancel()
        nearTask = nil
        matches = []
        currentIndex = nil
        matchCount = 0
        jumpedToFirst = false
        keepingPlace = false
        pdfView?.highlightedSelections = nil
        pdfView?.clearSelection()

        let terms = self.terms
        // Returning to this PDF (Back or Forward between files): PageTracker has turned to
        // the page, and the find shouldn't move away from it.
        if let place = placeToRestore, let document = pdfView?.document, place.path == document.documentURL?.path {
            placeToRestore = nil
            keepingPlace = true
        }
        guard let document = pdfView?.document, !terms.isEmpty else {
            isFinding = false
            searchedDocument = nil
            return
        }
        searchedDocument = document
        isFinding = true
        jumpedToFirst = keepingPlace   // already "jumped": stay where you are
        if findText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !nearGroups.isEmpty {
            findNear(in: document, terms: terms)
            return
        }
        document.delegate = self
        // Capitals and accents don't matter, as in the main search.
        document.beginFindStrings(terms, withOptions: [.caseInsensitive, .diacriticInsensitive])
    }


    /// NEAR searches: PDFKit can only find single strings, so each page's text is searched
    /// for the places where the NEAR words are close (and for the other search words).
    /// Page by page, letting the window respond in between.
    private func findNear(in document: PDFDocument, terms: [String]) {
        let near = nearGroups
        let others = NearSpots.terms(terms, outside: near)
        let colour = NSColor.systemYellow.withAlphaComponent(0.5)
        nearTask = Task { [weak self] in
            for index in 0..<document.pageCount {
                guard !Task.isCancelled, let self else { return }
                if let page = document.page(at: index), let text = page.string {
                    for spot in NearSpots.spots(near: near, terms: others, in: text) {
                        guard let selection = page.selection(for: spot[0]) else { continue }
                        for range in spot.dropFirst() {
                            if let more = page.selection(for: range) { selection.add(more) }
                        }
                        selection.color = colour
                        self.matches.append(selection)
                    }
                    self.matchCount = self.matches.count
                    if !self.jumpedToFirst && !self.matches.isEmpty {
                        self.jumpedToFirst = true
                        self.show(0)
                    }
                }
                if index % 10 == 9 { self.pdfView?.highlightedSelections = self.matches }
                await Task.yield()
            }
            guard !Task.isCancelled, let self else { return }
            self.pdfView?.highlightedSelections = self.matches
            self.isFinding = false
        }
    }
}

// PDFKit calls these on the main thread while it searches.
extension PDFFindModel: @preconcurrency PDFDocumentDelegate {
    func didMatchString(_ instance: PDFSelection) {
        guard instance.pages.first?.document === searchedDocument else { return }
        instance.color = NSColor.systemYellow.withAlphaComponent(0.5)
        matches.append(instance)
        matchCount = matches.count
        if !jumpedToFirst {
            // Jump to the first match as soon as it's found.
            jumpedToFirst = true
            show(0)
        }
        if matches.count <= 50 || matches.count % 50 == 0 {
            pdfView?.highlightedSelections = matches
        }
    }

    func documentDidEndDocumentFind(_ notification: Notification) {
        guard (notification.object as? PDFDocument) === searchedDocument else { return }
        isFinding = false
        guard let document = searchedDocument, !matches.isEmpty else { return }
        // With several words, matches come in word by word: put them in page order.
        let shown = currentIndex.map { matches[$0] }
        matches.sort { a, b in
            let pageA = a.pages.first.map(document.index(for:)) ?? 0
            let pageB = b.pages.first.map(document.index(for:)) ?? 0
            if pageA != pageB { return pageA < pageB }
            let boxA = a.pages.first.map { a.bounds(for: $0) } ?? .zero
            let boxB = b.pages.first.map { b.bounds(for: $0) } ?? .zero
            if abs(boxA.midY - boxB.midY) > 2 { return boxA.midY > boxB.midY }   // PDF pages count up from the bottom
            return boxA.minX < boxB.minX
        }
        pdfView?.highlightedSelections = matches
        matchCount = matches.count
        if let shown, let index = matches.firstIndex(where: { $0 === shown }) {
            currentIndex = index
        }
        if terms.count > 1 && !keepingPlace { show(0) }   // the real first match, now that they're in order
    }
}
