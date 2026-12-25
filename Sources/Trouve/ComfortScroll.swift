import AppKit

extension NSScrollView {
    /// Scrolls so that `rect` (a search match, in the document view's coordinates) is easy to
    /// read: about a third of the way down, not against the top or bottom edge.
    /// `previous` is where the view was before anything moved it: if the match was already
    /// comfortably in view there, the view goes back there and nothing seems to move.
    func showComfortably(_ rect: NSRect, from previous: NSPoint) {
        guard let documentView else { return }
        let clip = contentView
        var bounds = clip.bounds
        guard bounds.height > 0, clip.frame.height > 0 else { return }
        bounds.origin = previous

        // What a toolbar covers doesn't count. Insets are in points; bounds may be zoomed.
        let scale = bounds.height / clip.frame.height
        let topInset = contentInsets.top * scale
        let height = bounds.height - topInset - contentInsets.bottom * scale
        let flipped = documentView.isFlipped
        // How far below the top of what you can see the match starts.
        let depth = flipped ? rect.minY - bounds.minY - topInset : bounds.maxY - topInset - rect.maxY

        if depth < height * 0.15 || depth + rect.height > height * 0.75 {
            // A very tall match (NEAR words far apart) starts higher, to show more of it.
            let wanted = max(0, min(height / 3, (height - rect.height) / 2))
            bounds.origin.y += flipped ? depth - wanted : wanted - depth
        }
        // Sideways, only when zoomed in so far that the match is out of view.
        if rect.minX < bounds.minX || rect.maxX > bounds.maxX {
            bounds.origin.x = min(rect.minX, rect.midX - bounds.width / 2)
        }
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        reflectScrolledClipView(clip)
    }

    /// Scrolls a few lines down or up (⌃N / ⌃P in Reading View).
    func scrollByLines(down: Bool) {
        guard let documentView else { return }
        let clip = contentView
        guard clip.frame.height > 0 else { return }
        var bounds = clip.bounds
        let step = 60 * bounds.height / clip.frame.height   // 60 points on screen, at any zoom
        bounds.origin.y += down == documentView.isFlipped ? step : -step
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        reflectScrolledClipView(clip)
    }
}
