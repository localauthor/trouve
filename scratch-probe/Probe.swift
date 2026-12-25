import AppKit
import SwiftUI
import TrouveCore

/// Scratch only: drives the real app's own windows with made-up files in an isolated folder.
@MainActor enum Probe {
    static let env = ProcessInfo.processInfo.environment
    static let base = URL(fileURLWithPath: env["PROBE_BASE"]!)
    static let files = base.appendingPathComponent("files")
    static func log(_ s: String) { print("PROBE \(s)"); fflush(stdout) }
    static func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    static func run() {
        Task {
            switch env["PROBE"] {
            case "shelf": await shelf()
            case "keys": await keys()
            case "preview": await preview()
            case "index": await index()
            default: log("no such probe")
            }
            log("END")
            exit(0)
        }
    }

    // MARK: L17

    static func shelf() async {
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 560, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: ReadingSettings().environment(AppModel.shared).environment(AppModel.shared.preferences))
        window.orderFront(nil)
        await wait(1.5)
        let center = NotificationCenter.default
        func fields() -> [NSTextField] { all(NSTextField.self, in: window.contentView!).filter { $0.isEditable } }
        for (which, editing) in [("last", false), ("first", false), ("last", true)] {
            let before = ShelfSettings.shared.shelves
            guard let shelf = which == "last" ? before.last : before.first else { return log("no shelves left") }
            log("removing \(which) shelf \(shelf.title), name being edited: \(editing), shelves: \(before.map(\.title))")
            if editing, let field = fields().first(where: { $0.stringValue == shelf.title }) {
                window.makeFirstResponder(field)
                (field.currentEditor() as? NSTextView)?.insertText("X", replacementRange: NSRange(location: 0, length: 0))
                await wait(0.3)
            }
            center.post(name: Notification.Name("probe-select"), object: shelf.id)
            await wait(0.5)
            center.post(name: Notification.Name("probe-remove"), object: nil)
            await wait(1.0)
            log("after: \(ShelfSettings.shared.shelves.map(\.title)), names shown: \(fields().map(\.stringValue))")
        }
    }

    // MARK: the main window

    static func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        (view as? T).map { [$0] } ?? [] + view.subviews.flatMap { all(type, in: $0) }
    }

    static func open(asText: Bool) async -> WindowState? {
        let model = AppModel.shared
        for _ in 0..<50 where model.windows.first?.nsWindow == nil { await wait(0.1) }
        guard let state = model.windows.first, let window = state.nsWindow else { log("no window"); return nil }
        window.setFrame(NSRect(x: 60, y: 60, width: 1150, height: 760), display: true)
        state.preferences.previewAsText = asText
        state.preferences.previewBelow = false
        state.preferences.showInfo = true
        _ = state.session.addFolders(urls: [files])
        for _ in 0..<100 where state.displayed.count < 41 { await wait(0.2) }
        log("listed \(state.displayed.count) files")
        await wait(2)
        guard let item = state.displayed.first(where: { $0.name == "a.txt" }) else { log("no a.txt"); return nil }
        state.selection = [item.id]
        await wait(2)
        return state
    }

    static func hint(_ field: NSTextField) -> String { field.placeholderString ?? field.placeholderAttributedString?.string ?? "" }

    static func who(_ state: WindowState) -> String {
        guard let window = state.nsWindow, let responder = window.firstResponder else { return "nobody" }
        if responder === window { return "the window" }
        if let editor = responder as? NSTextView {
            if editor === state.searchField?.currentEditor() { return "SEARCH BOX" }
            if let field = editor.delegate as? NSTextField { return "field '\(hint(field))' (\(type(of: field)))" }
            return "text view \(type(of: editor))"
        }
        return "\(type(of: responder))"
    }

    // MARK: L16

    static func keys() async {
        guard let state = await open(asText: true), let window = state.nsWindow else { return }
        if env["PROBE_ACTIVE"] == "1" { NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil); await wait(0.5) }
        log("window is key: \(window.isKeyWindow)")
        let editable = all(NSTextField.self, in: window.contentView!).filter { $0.isEditable }
        log("fields: \(editable.map { "\(type(of: $0)) '\(hint($0))'" })")
        func type(_ character: String) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: window.windowNumber, context: nil, characters: character,
                                         charactersIgnoringModifiers: character, isARepeat: false, keyCode: 4)!
            state.noteKey(event)   // as KeyboardRouter does for each key press, before it's typed
            (window.firstResponder as? NSTextView)?.insertText(character, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        for name in ["comment", "Find in"] {
            guard let field = editable.first(where: { (hint($0)).contains(name) }) else { log("no field for \(name)"); continue }
            // 1. By itself: typing while files change and the list updates.
            window.makeFirstResponder(field)
            await wait(0.3)
            log("[\(name)] starts in \(who(state))")
            var last = who(state)
            for step in 0..<24 {
                if step % 3 == 0 { try? "changed \(step) \(name)".write(to: files.appendingPathComponent("f\(step).txt"), atomically: true, encoding: .utf8) }
                if step == 6 { try? "new".write(to: files.appendingPathComponent("new \(name).txt"), atomically: true, encoding: .utf8) }
                type("h")
                for _ in 0..<5 {
                    await wait(0.1)
                    let now = who(state)
                    if now != last { log("[\(name)] step \(step): keyboard went from \(last) to \(now)"); last = now }
                }
            }
            log("[\(name)] after typing 24 h: field has \(field.stringValue.count), search box has '\(state.searchText)'")
            state.searchText = ""
            await wait(1.5)
            // 2. When something does take it: what SwiftUI does to the search box as the list updates.
            for thief in ["the window", "the list"] {
                window.makeFirstResponder(field)
                await wait(0.2)
                type("h")
                await wait(0.1)
                let table = all(NSTableView.self, in: window.contentView!).max { $0.numberOfRows < $1.numberOfRows }
                window.makeFirstResponder(thief == "the list" ? table : nil)
                await wait(0.5)
                log("[\(name)] \(thief) took the keyboard; half a second later it's in \(who(state))")
            }
            window.makeFirstResponder(nil)
            await wait(2.2)
        }
        // The search box still gets it back.
        state.focusSearchField(); type("h"); await wait(0.1); window.makeFirstResponder(nil); await wait(0.5)
        log("[search] the window took the keyboard; half a second later it's in \(who(state)), text '\(state.searchText)'")
    }

    // MARK: L14

    static func capture(_ window: NSWindow, _ name: String) {
        typealias Make = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return log("can't capture") }
        guard let image = unsafeBitCast(symbol, to: Make.self)(.null, 8, UInt32(window.windowNumber), 1)?.takeRetainedValue() else { return log("no image") }
        let url = base.appendingPathComponent(name)
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
        log("saved \(url.path)")
    }

    static func lines(_ word: String, extra: Int = 0) -> String {
        (1...(300 + extra)).map { "Line \($0) \(word) apple" }.joined(separator: "\n")
    }

    static func preview() async {
        let a = files.appendingPathComponent("a.txt")
        guard let state = await open(asText: false), let window = state.nsWindow else { return }
        window.orderFront(nil)
        await wait(2)
        capture(window, "quicklook-1-before.png")
        try? lines("CHANGED-ONCE").write(to: a, atomically: true, encoding: .utf8)
        await wait(7)
        capture(window, "quicklook-2-after.png")
        // As text.
        state.preferences.previewAsText = true
        state.searchText = "apple"
        await wait(4)
        if state.selection.isEmpty, let item = state.displayed.first(where: { $0.name == "a.txt" }) { state.selection = [item.id]; await wait(2) }
        guard let view = state.textFind.textView else { return log("no text view") }
        for _ in 0..<150 { state.textFind.next() }
        await wait(1)
        func report(_ when: String) {
            let now = state.textFind.textView
            log("\(when): same view \(now === view), match \(state.textFind.currentIndex.map { $0 + 1 } ?? 0) of \(state.textFind.matchCount), scrolled to \(Int(now?.visibleRect.minY ?? -1)) of \(Int(now?.frame.height ?? -1)), says \(now?.string.components(separatedBy: " ").dropFirst(2).first ?? "nothing")")
        }
        report("text before")
        capture(window, "text-1-before.png")
        try? lines("CHANGED-TWICE", extra: 20).write(to: a, atomically: true, encoding: .utf8)
        await wait(7)
        report("text after a change")
        capture(window, "text-2-after.png")
        view.scroll(NSPoint(x: 0, y: 500))
        await wait(0.5)
        report("scrolled by hand")
        try? lines("CHANGED-AGAIN", extra: 20).write(to: a, atomically: true, encoding: .utf8)
        await wait(7)
        report("text after another change")
        state.textFind.next()
        await wait(0.3)
        report("after ›")
    }

    // MARK: L8, L9

    static func index() async {
        let location = DatabaseLocation(url: base.appendingPathComponent("Index.trouvedb"))
        try? FileManager.default.createDirectory(at: location.url, withIntermediateDirectories: true)
        guard let db = try? IndexDatabase(fileURL: location.indexURL) else { return log("no index") }
        let indexer = Indexer(db: db, location: location, settings: DatabaseSettingsStore(url: location.settingsURL))
        let books = base.appendingPathComponent("Books"), away = base.appendingPathComponent("Books away")
        let fm = FileManager.default
        for folder in 0..<40 {
            let url = books.appendingPathComponent("folder \(folder)")
            try? fm.createDirectory(at: url, withIntermediateDirectories: true)
            for file in 0..<250 { fm.createFile(atPath: url.appendingPathComponent("\(file).txt").path, contents: Data("x\(file)".utf8)) }
        }
        let root = books.canonicalPath
        final class Last { var at = Date(); var idle = false }
        let last = Last()
        indexer.onProgress = { last.idle = $0 == nil; last.at = Date() }
        func finish() async {
            await wait(0.3)
            while !(last.idle && Date().timeIntervalSince(last.at) > 0.8) { await wait(0.1) }
        }
        func count() -> Int { (try? db.count(filter: SQLFilter(condition: "1", values: []))) ?? -1 }
        indexer.configure(roots: [root], excluded: [])
        indexer.scanAll(); await finish()
        let started = Date()
        indexer.scanAll(); await finish()
        log("indexed \(count()) files; a scan without changes takes about \(String(format: "%.2f", last.at.timeIntervalSince(started))) s")
        // The drive goes away during a scan (the folder is renamed, so it's no longer at its path).
        var left: [Int] = []
        for delay in [0.0, 0.02, 0.05, 0.08, 0.12, 0.2, 0.3, 0.45] {
            indexer.scanAll()
            await wait(delay)
            try? fm.moveItem(at: books, to: away)
            await finish()
            left.append(count())
            try? fm.moveItem(at: away, to: books)
            indexer.scanAll(); await finish()
        }
        log("still indexed after the folder went away during a scan, 8 times: \(left)")
        // It goes away just before a change in it is handled.
        try? fm.moveItem(at: books, to: away)
        indexer.update(paths: ["\(root)/folder 1/1.txt": false, "\(root)/folder 2": true])
        await wait(1.5)
        log("still indexed after a change was handled with the folder away: \(count())")
        try? fm.moveItem(at: away, to: books)
        indexer.scanAll(); await finish()
        // A folder whose files' details can't be read for a moment.
        for mode in [0o444, 0o000] {
            try? fm.setAttributes([.posixPermissions: mode], ofItemAtPath: "\(root)/folder 3")
            indexer.scanAll(); await finish()
            log("still indexed with folder 3 set to \(String(mode, radix: 8)): \(count())")
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: "\(root)/folder 3")
            indexer.scanAll(); await finish()
        }
        log("back to \(count())")
        // Files that are really gone are still forgotten.
        for file in 0..<10 { try? fm.removeItem(atPath: "\(root)/folder 4/\(file).txt") }
        indexer.update(paths: Dictionary(uniqueKeysWithValues: (0..<10).map { ("\(root)/folder 4/\($0).txt", false) }))
        await wait(1.5)
        log("10 deleted, told so: \(count())")
        try? fm.removeItem(atPath: "\(root)/folder 5")
        indexer.scanAll(); await finish()
        log("and a folder of 250, found by a scan: \(count())")
        db.close()
    }
}
