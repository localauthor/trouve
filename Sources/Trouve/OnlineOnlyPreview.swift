import SwiftUI
import TrouveCore

/// Shows `content` (the preview of `item`), unless the file is only online: then a Download
/// button, as opening the file for its preview would download it. That way, going through the
/// list with the arrow keys downloads nothing.
struct OnlineOnlyGate<Content: View>: View {
    let item: FileItem
    let indexer: Indexer
    @ViewBuilder let content: Content
    /// Goes up when a download is done, so the file is looked at again.
    @State private var downloads = 0

    var body: some View {
        // Asked here rather than in a task, so local files (nearly all) show without a gap,
        // and the PDF viewer stays when another PDF is selected. It's one quick `lstat`.
        let _ = downloads
        if FileContents.isOnlineOnly(item.url) {
            OnlineOnlyPreview(item: item, indexer: indexer) { downloads += 1 }
                .id(item.path)
        } else {
            content
        }
    }
}

/// "Only online", with a Download button. It also notices when something else downloads the file.
private struct OnlineOnlyPreview: View {
    let item: FileItem
    let indexer: Indexer
    let downloaded: () -> Void
    @State private var downloading = false
    @State private var problem: String?

    var body: some View {
        ContentUnavailableView {
            Label("Only Online", systemImage: "icloud.and.arrow.down")
        } description: {
            Text(problem ?? "“\(item.name)” isn't downloaded to this Mac (\(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))).")
        } actions: {
            if downloading {
                ProgressView("Downloading…").controlSize(.small)
            } else {
                Button("Download", action: download)
                    .help("Download this file, show it here and make its text searchable")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            let url = item.url
            repeat {
                try? await Task.sleep(for: .seconds(2))
                if Task.isCancelled { return }
            } while await Task.detached(priority: .utility, operation: { FileContents.isOnlineOnly(url) }).value
            guard !Task.isCancelled else { return }
            // In case macOS doesn't report the download as a change.
            indexer.update(paths: [url.path: false])
            downloaded()
        }
    }

    /// Goes on if another file is selected meanwhile; the index then still gets the text.
    private func download() {
        downloading = true
        problem = nil
        let url = item.url, indexer = indexer
        Task {
            let failure = await FileDownload.run(url)
            downloading = false
            if let failure {
                problem = "Couldn't download “\(url.lastPathComponent)”: \(failure)"
            } else {
                indexer.update(paths: [url.path: false])
                downloaded()
            }
        }
    }
}

/// Downloads an online-only file, whichever service it's in.
enum FileDownload {
    /// Waits here, not on Swift's own threads, which mustn't be blocked.
    private static let queue = DispatchQueue(label: "Trouve.download", qos: .userInitiated, attributes: .concurrent)

    /// Returns once the file is on this Mac: nil, or why it couldn't be downloaded.
    nonisolated static func run(_ url: URL) async -> String? {
        await withCheckedContinuation { done in
            queue.async { done.resume(returning: download(url)) }
        }
    }

    /// A coordinated read makes macOS (or the service's own extension) download the file first.
    private nonisolated static func download(_ url: URL) -> String? {
        var problem: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &problem) { _ in }
        if let problem { return problem.localizedDescription }
        return FileContents.isOnlineOnly(url) ? "it's still only online. Check your internet connection." : nil
    }
}
