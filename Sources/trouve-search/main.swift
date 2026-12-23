import AppKit
import Foundation
import PDFKit
import TrouveCore

// trouve-search: searches Trouvé's index from the command line (used by emacs/consult-trouve.el).
//
//   trouve-search [--db NAME]... [--all] [--limit N] [--lines N] [--in FOLDER]... [--] QUERY...
//       Searches the main database, or the databases named with --db (the name you see in
//       Trouvé, ignoring case), or every one with --all.
//       One line per file, best first:  path TAB kind TAB pages TAB excerpts [TAB databases]
//       BookOrbit ebooks whose title or author match come after the files (not with --in): path
//       "bookorbit:ID", kind "BookOrbit ebook: Title", no pages or excerpts.
//       Excerpts (up to --lines, default 5) are separated by \u{1E}; each is
//       "page\u{1F}label\u{1F}text": the physical page (0 when unknown) and its printed label
//       ("xii", "36"; the page number when the PDF has no labels, or the index doesn't know
//       them yet). Matches in the text sit between \u{1} and \u{2}.
//       With --all or more than one --db, a fifth field names the databases the file is in,
//       separated by \u{1F}. (A file in several databases is listed once.)
//   trouve-search --file PATH [--db NAME]... [--all] [--] QUERY...
//       Only the file at PATH, with every passage that matches (no --lines needed). Each excerpt
//       has three more parts: about where its match starts, in characters from the start of
//       the text (of the page, for a PDF), the match itself, and the 60 characters after it
//       (to find it in the file).
//   trouve-search --render PAGE PDF OUT [--size PIXELS] [--] QUERY...
//       Draws page PAGE of PDF into the PNG file OUT, with the search terms highlighted. Its
//       longer side is PIXELS long (1800 unless given).
//       Prints a line for each match: "offset TAB down TAB across", where it starts in characters
//       from the start of the page's text, and how far down (from the top) and across (from the
//       left) the page it is, from 0 to 1.
//   trouve-search --list-dbs
//       The databases' names, one per line, the main one first.
//   trouve-search --list-shelves
//       The names of the reading shelves (set in Trouvé ▸ Settings ▸ Reading), one per line.
//       A shelf's name is also the Finder tag that puts a file on it.
//   trouve-search --shelf NAME [--db NAME] [--in FOLDER]...
//       The files on a reading shelf, by its name ("reading now", "up next"): those you
//       put in order in Trouvé first, in that order, then the others by name. One line per file:
//       path TAB kind TAB pages TAB last page TAB its label TAB when (seconds since 1970)
//       The last three are empty when Trouvé hasn't shown the PDF yet.
//       BookOrbit ebooks on the shelf come too: path "bookorbit:ID", kind "BookOrbit ebook: Title"
//       (not with --in: they aren't in any folder).
//   trouve-search --ebook-url bookorbit:ID
//       The web address that reads a BookOrbit ebook (its reader page, else its page), from the
//       library Trouvé last fetched.
//   trouve-search --page PDF [--] QUERY...
//       "page TAB label" of the first page of PDF that contains the search terms (1 if none).
//   trouve-search --terms [--] QUERY...
//       The words and phrases to look for in a file, one per line.
//
// QUERY uses exactly the syntax of Trouvé's search box, including type:pdf, -type:epub, after:30d
// and before:2023-06, and finds and ranks files the same way: the parsing and the search itself
// are the app's own (TrouveCore's QueryParser and IndexDatabase).
// The indexes are opened read-only, so this is safe to run while Trouvé is indexing, and
// searching a database that isn't open in Trouvé doesn't index it.

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(code)
}

// MARK: - Arguments

var limit = 100
var linesPerFile: Int?       // --lines; 5, or with --file every one
var onlyFile: String?        // --file PATH
var render: (page: Int, pdf: String, out: String)?
var renderSize = 1800        // --size
var folders: [String] = []
var pagePDF: String?
var termsOnly = false
var indexOverride: String?   // --index PATH: another index file (for testing)
var databaseNames: [String] = []
var allDatabases = false
var listDatabases = false
var shelfName: String?
var listShelves = false
var ebookURL: String?
var words: [String] = []

var arguments = Array(CommandLine.arguments.dropFirst())
while !arguments.isEmpty {
    let argument = arguments.removeFirst()
    switch argument {
    case "--limit", "--lines":
        guard let value = arguments.first.flatMap(Int.init), value >= 0 else { fail("\(argument) needs a number") }
        if argument == "--limit" { limit = max(1, value) } else { linesPerFile = value }
        arguments.removeFirst()
    case "--file":
        guard let value = arguments.first else { fail("--file needs a file") }
        onlyFile = (value as NSString).expandingTildeInPath; arguments.removeFirst()
    case "--render":
        guard arguments.count >= 3, let number = Int(arguments[0]) else { fail("--render needs PAGE PDF OUT") }
        render = (number, (arguments[1] as NSString).expandingTildeInPath, (arguments[2] as NSString).expandingTildeInPath)
        arguments.removeFirst(3)
    case "--size":
        guard let value = arguments.first.flatMap(Int.init), (1...10_000).contains(value) else { fail("--size needs a number of pixels") }
        renderSize = value; arguments.removeFirst()
    case "--in":
        guard let value = arguments.first else { fail("--in needs a folder") }
        folders.append((value as NSString).expandingTildeInPath); arguments.removeFirst()
    case "--page":
        guard let value = arguments.first else { fail("--page needs a PDF") }
        pagePDF = (value as NSString).expandingTildeInPath; arguments.removeFirst()
    case "--terms":
        termsOnly = true
    case "--db":
        guard let value = arguments.first else { fail("--db needs a database name") }
        databaseNames.append(value); arguments.removeFirst()
    case "--all":
        allDatabases = true
    case "--list-dbs":
        listDatabases = true
    case "--list-shelves":
        listShelves = true
    case "--shelf":
        guard let value = arguments.first else { fail("--shelf needs a shelf's name (see --list-shelves)") }
        shelfName = value; arguments.removeFirst()
    case "--ebook-url":
        guard let value = arguments.first else { fail("--ebook-url needs bookorbit:ID") }
        ebookURL = value; arguments.removeFirst()
    case "--index":
        guard let value = arguments.first else { fail("--index needs a file") }
        indexOverride = (value as NSString).expandingTildeInPath; arguments.removeFirst()
    case "-h", "--help":
        print("""
            usage: trouve-search [--db NAME]... [--all] [--limit N] [--lines N] [--in FOLDER]... QUERY
                   trouve-search --page PDF QUERY
                   trouve-search --file PATH QUERY
                   trouve-search --render PAGE PDF OUT [--size PIXELS] QUERY
                   trouve-search --terms QUERY
                   trouve-search --list-dbs
                   trouve-search --list-shelves
                   trouve-search --ebook-url bookorbit:ID
                   trouve-search --shelf NAME [--db NAME] [--in FOLDER]...
            """)
        exit(0)
    case "--":
        words += arguments; arguments.removeAll()
    default:
        words.append(argument)
    }
}

// MARK: - Databases

/// Trouvé's folder in Application Support.
let supportFolder = IndexDatabase.folderURL
/// Its databases.
let library = DatabaseLibrary(folder: supportFolder.appendingPathComponent("Databases", isDirectory: true))

if listDatabases {
    library.all().forEach { print(library.displayName(of: $0)) }
    exit(0)
}

// MARK: - BookOrbit ebooks (shelved ones, and the library Trouvé last fetched)

let ebookShelfFile = EbookShelfFile.load(from: supportFolder.appendingPathComponent("bookorbit-shelf.json"))
let bookCatalog = BookCatalog.load(from: supportFolder.appendingPathComponent("bookorbit-catalog.json"))

if let ebookURL {
    guard ebookURL.hasPrefix("bookorbit:"), let id = Int(ebookURL.dropFirst("bookorbit:".count)),
          let server = bookCatalog.server ?? ebookShelfFile.server else { fail("No BookOrbit book \(ebookURL)", code: 2) }
    print("\(server)/book/\(id)")
    exit(0)
}

// MARK: - --shelf

let shelves = ShelfList.load(from: supportFolder.appendingPathComponent("shelves.json")).filter { !$0.tag.isEmpty }
if listShelves {
    shelves.forEach { print($0.title) }
    exit(0)
}
if let shelfName {
    guard let shelf = shelves.shelf(typed: shelfName) else {
        fail("No shelf called “\(shelfName)”: there are " + shelves.map(\.title).joined(separator: ", ") + ".", code: 2)
    }
    guard !allDatabases, databaseNames.count <= 1 else { fail("--shelf lists one database at a time", code: 2) }
    let indexURL: URL
    let showsEbooks: Bool
    do {
        let named = try databaseNames.first.map { try library.find(named: $0) }
        indexURL = named?.indexURL
            ?? URL(fileURLWithPath: indexOverride ?? DatabaseLocation.indexForSearch(supportFolder: supportFolder).path)
        // A database with BookOrbit turned off lists no ebooks.
        showsEbooks = (named ?? (indexOverride == nil ? library.main : nil))?.showsBookOrbit ?? true
    } catch {
        fail(error.localizedDescription, code: 2)
    }
    guard FileManager.default.fileExists(atPath: indexURL.path) else { fail("No Trouvé index at \(indexURL.path)") }
    let entries: [ShelfEntry]
    do {
        let store = try ReadingStore(readOnlyAt: indexURL)
        entries = try store.entries(on: shelf, inside: folders.isEmpty ? nil : folders, ebooks: showsEbooks ? ebookShelfFile.books : [])
    } catch {
        fail(error.localizedDescription)
    }
    let clean = { (s: String) in s.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ") }
    var output = ""
    for entry in entries {
        output += "\(clean(entry.path))\t\(clean(entry.title.map { "\(entry.kind): \($0)" } ?? entry.kind))\t\(entry.pages)\t"
        if let last = entry.lastPage {
            let labels = (entry.labels ?? "").isEmpty ? [] : entry.labels!.components(separatedBy: "\n")
            let label = last.page <= labels.count ? labels[last.page - 1] : String(last.page)
            output += "\(last.page)\t\(clean(label))\t\(Int(last.date.timeIntervalSince1970))"
        } else {
            output += "\t\t"
        }
        output += "\n"
    }
    FileHandle.standardOutput.write(output.data(using: .utf8)!)
    exit(0)
}

// MARK: - type:, after:, before: (see QueryParser.filters, shared with the app)

var typed = words.joined(separator: " ")
var filters = QueryParser.Filters()
do {
    (filters, typed) = try QueryParser.filters(from: typed)
} catch {
    fail(error.localizedDescription, code: 2)
}
if filters.wantsFolders { exit(0) }   // folders aren't indexed; only the app lists them

let terms = QueryParser.highlightTerms(from: typed)
/// The search's NEAR groups: their words are shown only where they're close, as in the app.
let nearGroups = QueryParser.nearGroups(from: typed)
let termsOutsideNear = NearSpots.terms(terms, outside: nearGroups)

// MARK: - Finding the terms in a text

let searchOptions: NSString.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

/// A phrase comes from the query without its punctuation ("Mrs. Fairfax, Thornfield" is
/// searched as "Mrs Fairfax Thornfield"), so in the text its words may have any spaces,
/// punctuation or line breaks between them. This is a pattern for that (nil for one word,
/// which is looked for as written, ignoring case and accents).
let phrasePatterns: [String: NSRegularExpression] = Dictionary(uniqueKeysWithValues: terms.compactMap { term in
    let words = term.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    guard words.count > 1 else { return nil }
    let pattern = words.map(NSRegularExpression.escapedPattern(for:)).joined(separator: #"[^\p{L}\p{N}]+"#)
    return (try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])).map { (term, $0) }
})

/// Where `term` first occurs in `range` of `text` (location NSNotFound if it doesn't).
func find(_ term: String, in text: NSString, range: NSRange) -> NSRange {
    if let pattern = phrasePatterns[term] {
        return pattern.firstMatch(in: text as String, range: range)?.range ?? NSRange(location: NSNotFound, length: 0)
    }
    return text.range(of: term, options: searchOptions, range: range)
}

/// Finds one kind of match: the first at or after a location, as the ranges of its words
/// (several for a NEAR group, one for a term), or nil when there are no more.
typealias Finder = (Int) -> NearSpots.Spot?

/// What to look for in `text`. With `near`, the words of NEAR groups count only where they're
/// close; without, every word does (for a text where they aren't, such as one that matched by name).
func finders(in text: NSString, near: Bool) -> [Finder] {
    let words = (near ? termsOutsideNear : terms).map { term -> Finder in
        { location in
            guard location < text.length else { return nil }
            let found = find(term, in: text, range: NSRange(location: location, length: text.length - location))
            return found.location == NSNotFound || found.length == 0 ? nil : [found]
        }
    }
    return words + (near ? nearGroups.map { NearSpots.Finder($0, in: text).next(from:) } : [])
}

/// The whole stretch of a match, from its first word to its last.
func stretch(of spot: NearSpots.Spot) -> NSRange {
    spot.dropFirst().reduce(spot[0], NSUnionRange)
}

/// Every match in a (short) text, or when no NEAR words are close in it, every word.
func allSpots(in text: NSString) -> [NearSpots.Spot] {
    for near in nearGroups.isEmpty ? [false] : [true, false] {
        var spots: [NearSpots.Spot] = []
        for finder in finders(in: text, near: near) {
            var location = 0
            while let spot = finder(location) {
                spots.append(spot)
                location = NSMaxRange(stretch(of: spot))
            }
        }
        if !spots.isEmpty { return spots }
    }
    return []
}

// MARK: - --terms and --page

if termsOnly {
    terms.forEach { print($0) }
    exit(0)
}

/// Spaces, tabs, line and page breaks become one space, so phrases split across lines still match.
func squeezed(_ text: String) -> String {
    text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
}

if let pagePDF {
    guard let document = PDFDocument(url: URL(fileURLWithPath: pagePDF)) else { fail("Could not open \(pagePDF)") }
    for near in nearGroups.isEmpty ? [false] : [true, false] {
        for index in 0..<document.pageCount {
            guard let text = document.page(at: index)?.string as NSString? else { continue }
            if finders(in: text, near: near).contains(where: { $0(0) != nil }) {
                print("\(index + 1)\t\(document.page(at: index)?.label ?? String(index + 1))")
                exit(0)
            }
        }
    }
    print("1\t\(document.page(at: 0)?.label ?? "1")")
    exit(0)
}

// MARK: - --render

if let render {
    guard let document = PDFDocument(url: URL(fileURLWithPath: render.pdf)),
          let page = document.page(at: render.page - 1) else { fail("Could not open page \(render.page) of \(render.pdf)") }
    let text = (page.string ?? "") as NSString
    let box = page.bounds(for: .cropBox)
    for spot in allSpots(in: text) {
        var highest: (down: CGFloat, across: CGFloat)?
        for range in spot {
            // Highlights are added to the copy in memory only; the PDF is never saved.
            for line in page.selection(for: range)?.selectionsByLine() ?? [] {
                let bounds = line.bounds(for: page)
                page.addAnnotation(PDFAnnotation(bounds: bounds, forType: .highlight, withProperties: nil))
                // `bounds` ignores the page's rotation, so what counts as "down" depends on it.
                let right = (bounds.midX - box.minX) / box.width, up = (bounds.midY - box.minY) / box.height
                let place: (down: CGFloat, across: CGFloat)
                switch ((page.rotation % 360) + 360) % 360 {
                case 90: place = (right, up)
                case 180: place = (up, 1 - right)
                case 270: place = (1 - right, 1 - up)
                default: place = (1 - up, right)
                }
                if place.down < highest?.down ?? .infinity { highest = place }
            }
        }
        if let highest { print("\(text.substring(to: spot[0].location).unicodeScalars.count)\t\(highest.down)\t\(highest.across)") }
    }
    // The usual size is enough to read on a Retina screen; thumbnail keeps the page's proportions.
    let image = page.thumbnail(of: NSSize(width: renderSize, height: renderSize), for: .cropBox)
    guard let tiff = image.tiffRepresentation,
          let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { fail("Could not draw the page") }
    do {
        try png.write(to: URL(fileURLWithPath: render.out))
    } catch {
        fail(error.localizedDescription)
    }
    exit(0)
}

// MARK: - Search

let query: QueryParser.Query?   // nil: no words, only type:, after: or before:
do {
    query = try QueryParser.query(from: typed)
} catch {
    fail(error.localizedDescription, code: 2)
}
if query == nil && filters.isEmpty { exit(0) }   // nothing to search for yet

/// What to search: the main database's index (or the one from before databases, if Trouvé
/// hasn't moved it yet), or the databases asked for.
var sources: [CrossSearch.Source] = []
let labelled = allDatabases || databaseNames.count > 1
/// The databases searched, to know whether ebooks belong in the results (none for --index).
var searched: [DatabaseLocation] = []
if allDatabases || !databaseNames.isEmpty {
    var locations: [DatabaseLocation] = []
    do {
        let wanted = allDatabases ? library.all() : try databaseNames.map { try library.find(named: $0) }
        for location in wanted where !locations.contains(location) { locations.append(location) }
        searched = locations
    } catch {
        fail(error.localizedDescription, code: 2)
    }
    for location in locations {
        let name = library.displayName(of: location)
        guard FileManager.default.fileExists(atPath: location.indexURL.path) else {
            if !allDatabases { fail("“\(name)” has no index yet: open it in Trouvé first.") }
            continue   // never opened: nothing indexed
        }
        do {
            sources.append(.init(key: location.name, name: name, db: try IndexDatabase(readOnlyAt: location.indexURL)))
        } catch {
            fail("\(name): \(error.localizedDescription)")
        }
    }
} else {
    if indexOverride == nil { searched = [library.main] }
    let indexPath = indexOverride ?? DatabaseLocation.indexForSearch(supportFolder: supportFolder).path
    guard FileManager.default.fileExists(atPath: indexPath) else { fail("No Trouvé index at \(indexPath)") }
    do {
        sources = [.init(key: "", name: "", db: try IndexDatabase(readOnlyAt: URL(fileURLWithPath: indexPath)))]
    } catch {
        fail(error.localizedDescription)
    }
}

// The same search as in the app, plus the type and date conditions; several databases'
// results merged best first (see CrossSearch).
var results: [CrossSearch.Merged<SearchHit>]
do {
    if let onlyFile {
        // Search the file's folder with no real limit, then keep that file.
        let folder = (onlyFile as NSString).deletingLastPathComponent
        results = try CrossSearch.hits(for: query, filters: filters, inside: [folder], limit: Int(Int32.max), in: sources)
            .filter { $0.item.path == onlyFile }
    } else {
        results = try CrossSearch.hits(for: query, filters: filters, inside: folders, limit: limit, in: sources)
    }
} catch {
    fail(error.localizedDescription)
}
/// Each database's index, by its key, for reading a result's text.
let indexes = Dictionary(sources.map { ($0.key, $0.db) }, uniquingKeysWith: { first, _ in first })

// MARK: - Excerpts

let formFeed: unichar = 0x0C

/// Marks every match in `flat` with \u{1} … \u{2}.
func marked(_ flat: String) -> String {
    let text = flat as NSString
    var ranges: [NSRange] = []
    for range in allSpots(in: text).joined() where !ranges.contains(where: { NSIntersectionRange($0, range).length > 0 }) {
        ranges.append(range)
    }
    var result = ""
    var cursor = 0
    for range in ranges.sorted(by: { $0.location < $1.location }) {
        result += text.substring(with: NSRange(location: cursor, length: range.location - cursor))
        result += "\u{1}" + text.substring(with: range) + "\u{2}"
        cursor = NSMaxRange(range)
    }
    return result + text.substring(from: cursor)
}

/// Text without the characters that separate the output's fields.
let clean = { (s: String) in
    s.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ")
        .replacingOccurrences(of: "\u{1E}", with: " ").replacingOccurrences(of: "\u{1F}", with: " ")
}

/// Up to `maxLines` excerpts from one file's text, each with its page (0 if unknown).
/// A PDF's pages are separated by form feeds (see TextExtractor.pdfText in the app); PDFs
/// indexed before that have none, so their pages are unknown until Trouvé reads them again.
func excerpts(id: Int64, in db: IndexDatabase, isPDF: Bool) -> [(page: Int, place: String, text: String)] {
    guard linesPerFile != 0, !terms.isEmpty else { return [] }
    let content: NSString
    do {
        let text = try db.content(of: id)
        if nearGroups.isEmpty {
            content = text as NSString
        } else {
            // Copied to UTF-16: NEAR reads the words around many places, which is much slower
            // in a Swift string's NSString. (Other searches would only lose time to the copy.)
            let units = Array(text.utf16)
            content = NSString(characters: units, length: units.count)
        }
    } catch {
        fail(error.localizedDescription)
    }
    if !nearGroups.isEmpty {
        let found = excerpts(from: content, isPDF: isPDF, near: true)
        if !found.isEmpty { return found }
    }
    return excerpts(from: content, isPDF: isPDF, near: false)
}

/// The same, from the text itself (see `finders(in:near:)`).
func excerpts(from content: NSString, isPDF: Bool, near: Bool) -> [(page: Int, place: String, text: String)] {
    let maxLines = linesPerFile ?? (onlyFile == nil ? 5 : Int.max)
    let length = content.length
    guard length > 0 else { return [] }
    let knowsPages = isPDF && content.range(of: "\u{C}").location != NSNotFound

    var found: [(page: Int, place: String, text: String)] = []
    var cursor = 0
    var page = 1
    var counted = 0   // form feeds and characters are counted up to here
    var offset = 0
    // Each one's next match, searched for again only once the cursor has passed it
    // (searching for every one from the cursor each time is far too slow for every match).
    let searches = finders(in: content, near: near)
    var next = searches.map { $0(0) }
    while found.count < maxLines, cursor < length {
        // The earliest match from `cursor` on.
        for (index, search) in searches.enumerated() {
            if let spot = next[index], spot[0].location < cursor { next[index] = search(cursor) }
        }
        guard let spot = next.compactMap({ $0 }).min(by: { $0[0].location < $1[0].location }) else { break }
        let best = stretch(of: spot)
        for index in counted..<best.location {
            let unit = content.character(at: index)
            if !UTF16.isTrailSurrogate(unit) { offset += 1 }
            if unit == formFeed {
                page += 1
                if isPDF { offset = 0 }   // counted from the start of the page
            }
        }
        counted = best.location
        // About 60 characters before the match and 140 after its first word (or a little after
        // its last, if NEAR words are farther apart than that), cut at whole words.
        let start = max(0, best.location - 60)
        let end = min(length, max(NSMaxRange(spot[0]) + 140, NSMaxRange(best) + 40))
        var flat = squeezed(content.substring(with: NSRange(location: start, length: end - start)))
            .trimmingCharacters(in: .whitespaces)
        if start > 0, let space = flat.firstIndex(of: " ") { flat = "…" + flat[flat.index(after: space)...] }
        if end < length, let space = flat.lastIndex(of: " ") { flat = String(flat[..<space]) + "…" }
        // With --file, what the preview needs to find this match in the file.
        var place = ""
        if onlyFile != nil {
            let matchEnd = NSMaxRange(best)
            let after = content.substring(with: NSRange(location: matchEnd, length: min(60, length - matchEnd)))
            place = "\u{1F}\(offset)\u{1F}\(clean(content.substring(with: best)))\u{1F}\(clean(after))"
        }
        found.append((knowsPages ? page : 0, place, marked(flat)))
        cursor = end   // the next excerpt starts after this one
    }
    return found
}


var output = ""
for merged in results {
    let result = merged.item
    let origin = merged.origins[0]   // the database it matched best in, whose row `result` is
    guard let db = indexes[origin.key] else { continue }
    let found = excerpts(id: origin.id, in: db, isPDF: result.path.lowercased().hasSuffix(".pdf"))
    // The printed label of each page: one per line, or none when they're just the page numbers
    // (or not known yet: the index is from an older Trouvé).
    let pageLabels = (result.labels ?? "").isEmpty ? [] : result.labels!.components(separatedBy: "\n")
    let label = { (page: Int) in page >= 1 && page <= pageLabels.count ? pageLabels[page - 1] : String(page) }
    let lines = found
        .map { "\($0.page)\u{1F}\(clean(label($0.page)))\u{1F}\(clean($0.text))\($0.place)" }
        .joined(separator: "\u{1E}")
    output += "\(clean(result.path))\t\(clean(result.kind))\t\(max(result.pages, 0))\t\(lines)"
    if labelled { output += "\t" + merged.names.map(clean).joined(separator: "\u{1F}") }
    output += "\n"
}

// BookOrbit ebooks matching by title or author, after the files (they're in no folder).
// Left out when every database searched has BookOrbit turned off.
let ebooksWanted = searched.isEmpty || searched.contains(where: \.showsBookOrbit)
if ebooksWanted, folders.isEmpty, onlyFile == nil, let ebookQuery = EbookQuery(typed: words.joined(separator: " ")) {
    var seenBooks = Set<Int>()
    var found: [(id: Int, title: String)] = []
    for book in ebookShelfFile.books where ebookQuery.matches(title: book.title, authors: book.authors) {
        if seenBooks.insert(book.bookID).inserted { found.append((book.bookID, book.title)) }
    }
    for book in bookCatalog.books where ebookQuery.matches(title: book.title, authors: book.authors) {
        if seenBooks.insert(book.bookID).inserted { found.append((book.bookID, book.title)) }
    }
    for book in found.prefix(max(0, limit - results.count)) {
        output += "bookorbit:\(book.id)\t\(clean("BookOrbit ebook: " + book.title))\t0\t"
        if labelled { output += "\t" }
        output += "\n"
    }
}
FileHandle.standardOutput.write(output.data(using: .utf8)!)
