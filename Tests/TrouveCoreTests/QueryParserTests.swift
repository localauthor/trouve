import Foundation
import Testing
@testable import TrouveCore

/// What the search box turns into FTS5 text. A trailing space means "done typing"; without it
/// the last word also matches as a prefix (see QueryParser).
@Suite struct QueryParserTests {
    private func match(_ text: String) throws -> String? {
        try QueryParser.query(from: text)?.match
    }

    private func problem(_ text: String) -> String? {
        do {
            _ = try QueryParser.query(from: text)
            return nil
        } catch let problem as QueryParser.Problem {
            return problem.message
        } catch {
            return "unexpected error: \(error)"
        }
    }

    // MARK: Words and phrases

    @Test func nothingToSearchFor() throws {
        #expect(try QueryParser.query(from: "") == nil)
        #expect(try QueryParser.query(from: "   ") == nil)
        #expect(try QueryParser.query(from: "()") == nil)
    }

    @Test func singleWord() throws {
        #expect(try match("kafka ") == #""kafka""#)
    }

    @Test func wordsMustAllAppear() throws {
        #expect(try match("kafka translation ") == #"("kafka" AND "translation")"#)
        #expect(try match("kafka AND translation ") == #"("kafka" AND "translation")"#)
    }

    @Test func quotedPhrase() throws {
        #expect(try match(#""short story" "#) == #""short story""#)
        #expect(try match("“short story” ") == #""short story""#)   // curly quotes
    }

    @Test func punctuationSplitsAWordIntoAPhrase() throws {
        #expect(try match("e-mail ") == #""e mail""#)
    }

    @Test func quotesInsideWordsCantBreakOut() throws {
        #expect(QueryParser.Compiler.quoted(#"a"b"#) == #""a""b""#)
    }

    // MARK: Prefixes

    @Test func lastWordIsAPrefixWhileTyping() throws {
        #expect(try match("transl") == #""transl"*"#)
        #expect(try match("kafka transl") == #"("kafka" AND "transl"*)"#)
        #expect(try match(#""short sto"#) == #""short sto" *"#)
    }

    @Test func explicitStarIsAPrefix() throws {
        #expect(try match("transl* ") == #""transl"*"#)
        #expect(try match("transl* kafka ") == #"("transl"* AND "kafka")"#)
    }

    // MARK: Operators

    @Test func negation() throws {
        #expect(try match("kafka -draft ") == #"("kafka" NOT "draft")"#)
        #expect(try match("kafka NOT draft ") == #"("kafka" NOT "draft")"#)
        #expect(try match("kafka -draft -old ") == #"(("kafka" NOT "draft") NOT "old")"#)
    }

    @Test func negationAloneExcludes() throws {
        let query = try QueryParser.query(from: "-draft -old ")
        #expect(query == QueryParser.Query(match: nil, exclude: #""draft" OR "old""#))
    }

    @Test func hyphenInsideAWordIsNotNegation() throws {
        #expect(try QueryParser.query(from: "e-mail ")?.exclude == nil)
    }

    @Test func or() throws {
        #expect(try match("translation OR translator ") == #"("translation" OR "translator")"#)
        #expect(try match("translation | translator ") == #"("translation" OR "translator")"#)
    }

    @Test func orBindsTighterThanAnd() throws {
        #expect(try match("kafka translation OR translator ")
                == #"("kafka" AND ("translation" OR "translator"))"#)
    }

    @Test func parentheses() throws {
        #expect(try match("(kafka OR kleist) prague ") == #"(("kafka" OR "kleist") AND "prague")"#)
        #expect(try match("(kafka OR kleist") == #"("kafka" OR "kleist"*)"#)   // missing ")" is forgiven
    }

    @Test func operatorsOnlyInCapitals() throws {
        #expect(try match("kafka or kleist ") == #"("kafka" AND "or" AND "kleist")"#)
        #expect(try match("not draft ") == #"("not" AND "draft")"#)
    }

    @Test func operatorStillBeingTypedIsAWord() throws {
        #expect(try match("kafka OR") == #"("kafka" AND "OR"*)"#)
    }

    @Test func danglingOperatorIsIgnored() throws {
        #expect(try match("kafka OR ") == #""kafka""#)
        #expect(try match("OR kafka ") == #""kafka""#)
    }

    @Test func near() throws {
        #expect(try match("kafka NEAR translation ") == #"NEAR("kafka" "translation", 10)"#)
        #expect(try match("kafka NEAR/3 prague ") == #"NEAR("kafka" "prague", 3)"#)
        #expect(try match(#""short story" NEAR/5 kafka "#) == #"NEAR("short story" "kafka", 5)"#)
    }

    // MARK: Fields

    @Test func fields() throws {
        #expect(try match("tag:urgent ") == #"({tags} : ("urgent"))"#)
        #expect(try match("name:report ") == #"({name} : ("report"))"#)
        #expect(try match("text:kafka ") == #"({content} : ("kafka"))"#)
        #expect(try match(#"tag:"travel writing" "#) == #"({tags} : ("travel writing"))"#)
    }

    @Test func folderAsksForFoldersNotAField() throws {
        let (filters, rest) = try QueryParser.filters(from: "folder:teaching ")
        #expect(filters.wantsFolders)
        #expect(rest == "teaching ")
        #expect(filters.isEmpty)

        let negated = try QueryParser.filters(from: "kafka -folder:teaching")
        #expect(!negated.filters.wantsFolders)
        #expect(negated.rest == "kafka ")
    }

    @Test func negatedField() throws {
        #expect(try QueryParser.query(from: "-tag:old ") == QueryParser.Query(match: nil, exclude: #"({tags} : ("old"))"#))
    }

    @Test func unknownFieldIsJustAWord() throws {
        #expect(try match("foo:bar ") == #""foo bar""#)
    }

    // MARK: Accents and case

    @Test func decomposedAccentsArePrecomposed() throws {
        // macOS often writes "š" as "s" + a combining caron; the index stores it precomposed.
        #expect(try match("Kos\u{030C}ice ") == "\"Ko\u{0161}ice\"")
    }

    @Test func caseIsKeptForTheIndexToIgnore() throws {
        #expect(try match("Kafka ") == #""Kafka""#)
    }

    // MARK: Problems

    @Test func negationInsideOr() {
        #expect(problem("kafka OR -draft ") == "“-” and NOT can't be used inside OR")
    }

    @Test func negationWithNothingToLeaveOutFrom() {
        #expect(problem("kafka (-draft -old) ") == "“-” and NOT need something to leave out from, e.g. kafka -draft")
    }

    @Test func nearNeedsWordsOrPhrases() {
        #expect(problem("kafka NEAR (a OR b) ") == "NEAR only works between single words or \"quoted phrases\"")
    }

    @Test func minusAfterField() {
        #expect(problem("tag:-old ") == "Put the “-” in front of the field, e.g. -tag:old")
    }

    // MARK: Highlight terms

    @Test func highlightTerms() {
        #expect(QueryParser.highlightTerms(from: #"kafka "short story" -draft name:report tag:x text:prague"#)
                == ["kafka", "short story", "prague"])
    }

    @Test func highlightTermsSkipSingleLettersFiltersAndDuplicates() {
        #expect(QueryParser.highlightTerms(from: "Kafka a kafka type:pdf after:2024 b") == ["Kafka"])
    }

    @Test func highlightTermsOfASearchThatCantRunStillHighlightTheWords() {
        // The search fails (see negationInsideOr), but what's typed is still highlighted.
        #expect(QueryParser.highlightTerms(from: "kafka OR -draft ") == ["kafka"])
    }

    // MARK: type:, after:, before:

    @Test func typeFilter() throws {
        let (filters, rest) = try QueryParser.filters(from: "kafka type:pdf")
        #expect(filters.conditions == ["(lower(f.path) LIKE ?)"])
        #expect(filters.values as? [String] == ["%.pdf"])
        #expect(try QueryParser.query(from: rest)?.match == #""kafka""#)
    }

    @Test func typeGroupsAndLists() throws {
        let (filters, _) = try QueryParser.filters(from: "type:word,.md")
        #expect(filters.values as? [String] == ["%.doc", "%.docx", "%.md", "%.markdown"])
        #expect(filters.condition == "((lower(f.path) LIKE ? OR lower(f.path) LIKE ? OR lower(f.path) LIKE ? OR lower(f.path) LIKE ?))")
    }

    @Test func negatedType() throws {
        let (filters, _) = try QueryParser.filters(from: "-ext:EPUB")
        #expect(filters.conditions == ["NOT (lower(f.path) LIKE ?)"])
        #expect(filters.values as? [String] == ["%.epub"])
    }

    @Test func dateFilters() throws {
        let (filters, rest) = try QueryParser.filters(from: "after:2024-03 before:2025")
        let calendar = Calendar.current
        let march = calendar.date(from: DateComponents(year: 2024, month: 3, day: 1))!.timeIntervalSince1970
        let year = calendar.date(from: DateComponents(year: 2025, month: 1, day: 1))!.timeIntervalSince1970
        #expect(filters.conditions == ["f.modified >= ?", "f.modified < ?"])
        #expect(filters.values as? [Double] == [march, year])
        #expect(try QueryParser.query(from: rest) == nil)
    }

    @Test func relativeDates() throws {
        let thirtyDays = try #require(QueryParser.date(from: "30d"))
        #expect(abs(Date().timeIntervalSince1970 - thirtyDays - 30 * 86_400) < 2 * 3600)   // DST shifts allowed
        #expect(QueryParser.date(from: "2w") != nil)
        #expect(QueryParser.date(from: "6m") != nil)
        #expect(QueryParser.date(from: "1y") != nil)
        #expect(QueryParser.date(from: "soon") == nil)
        #expect(QueryParser.date(from: "2024-01-02-03") == nil)
    }

    @Test func filterProblems() {
        #expect(throws: QueryParser.Problem.self) { try QueryParser.filters(from: "after:yesterday") }
        #expect(throws: QueryParser.Problem.self) { try QueryParser.filters(from: "type:,") }
        do {
            _ = try QueryParser.filters(from: "before:later")
        } catch {
            #expect(error.localizedDescription == "before: needs a date, like 2024-03 or 30d")
        }
    }

    @Test func filtersOnlyCountAtTheStartOfAWord() throws {
        let (filters, rest) = try QueryParser.filters(from: "mytype:pdf")
        #expect(filters.isEmpty)
        #expect(rest == "mytype:pdf")
    }

    @Test func removingFilters() {
        #expect(QueryParser.removingFilters("kafka type:pdf -type:epub after:30d").trimmingCharacters(in: .whitespaces) == "kafka")
    }
}
