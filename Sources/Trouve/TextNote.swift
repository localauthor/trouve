import Foundation
import PDFKit
import TrouveCore

/// The "Text" line in a file's details: why its text can't be searched. Most files have none.
struct TextNote: Equatable, Sendable {
    var text: String
    var help: String

    /// Opens a PDF without text to see why, so call it off the main thread.
    static func note(for url: URL, in db: IndexDatabase) -> TextNote? {
        // Not in this index (a result from another database): nothing is known about it.
        guard let state = try? db.textState(ofPath: url.path) else { return nil }
        if state.hasText && !state.mostlyMissing { return nil }
        switch state.unread {
        case .onlineOnly:
            return TextNote(text: "Online only: text not searchable",
                            help: "This file isn't downloaded to this Mac. Trouvé reads its text once it is.")
        case .failed:
            return TextNote(text: "Couldn't be read",
                            help: "Trouvé couldn't open this file, so its text isn't searchable. It tries again the next time it starts.")
        case nil:
            break
        }
        guard url.pathExtension.lowercased() == "pdf", isUpToDate(state, url),
              !FileContents.isOnlineOnly(url) else { return nil }
        if state.hasText {
            return TextNote(text: "Most pages have no searchable text (probably a scan)",
                            help: "Only a few pages, such as a cover sheet, have text. Text recognition (OCR) in another app can add the rest.")
        }
        guard let document = PDFDocument(url: url) else {
            return TextNote(text: "Not searchable: can't be opened as a PDF", help: "The file may be damaged.")
        }
        if document.isLocked {
            return TextNote(text: "Not searchable: password-protected",
                            help: "Trouvé can't read the text of a PDF that needs a password to open.")
        }
        return TextNote(text: "No searchable text (probably a scan)",
                        help: "The pages have no text in them, only pictures. Text recognition (OCR) in another app can add it.")
    }

    /// Whether the index has read the file as it is now (a new file is listed before it's read).
    private static func isUpToDate(_ state: TextState, _ url: URL) -> Bool {
        guard let date = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate else { return false }
        return abs(date.timeIntervalSince1970 - state.modified) < 0.0005
    }
}
