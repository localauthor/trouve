import AppKit
import SwiftUI

/// Files dropped on the file list from Finder (or anywhere else) are moved into a folder;
/// with ⌥ held down they're copied instead. Edit ▸ Undo (⌘Z) puts them back.
/// If exactly one folder is selected in the sidebar they go there; otherwise Trouvé asks
/// which folder. (Dropping on the sidebar is different: a dropped folder is watched, and
/// nothing is moved.)
struct FileDropRequest: Identifiable {
    let id = UUID()
    let urls: [URL]
    let copy: Bool
}

extension WindowState {
    /// Called when files are dropped on the file list.
    func dropFiles(_ urls: [URL], copy: Bool) {
        let urls = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else { return }
        if let paths = selectedFolderPaths, paths.count == 1 {
            transfer(urls, to: paths[0], copy: copy)
        } else {
            fileDropRequest = FileDropRequest(urls: urls, copy: copy)
        }
    }

    /// Moves (or copies) the files into `folder`, and lets ⌘Z undo it.
    func transfer(_ urls: [URL], to folder: String, copy: Bool) {
        var done: [(from: URL, to: URL)] = []
        var failed: [String] = []
        let destination = URL(fileURLWithPath: folder, isDirectory: true)
        for url in urls {
            // Already there: moving it would do nothing.
            if !copy && url.deletingLastPathComponent().standardizedFileURL.path == destination.standardizedFileURL.path { continue }
            // Never into itself (a folder dropped into one of its own subfolders).
            if folder == url.path || folder.hasPrefix(url.path + "/") { failed.append(url.lastPathComponent); continue }
            let target = Self.freeName(for: url.lastPathComponent, in: destination)
            do {
                if copy {
                    try FileManager.default.copyItem(at: url, to: target)
                } else {
                    try FileManager.default.moveItem(at: url, to: target)
                    session.fileMoved(from: url.path, to: target.path)
                }
                done.append((url, target))
            } catch {
                failed.append(url.lastPathComponent)
            }
        }
        if !done.isEmpty {
            registerUndo(of: done, copied: copy)
        }
        if !failed.isEmpty {
            errorMessage = "Couldn't \(copy ? "copy" : "move") " + failed.joined(separator: ", ") + "."
        }
    }

    /// "Report.pdf", or "Report 2.pdf" if that name is taken, and so on.
    nonisolated static func freeName(for name: String, in folder: URL) -> URL {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = folder.appendingPathComponent(name)
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let numbered = "\(base) \(number)" + (ext.isEmpty ? "" : ".\(ext)")
            candidate = folder.appendingPathComponent(numbered)
            number += 1
        }
        return candidate
    }

    /// Undo puts moved files back where they were, and moves copies to the Trash.
    /// Redo does the move or copy again.
    private func registerUndo(of done: [(from: URL, to: URL)], copied: Bool) {
        // Only used on the main thread, where the window's undo manager runs undo and redo.
        guard let manager = nsWindow?.undoManager else { return }
        nonisolated(unsafe) let undoManager = manager
        let noun = done.count == 1 ? "“\(done[0].to.lastPathComponent)”" : "\(done.count) Items"
        // The window's undo manager runs undo and redo on the main thread.
        undoManager.registerUndo(withTarget: self) { state in
            MainActor.assumeIsolated {
                var back: [(from: URL, to: URL)] = []
                for (from, to) in done {
                    do {
                        if copied {
                            try FileManager.default.trashItem(at: to, resultingItemURL: nil)
                            back.append((from, to))
                        } else {
                            let original = FileManager.default.fileExists(atPath: from.path)
                                ? Self.freeName(for: from.lastPathComponent, in: from.deletingLastPathComponent())
                                : from
                            try FileManager.default.moveItem(at: to, to: original)
                            state.session.fileMoved(from: to.path, to: original.path)
                            back.append((original, to))
                        }
                    } catch {
                        state.errorMessage = "Couldn't undo for “\(to.lastPathComponent)”: \(error.localizedDescription)"
                    }
                }
                // Redo: the same files, from where they are now.
                let sources = back.map(\.from)
                undoManager.registerUndo(withTarget: state) { state in
                    MainActor.assumeIsolated {
                        state.transfer(sources, to: done[0].to.deletingLastPathComponent().path, copy: copied)
                    }
                }
                undoManager.setActionName(copied ? "Copy of \(noun)" : "Move of \(noun)")
            }
        }
        undoManager.setActionName(copied ? "Copy of \(noun)" : "Move of \(noun)")
    }
}

/// "Move to which folder?" when no single folder is selected in the sidebar.
struct FileDropSheet: View {
    @Environment(WindowState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let request: FileDropRequest
    @State private var chosen: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(request.copy ? "Copy to Which Folder?" : "Move to Which Folder?").font(.headline)
            Text(request.urls.count == 1 ? "“\(request.urls[0].lastPathComponent)”"
                                         : "\(request.urls.count) items")
                .foregroundStyle(.secondary)
            List(selection: $chosen) {
                ForEach(state.session.folderRows) { row in
                    HStack(spacing: 4) {
                        Color.clear.frame(width: CGFloat(row.depth) * 14, height: 1)
                        Label(row.name, systemImage: "folder").lineLimit(1)
                    }
                    .tag(row.path)
                    .help(row.path)
                }
            }
            .frame(minHeight: 260)
            Text("Folders unfolded in the sidebar are listed here. ⌘Z undoes it afterwards.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(request.copy ? "Copy" : "Move") {
                    if let chosen { state.transfer(request.urls, to: chosen, copy: request.copy) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(chosen == nil)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
