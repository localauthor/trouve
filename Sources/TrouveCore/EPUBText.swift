import Foundation

/// Very small HTML → text converter (also used for EPUB chapters).
public enum HTMLText {
    public static func plainText(from html: String) -> String {
        var text = html
        // Drop scripts, styles and comments entirely.
        text = text.replacingOccurrences(of: "(?is)<(script|style)\\b[^>]*>.*?</\\1\\s*>", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?s)<!--.*?-->", with: " ", options: .regularExpression)
        // Replace every remaining tag with a space.
        text = text.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        text = decodeEntities(text)
        // Squeeze runs of spaces and blank lines.
        text = text.replacingOccurrences(of: "[ \\t\\r\\n]+", with: " ", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// Names like "&eacute;". The Latin-1 ones (é, ü, ß…) are listed in character order from U+00A0.
    private static let namedEntities: [String: String] = {
        var table: [String: String] = [
            "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
            "ndash": "–", "mdash": "—", "hellip": "…", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”",
            "bull": "•", "euro": "€", "trade": "™", "Scaron": "Š", "scaron": "š", "Zcaron": "Ž", "zcaron": "ž",
            "OElig": "Œ", "oelig": "œ"
        ]
        let latin1 = """
            nbsp iexcl cent pound curren yen brvbar sect uml copy ordf laquo not shy reg macr \
            deg plusmn sup2 sup3 acute micro para middot cedil sup1 ordm raquo frac14 frac12 frac34 iquest \
            Agrave Aacute Acirc Atilde Auml Aring AElig Ccedil Egrave Eacute Ecirc Euml Igrave Iacute Icirc Iuml \
            ETH Ntilde Ograve Oacute Ocirc Otilde Ouml times Oslash Ugrave Uacute Ucirc Uuml Yacute THORN szlig \
            agrave aacute acirc atilde auml aring aelig ccedil egrave eacute ecirc euml igrave iacute icirc iuml \
            eth ntilde ograve oacute ocirc otilde ouml divide oslash ugrave uacute ucirc uuml yacute thorn yuml
            """.split(separator: " ")
        for (offset, name) in latin1.enumerated() {
            table[String(name)] = String(Character(Unicode.Scalar(UInt32(0xA0 + offset))!))
        }
        table["nbsp"] = " "
        return table
    }()

    /// Turns "&amp;", "&#233;" and "&#xE9;" back into characters.
    private static func decodeEntities(_ text: String) -> String {
        guard text.contains("&"),
              let regex = try? NSRegularExpression(pattern: "&(#x[0-9a-fA-F]+|#[0-9]+|[a-zA-Z]+);") else { return text }
        let source = text as NSString
        var output = ""
        var position = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            output += source.substring(with: NSRange(location: position, length: match.range.location - position))
            let body = source.substring(with: match.range(at: 1))
            var replacement: String?
            if body.hasPrefix("#x") || body.hasPrefix("#X") {
                replacement = UInt32(body.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else if body.hasPrefix("#") {
                replacement = UInt32(body.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else {
                replacement = namedEntities[body] ?? namedEntities[body.lowercased()]
            }
            output += replacement ?? source.substring(with: match.range)
            position = match.range.location + match.range.length
        }
        output += source.substring(from: position)
        return output
    }
}

/// Gets the text out of an EPUB e-book: its title and author, then the chapters in reading order.
///
/// An EPUB is a zip file of web pages. Its parts are read straight out of the zip with macOS's
/// own `unzip` tool (`unzip -p`), so nothing is unpacked onto the disk. Some apps save EPUBs as
/// a folder instead of a zip; those are read directly.
///
/// A book can't be trusted to be well made (or honest), so:
///  • only files that are really inside the book are read: links like "../../secret.txt"
///    and shortcuts (symbolic links) pointing out of a folder book are ignored
///  • no more than `maxBytes` are read from one book, and `maxFileBytes` from one part of it,
///    so a "zip bomb" (a tiny zip that unpacks to gigabytes) can't fill the memory or the disk.
public enum EPUBText {
    /// The most read from one book, all its parts added up (before tags are stripped).
    public static let maxBytes = 200 * 1024 * 1024
    /// The most read from one part of a book (a chapter, the .opf file…).
    public static let maxFileBytes = 64 * 1024 * 1024

    /// The book's text. Chapters stop being added once there are `maxCharacters`.
    /// `maxBytes` and `maxFileBytes` are only changed by tests.
    public static func text(of url: URL, maxCharacters: Int,
                            maxBytes: Int = EPUBText.maxBytes, maxFileBytes: Int = EPUBText.maxFileBytes) -> String {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { return "" }
        let book: EPUBBook = isFolder.boolValue ? FolderBook(root: url) : ZipBook(file: url)
        return text(of: book, maxCharacters: maxCharacters, maxBytes: maxBytes, maxFileBytes: maxFileBytes)
    }

    private static func text(of book: EPUBBook, maxCharacters: Int, maxBytes: Int, maxFileBytes: Int) -> String {
        // Every part of the book, as a path inside it ("OEBPS/chapter1.xhtml").
        // Only these are ever read.
        let entries = book.entries()
        let known = Set(entries)
        var budget = maxBytes
        func read(_ name: String) -> String {
            guard budget > 0, known.contains(name) else { return "" }
            let data = book.read(name, limit: min(budget, maxFileBytes))
            budget -= data.count
            return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        }

        // META-INF/container.xml says where the book's "package" (.opf) file is.
        let container = entries.first { $0.lowercased() == "meta-inf/container.xml" }.map(read) ?? ""
        var opfPath = firstMatch("full-path\\s*=\\s*[\"']([^\"']+)[\"']", in: container)
            .flatMap { resolve(decodePath($0), from: "") }
        if !(opfPath.map { known.contains($0) } ?? false) {
            // No usable container file: look for any .opf file.
            opfPath = entries.first { $0.lowercased().hasSuffix(".opf") }
        }

        var parts: [String] = []
        var chapters: [String] = []
        if let opfPath {
            let opf = read(opfPath)
            // Title, author and other details first, so a search for them finds the book.
            for field in ["title", "creator", "subject", "description", "publisher"] {
                for value in allMatches("<dc:\(field)\\b[^>]*>(.*?)</dc:\(field)>", in: opf) {
                    parts.append(HTMLText.plainText(from: value))
                }
            }
            // The manifest lists every file (id → file); the spine gives the reading order (ids).
            var files: [String: String] = [:]
            for item in allMatches("(<item\\b[^>]*>)", in: opf) {
                if let id = attribute("id", in: item), let href = attribute("href", in: item) {
                    files[id] = href
                }
            }
            let base = (opfPath as NSString).deletingLastPathComponent
            for itemref in allMatches("(<itemref\\b[^>]*>)", in: opf) {
                if let id = attribute("idref", in: itemref), let href = files[id],
                   let path = resolve(decodePath(href), from: base),
                   known.contains(path), !chapters.contains(path) {
                    chapters.append(path)
                }
            }
        }
        if chapters.isEmpty {
            // No usable reading order: take every web page in the book, in name order.
            chapters = entries
                .filter { ["xhtml", "html", "htm"].contains(($0 as NSString).pathExtension.lowercased()) }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }

        var length = parts.reduce(0) { $0 + $1.utf16.count }
        for chapter in chapters where length < maxCharacters && budget > 0 {
            let text = HTMLText.plainText(from: read(chapter))
            length += text.utf16.count
            parts.append(text)
        }
        return parts.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Works out the path inside the book that a link points to, the way a web browser would:
    /// "../Text/ch1.xhtml" from "OEBPS/Styles" is "OEBPS/Text/ch1.xhtml".
    /// Nil for links that leave the book ("../../x") or point to the web.
    static func resolve(_ href: String, from base: String) -> String? {
        guard !href.contains("://") else { return nil }
        var parts = href.hasPrefix("/") ? [] : base.split(separator: "/").map(String.init)
        for part in href.split(separator: "/") {
            switch part {
            case ".": continue
            case "..":
                guard !parts.isEmpty else { return nil }   // would climb out of the book
                parts.removeLast()
            default:
                parts.append(String(part))
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "/")
    }

    /// Runs macOS's `unzip` and returns at most `limit` bytes of what it prints.
    /// If there's more, unzip is stopped.
    fileprivate static func unzip(_ arguments: [String], limit: Int) -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice   // never wait for a typed answer (e.g. a password)
        do {
            try process.run()
        } catch {
            return Data()
        }
        let reader = output.fileHandleForReading
        var data = Data()
        while data.count < limit {
            guard let chunk = try? reader.read(upToCount: min(1 << 20, limit - data.count)), !chunk.isEmpty else { break }
            data.append(chunk)
        }
        if process.isRunning { process.terminate() }
        try? reader.close()
        process.waitUntilExit()
        return data
    }

    // MARK: - Small helpers

    /// Links inside the book may write spaces etc. as %20; strip any "#part" at the end too.
    private static func decodePath(_ href: String) -> String {
        let withoutFragment = href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? href
        return withoutFragment.removingPercentEncoding ?? withoutFragment
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        firstMatch("\\s\(name)\\s*=\\s*[\"']([^\"']*)[\"']", in: tag)
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        allMatches(pattern, in: text).first
    }

    /// The first ( ) group of every match, ignoring capitals; "." also matches line breaks.
    private static func allMatches(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return [] }
        let source = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: source.length)).map {
            source.substring(with: $0.range(at: 1))
        }
    }
}

// MARK: - The two kinds of EPUB book (see EPUBText)

private protocol EPUBBook {
    /// Every file in the book, as paths inside it.
    func entries() -> [String]
    /// Up to `limit` bytes of one of `entries()`.
    func read(_ name: String, limit: Int) -> Data
}

/// An ordinary .epub file (a zip).
private struct ZipBook: EPUBBook {
    let file: URL

    func entries() -> [String] {
        // -Z1: list the names only, one per line.
        let data = EPUBText.unzip(["-Z1", file.path], limit: 16 * 1024 * 1024)
        let list = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        return list.split(separator: "\n").map(String.init).filter { !$0.hasSuffix("/") }
    }

    func read(_ name: String, limit: Int) -> Data {
        // A name starting with "-" would be taken for an option; "\" has a special meaning.
        guard !name.hasPrefix("-"), !name.contains("\\") else { return Data() }
        // -p: send the file's contents to us instead of unpacking it onto the disk.
        return EPUBText.unzip(["-p", file.path, Self.exactPattern(name)], limit: limit)
    }

    /// unzip treats * ? [ as wildcards; "[*]" means a real "*".
    private static func exactPattern(_ name: String) -> String {
        var pattern = ""
        for character in name {
            if "*?[".contains(character) { pattern += "[\(character)]" } else { pattern.append(character) }
        }
        return pattern
    }
}

/// An EPUB saved as a folder.
private struct FolderBook: EPUBBook {
    let root: URL
    private var base: URL { root.resolvingSymlinksInPath().standardizedFileURL }
    private static let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]

    func entries() -> [String] {
        let base = self.base
        let prefix = base.path + "/"
        guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: Array(Self.keys)) else { return [] }
        var names: [String] = []
        for case let url as URL in walker {
            // The walker may spell the folder differently from `base` ("/private/var/…" for
            // "/var/…"), so the path is resolved the same way before it's compared.
            let path = url.resolvingSymlinksInPath().path
            guard let values = try? url.resourceValues(forKeys: Self.keys),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  path.hasPrefix(prefix) else { continue }
            names.append(String(path.dropFirst(prefix.count)))
        }
        return names
    }

    func read(_ name: String, limit: Int) -> Data {
        let url = base.appendingPathComponent(name)
        guard let values = try? url.resourceValues(forKeys: Self.keys),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let handle = try? FileHandle(forReadingFrom: url) else { return Data() }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: limit)) ?? Data()
    }
}
