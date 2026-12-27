import Foundation

// A small reader and writer for PDF objects: just enough to add annotations to a PDF by
// appending to it (see PDFUpdate.swift). Existing bytes are never rewritten.

/// A PDF object.
public indirect enum PDFValue: Equatable, Sendable {
    case null
    case bool(Bool)
    /// As written in the file ("12", "-3.5"), so it's written back exactly.
    case number(String)
    /// The string's bytes.
    case string([UInt8])
    /// Without the slash, its bytes as Latin-1 characters ("#20" already decoded).
    case name(String)
    case array([PDFValue])
    case dictionary(PDFDictionary)
    case reference(Int, Int)
    /// A stream: its dictionary and its bytes as in the file (still encoded).
    case stream(PDFDictionary, [UInt8])

    public var dictionary: PDFDictionary? {
        switch self {
        case .dictionary(let d), .stream(let d, _): d
        default: nil
        }
    }
    public var array: [PDFValue]? { if case .array(let a) = self { a } else { nil } }
    public var name: String? { if case .name(let n) = self { n } else { nil } }
    /// A whole number no farther from 0 than `largest`.
    public var int: Int? {
        guard case .number(let n) = self, let value = Int(n) ?? Double(n).flatMap({ Int(exactly: $0) }),
              (-Self.largest...Self.largest).contains(value) else { return nil }
        return value
    }
    /// Sizes, places in the file and object numbers beyond this (256 TB) come from a damaged file.
    /// They count as no number at all, so adding two that are left can't overflow, which would
    /// crash Trouvé.
    static let largest = 1 << 48
    public var double: Double? { if case .number(let n) = self { Double(n) } else { nil } }
    public var reference: (Int, Int)? { if case .reference(let n, let g) = self { (n, g) } else { nil } }

    /// A whole number, written as PDF writes it.
    public static func int(_ value: Int) -> PDFValue { .number(String(value)) }
    /// A coordinate, to a hundredth of a point.
    public static func real(_ value: Double) -> PDFValue {
        var text = String(format: "%.2f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return .number(text == "-0" ? "0" : text)
    }
    /// A text string (UTF-16 with a byte order mark, which every reader understands).
    public static func text(_ value: String) -> PDFValue {
        .string([0xFE, 0xFF] + value.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] })
    }

    /// A text string's characters.
    public var text: String? {
        guard case .string(let bytes) = self else { return nil }
        if bytes.starts(with: [0xFE, 0xFF]) {
            let units = stride(from: 2, to: bytes.count - 1, by: 2).map { UInt16(bytes[$0]) << 8 | UInt16(bytes[$0 + 1]) }
            return String(decoding: units, as: UTF16.self)
        }
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { return String(decoding: bytes.dropFirst(3), as: UTF8.self) }
        return String(String.UnicodeScalarView(bytes.map { Self.docEncoding[$0] ?? Unicode.Scalar($0) }))
    }

    /// Where PDFDocEncoding, PDF's own 8-bit encoding, differs from Latin-1: dashes, curly quotes…
    private static let docEncoding: [UInt8: Unicode.Scalar] = {
        let accents = "\u{02D8}\u{02C7}\u{02C6}\u{02D9}\u{02DD}\u{02DB}\u{02DA}\u{02DC}"   // from 0x18
        let others = "•†‡…—–ƒ⁄‹›−‰„“”‘’‚™\u{FB01}\u{FB02}ŁŒŠŸŽıłœšž"                         // from 0x80
        var table: [UInt8: Unicode.Scalar] = [0xA0: "€"]
        for (index, scalar) in accents.unicodeScalars.enumerated() { table[0x18 + UInt8(index)] = scalar }
        for (index, scalar) in others.unicodeScalars.enumerated() { table[0x80 + UInt8(index)] = scalar }
        return table
    }()
}

/// A PDF dictionary, keeping the order of its keys.
public struct PDFDictionary: Equatable, Sendable {
    public private(set) var keys: [String] = []
    private var values: [String: PDFValue] = [:]

    public init(_ pairs: [(String, PDFValue)] = []) {
        for (key, value) in pairs { self[key] = value }
    }

    public subscript(key: String) -> PDFValue? {
        get { values[key] }
        set {
            if let newValue {
                if values[key] == nil { keys.append(key) }
                values[key] = newValue
            } else if values.removeValue(forKey: key) != nil {
                keys.removeAll { $0 == key }
            }
        }
    }
}

public enum PDFSyntaxError: Error, Equatable {
    case unexpected(at: Int)
}

/// Reads PDF objects from a file's bytes.
struct PDFParser {
    let bytes: [UInt8]
    var position: Int
    /// How many arrays and dictionaries the value being read is inside.
    private var depth = 0
    /// Far deeper than any real PDF goes. A damaged one could go on until the stack runs out.
    private static let deepest = 100

    /// A place outside the file (a damaged one can name any) is taken as its end, where there's
    /// nothing to read.
    init(_ bytes: [UInt8], at position: Int = 0) {
        self.bytes = bytes
        self.position = (0...bytes.count).contains(position) ? position : bytes.count
    }

    static func isWhitespace(_ byte: UInt8) -> Bool { byte == 0 || byte == 9 || byte == 10 || byte == 12 || byte == 13 || byte == 32 }
    static func isDelimiter(_ byte: UInt8) -> Bool { "()<>[]{}/%".utf8.contains(byte) }
    static func isRegular(_ byte: UInt8) -> Bool { !isWhitespace(byte) && !isDelimiter(byte) }

    var atEnd: Bool { position >= bytes.count }
    var current: UInt8? { position < bytes.count ? bytes[position] : nil }

    mutating func skipWhitespace() {
        while position < bytes.count {
            if Self.isWhitespace(bytes[position]) {
                position += 1
            } else if bytes[position] == UInt8(ascii: "%") {
                while position < bytes.count && bytes[position] != 10 && bytes[position] != 13 { position += 1 }
            } else {
                return
            }
        }
    }

    /// The keyword or number at the position, without moving past it.
    func peekToken() -> String {
        guard !atEnd else { return "" }
        return String(decoding: bytes[position..<tokenEnd], as: UTF8.self)
    }

    private var tokenEnd: Int {
        var end = position
        while end < bytes.count && Self.isRegular(bytes[end]) { end += 1 }
        return end
    }

    mutating func readToken() -> String {
        let token = peekToken()
        position = tokenEnd   // not by the token's length: bytes that aren't text come out longer
        return token
    }

    mutating func expect(_ keyword: String) throws {
        skipWhitespace()
        guard readToken() == keyword else { throw PDFSyntaxError.unexpected(at: position) }
    }

    /// A non-negative whole number, or nil (and the position unchanged).
    mutating func readInteger() -> Int? {
        let start = position
        skipWhitespace()
        let token = peekToken()
        guard !token.isEmpty, token.utf8.allSatisfy({ (48...57).contains($0) }), let value = Int(token), value <= PDFValue.largest else { position = start; return nil }
        position += token.utf8.count
        return value
    }

    mutating func parseValue() throws -> PDFValue {
        skipWhitespace()
        guard let byte = current, depth < Self.deepest else { throw PDFSyntaxError.unexpected(at: position) }
        depth += 1
        defer { depth -= 1 }
        switch byte {
        case UInt8(ascii: "/"):
            position += 1
            return .name(readName())
        case UInt8(ascii: "("):
            return .string(try readLiteralString())
        case UInt8(ascii: "<"):
            if position + 1 < bytes.count && bytes[position + 1] == UInt8(ascii: "<") {
                return .dictionary(try parseDictionary())
            }
            return .string(try readHexString())
        case UInt8(ascii: "["):
            position += 1
            var items: [PDFValue] = []
            while true {
                skipWhitespace()
                guard let next = current else { throw PDFSyntaxError.unexpected(at: position) }
                if next == UInt8(ascii: "]") { position += 1; return .array(items) }
                items.append(try parseValue())
            }
        default:
            let token = readToken()
            guard !token.isEmpty else { throw PDFSyntaxError.unexpected(at: position) }
            switch token {
            case "true": return .bool(true)
            case "false": return .bool(false)
            case "null": return .null
            default:
                guard Double(token) != nil || token == "-" || token == "." else { throw PDFSyntaxError.unexpected(at: position) }
                // "12 0 R" is a reference.
                if token.utf8.allSatisfy({ (48...57).contains($0) }), let number = Int(token), number <= PDFValue.largest {
                    let afterNumber = position
                    if let generation = readInteger() {
                        skipWhitespace()
                        if peekToken() == "R" { position += 1; return .reference(number, generation) }
                    }
                    position = afterNumber
                }
                return .number(token)
            }
        }
    }

    mutating func parseDictionary() throws -> PDFDictionary {
        position += 2   // <<
        var dictionary = PDFDictionary()
        while true {
            skipWhitespace()
            guard let byte = current else { throw PDFSyntaxError.unexpected(at: position) }
            if byte == UInt8(ascii: ">") {
                guard position + 1 < bytes.count, bytes[position + 1] == UInt8(ascii: ">") else { throw PDFSyntaxError.unexpected(at: position) }
                position += 2
                return dictionary
            }
            guard byte == UInt8(ascii: "/") else { throw PDFSyntaxError.unexpected(at: position) }
            position += 1
            let key = readName()
            dictionary[key] = try parseValue()
        }
    }

    private mutating func readName() -> String {
        var name: [UInt8] = []
        while let byte = current, Self.isRegular(byte) {
            if byte == UInt8(ascii: "#"), position + 2 < bytes.count,
               let value = UInt8(String(decoding: bytes[position + 1...position + 2], as: UTF8.self), radix: 16) {
                name.append(value)
                position += 3
            } else {
                name.append(byte)
                position += 1
            }
        }
        return String(name.map { Character(Unicode.Scalar($0)) })
    }

    private mutating func readLiteralString() throws -> [UInt8] {
        position += 1
        var result: [UInt8] = []
        var depth = 1
        while position < bytes.count {
            let byte = bytes[position]
            position += 1
            switch byte {
            case UInt8(ascii: "("):
                depth += 1
                result.append(byte)
            case UInt8(ascii: ")"):
                depth -= 1
                if depth == 0 { return result }
                result.append(byte)
            case UInt8(ascii: "\\"):
                guard position < bytes.count else { throw PDFSyntaxError.unexpected(at: position) }
                let escaped = bytes[position]
                position += 1
                switch escaped {
                case UInt8(ascii: "n"): result.append(10)
                case UInt8(ascii: "r"): result.append(13)
                case UInt8(ascii: "t"): result.append(9)
                case UInt8(ascii: "b"): result.append(8)
                case UInt8(ascii: "f"): result.append(12)
                case 13:   // a line continued
                    if position < bytes.count && bytes[position] == 10 { position += 1 }
                case 10:
                    break
                case UInt8(ascii: "0")...UInt8(ascii: "7"):
                    var value = Int(escaped - UInt8(ascii: "0"))
                    for _ in 0..<2 {
                        guard position < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "7")).contains(bytes[position]) else { break }
                        value = value * 8 + Int(bytes[position] - UInt8(ascii: "0"))
                        position += 1
                    }
                    result.append(UInt8(value & 0xFF))
                default:
                    result.append(escaped)   // \( \) \\ and any other character stand for themselves
                }
            default:
                result.append(byte)
            }
        }
        throw PDFSyntaxError.unexpected(at: position)
    }

    private mutating func readHexString() throws -> [UInt8] {
        position += 1
        var digits: [UInt8] = []
        while position < bytes.count {
            let byte = bytes[position]
            position += 1
            if byte == UInt8(ascii: ">") {
                if digits.count % 2 == 1 { digits.append(0) }
                return stride(from: 0, to: digits.count, by: 2).map { digits[$0] << 4 | digits[$0 + 1] }
            }
            if Self.isWhitespace(byte) { continue }
            guard let digit = UInt8(String(UnicodeScalar(byte)), radix: 16) else { throw PDFSyntaxError.unexpected(at: position) }
            digits.append(digit)
        }
        throw PDFSyntaxError.unexpected(at: position)
    }
}

/// Writes PDF objects.
enum PDFWriter {
    static func write(_ value: PDFValue, into out: inout [UInt8]) {
        switch value {
        case .null: out += Array("null".utf8)
        case .bool(let b): out += Array((b ? "true" : "false").utf8)
        case .number(let n): out += Array(n.utf8)
        case .string(let bytes):
            // Hex, so no byte needs escaping.
            out.append(UInt8(ascii: "<"))
            out += Array(bytes.map { String(format: "%02X", $0) }.joined().utf8)
            out.append(UInt8(ascii: ">"))
        case .name(let name):
            out.append(UInt8(ascii: "/"))
            for character in name.unicodeScalars {
                let byte = UInt8(truncatingIfNeeded: character.value)
                if byte > 32 && byte < 127 && byte != UInt8(ascii: "#") && PDFParser.isRegular(byte) {
                    out.append(byte)
                } else {
                    out += Array(String(format: "#%02X", byte).utf8)
                }
            }
        case .array(let items):
            out.append(UInt8(ascii: "["))
            for (index, item) in items.enumerated() {
                if index > 0 { out.append(32) }
                write(item, into: &out)
            }
            out.append(UInt8(ascii: "]"))
        case .dictionary(let dictionary):
            write(dictionary, into: &out)
        case .reference(let number, let generation):
            out += Array("\(number) \(generation) R".utf8)
        case .stream(var dictionary, let data):
            dictionary["Length"] = .int(data.count)
            write(dictionary, into: &out)
            out += Array("\nstream\n".utf8)
            out += data
            out += Array("\nendstream".utf8)
        }
    }

    static func write(_ dictionary: PDFDictionary, into out: inout [UInt8]) {
        out += Array("<<".utf8)
        for key in dictionary.keys {
            out.append(32)
            write(.name(key), into: &out)
            out.append(32)
            write(dictionary[key]!, into: &out)
        }
        out += Array(" >>".utf8)
    }
}
