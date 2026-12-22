import AppKit
import os
import TrouveCore
@preconcurrency import UserNotifications

/// Giving the index's empty space back to the disk.
///
/// Removing a folder, rebuilding the index or reading files again leaves empty space in the
/// index file, which SQLite keeps for later instead of giving back. Trouvé compacts the index
/// by itself once indexing has been quiet for a while and a good share of the file is empty.
/// Index ▸ Compact Index does it at once, and a notification says how it went.
enum IndexCompaction {
    /// Compact by itself only when at least this share of the file is empty…
    static let automaticShare = 0.25
    /// …and that's at least this much.
    static let automaticMinimumBytes: Int64 = 100 * 1024 * 1024
    /// How long indexing must have been quiet before looking.
    static let quietPeriod: Duration = .seconds(120)

    static let log = Logger(subsystem: "local.trouve.app", category: "compact")

    struct Outcome: Sendable {
        var before: IndexDatabase.SpaceUsage
        var after: IndexDatabase.SpaceUsage
        var seconds: Double
        var files: Int?
    }

    struct NotEnoughDiskSpace: LocalizedError {
        let needed: Int64
        let available: Int64
        var errorDescription: String? {
            "It needs \(bytes(needed)) of free disk space while it works, and there's only \(bytes(available))."
        }
    }

    static func isWorthDoingAutomatically(_ usage: IndexDatabase.SpaceUsage) -> Bool {
        usage.freeShare >= automaticShare && usage.freeBytes >= automaticMinimumBytes
    }

    /// The disk space compacting needs while it runs: a temporary copy of the used part, the
    /// same again in the -wal file, and some room to spare.
    static func spaceNeeded(_ usage: IndexDatabase.SpaceUsage) -> Int64 {
        usage.usedBytes * 2 + 200 * 1024 * 1024
    }

    /// Compacts the index (call off the main thread: it takes about 30 seconds for 1.5 GB).
    static func run(db: IndexDatabase, indexURL: URL) throws -> Outcome {
        let usage = try db.spaceUsage()
        let values = try? indexURL.deletingLastPathComponent()
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let available = values?.volumeAvailableCapacityForImportantUsage, available < spaceNeeded(usage) {
            throw NotEnoughDiskSpace(needed: spaceNeeded(usage), available: available)
        }
        let start = Date()
        let (before, after) = try db.compact()
        let files = try? db.count(filter: SQLFilter(condition: "1", values: []))
        return Outcome(before: before, after: after, seconds: Date().timeIntervalSince(start), files: files)
    }

    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    // MARK: - Saying how it went

    /// The notification's title and text, e.g. "Index compacted" / "“Default” went from 2.8 GB
    /// to 1.4 GB, freeing 1.4 GB (8,635 files indexed). It took 29 seconds."
    static func message(for result: Result<Outcome, any Error>, database: String) -> (title: String, body: String) {
        switch result {
        case .success(let outcome):
            let freed = outcome.before.fileBytes - outcome.after.fileBytes
            let files = outcome.files.map { $0 == 1 ? "1 file" : "\($0.formatted()) files" }
            let seconds = Int(outcome.seconds.rounded())
            let took = seconds < 1 ? "It took under a second." : seconds == 1 ? "It took 1 second." : "It took \(seconds) seconds."
            if freed > 0 {
                return ("Index compacted",
                        "“\(database)” went from \(bytes(outcome.before.fileBytes)) to \(bytes(outcome.after.fileBytes)), "
                        + "freeing \(bytes(freed))\(files.map { " (\($0) indexed)" } ?? ""). \(took)")
            }
            return ("Index already compact",
                    "“\(database)” had no empty space to give back. It's \(bytes(outcome.after.fileBytes))\(files.map { " (\($0))" } ?? "").")
        case .failure(let error):
            return ("Couldn't compact the index", "“\(database)”: \(error.localizedDescription)")
        }
    }

    /// Posts the notification. If notifications for Trouvé are turned off, it says it in an
    /// alert instead, so a compaction you asked for never ends without a word.
    @MainActor static func announce(_ result: Result<Outcome, any Error>, database: String) {
        let (title, body) = message(for: result, database: database)
        Task {
            let center = UNUserNotificationCenter.current()
            let allowed = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            if allowed {
                let content = UNMutableNotificationContent()
                content.title = title
                content.body = body
                let request = UNNotificationRequest(identifier: "compact-\(UUID().uuidString)", content: content, trigger: nil)
                do {
                    try await center.add(request)
                    return
                } catch {
                    log.error("Couldn't post the notification: \(error.localizedDescription, privacy: .public)")
                }
            }
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = body
            alert.runModal()
        }
    }
}

extension DatabaseSession {
    /// Index ▸ Compact Index: compacts now, and a notification says how it went.
    func compactIndexNow() {
        compactionCheck?.cancel()
        compact(automatic: false)
    }

    /// Looks again once indexing has been quiet for `quietPeriod` (called whenever it stops).
    func scheduleCompactionCheck() {
        compactionCheck?.cancel()
        compactionCheck = Task { [weak self] in
            try? await Task.sleep(for: IndexCompaction.quietPeriod)
            guard !Task.isCancelled else { return }
            await self?.compactIfWorthIt()
        }
    }

    private func compactIfWorthIt() async {
        guard indexStatus.progress == nil, !indexStatus.compacting else { return }
        let db = self.db
        let usage = await Task.detached(priority: .utility) { try? db.spaceUsage() }.value
        guard let usage, IndexCompaction.isWorthDoingAutomatically(usage),
              indexStatus.progress == nil, !Task.isCancelled else { return }
        compact(automatic: true)
    }

    private func compact(automatic: Bool) {
        guard !indexStatus.compacting else { return }
        indexStatus.compacting = true
        let db = self.db, url = location.indexURL
        Task {
            let result = await Task.detached(priority: automatic ? .utility : .userInitiated) {
                Result { try IndexCompaction.run(db: db, indexURL: url) }
            }.value
            indexStatus.compacting = false
            if !automatic {
                IndexCompaction.announce(result, database: displayName)
            }
            switch result {
            case .success(let outcome):
                IndexCompaction.log.info("Compacted \(self.location.name, privacy: .public): \(outcome.before.fileBytes) → \(outcome.after.fileBytes) bytes in \(outcome.seconds) s")
            case .failure(let error):
                IndexCompaction.log.error("Couldn't compact \(self.location.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
