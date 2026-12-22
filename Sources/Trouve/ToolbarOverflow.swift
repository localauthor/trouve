import AppKit

/// Brings the search box back from the toolbar's » menu after the window shrinks.
///
/// The toolbar lays itself out as the window changes size, before SwiftUI has given the search
/// box its narrower width (`SearchBox`). With the old, wider width it doesn't fit, so the toolbar
/// moves it into the » menu, and then never looks again, though the narrower box would fit
/// (hiding and showing the sidebar made it look). Setting the display mode makes it lay out
/// again, now with the new width. A box in the » menu has no window, which is how it's noticed.
extension WindowState {
    /// Called when the window is set (a tiling manager can change its size by a lot at once).
    func watchToolbarSize() {
        windowResizeObserver.map(NotificationCenter.default.removeObserver)
        windowResizeObserver = nsWindow.map { window in
            NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: window,
                                                   queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshToolbarSoon() }
            }
        }
    }

    /// After the resize has settled and SwiftUI has caught up, if the box is in the » menu.
    private func refreshToolbarSoon() {
        toolbarRefresh?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.searchField != nil, self.searchFieldIsHidden else { return }
            self.refreshToolbar()
        }
        toolbarRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    /// The search box is in the » menu (or the window isn't showing it).
    var searchFieldIsHidden: Bool { searchField?.window == nil }

    /// Makes the toolbar lay out again. Both changes happen at once, so nothing flickers.
    func refreshToolbar() {
        guard let toolbar = nsWindow?.toolbar else { return }
        let mode = toolbar.displayMode
        toolbar.displayMode = mode == .iconOnly ? .iconAndLabel : .iconOnly
        toolbar.displayMode = mode
    }
}
