import AppKit
import PDFKit
import SwiftUI
import TrouveCore

/// The small windows that change or copy one PDF (its page labels, its outline, some of its
/// pages). They float over Trouvé without blocking it, so you can scroll the preview while you
/// fill one in. One at a time.
@MainActor
final class PDFToolPanel {
    static let shared = PDFToolPanel()
    private var panel: NSPanel?
    /// The Edit Outline window's entries, if that's the window last shown (see OutlineWindow.swift).
    var outline: OutlineModel?

    var isOpen: Bool { panel?.isVisible == true }

    func bringForward() {
        panel?.makeKeyAndOrderFront(nil)
    }

    /// `content` gets what closes the window.
    func show(_ title: String, @ViewBuilder content: (_ close: @escaping () -> Void) -> some View) {
        panel?.close()
        outline = nil
        let controller = NSHostingController(rootView: content { [weak self] in self?.panel?.close() })
        controller.sizingOptions = .preferredContentSize   // grows as rows are added
        let panel = NSPanel(contentViewController: controller)
        panel.styleMask = [.titled, .closable, .utilityWindow]
        panel.title = title
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        self.panel = panel
        panel.center()
        panel.makeKeyAndOrderFront(nil)
    }

    /// Does slow work on a PDF in the background, which quitting waits for. Returns what went
    /// wrong, to show; nil if nothing did.
    static func save(_ work: @escaping @Sendable () throws(PDFUpdate.Problem) -> Void) async -> String? {
        var failure: PDFUpdate.Problem?
        await PendingSaves.shared.run {
            failure = await Task.detached(priority: .userInitiated) { () -> PDFUpdate.Problem? in
                do throws(PDFUpdate.Problem) {
                    try work()
                    return nil
                } catch {
                    return error
                }
            }.value
        }.value
        if case .cantEdit(let why)? = failure { return "Trouvé can’t safely change this PDF (\(why))." }
        return failure?.message
    }
}

extension TrouvePDFView {
    /// A preview of this PDF, in the window nearest the front that has one.
    static func showing(_ url: URL) -> TrouvePDFView? {
        let path = url.resolvingSymlinksInPath().path
        func find(_ view: NSView) -> TrouvePDFView? {
            if let pdf = view as? TrouvePDFView, pdf.document?.documentURL?.resolvingSymlinksInPath().path == path { return pdf }
            for sub in view.subviews { if let found = find(sub) { return found } }
            return nil
        }
        return NSApp.orderedWindows.lazy.compactMap { $0.contentView.flatMap(find) }.first
    }

    /// The page it's on, from 1.
    var currentPageNumber: Int? {
        guard let document, let currentPage else { return nil }
        return document.index(for: currentPage) + 1
    }
}
