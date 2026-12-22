import Foundation
import Testing
@testable import TrouveCore

/// Finding where NEAR words are close, for the excerpt and the preview.
@Suite struct NearSpotsTests {
    /// The text of each spot's ranges, e.g. [["short", "story"]].
    private func spots(_ query: String, in text: String, terms: [String] = []) -> [[String]] {
        let groups = QueryParser.nearGroups(from: query)
        let string = text as NSString
        return NearSpots.spots(near: groups, terms: terms, in: text).map { $0.map(string.substring(with:)) }
    }

    @Test func groups() {
        let groups = QueryParser.nearGroups(from: #"Kafka NEAR/3 "Short Story" prague "#)
        #expect(groups.count == 1)
        #expect(groups.first?.distance == 3)
        #expect(groups.first?.terms == ["kafka", "short story"])
        #expect(QueryParser.nearGroups(from: "kafka prague ").isEmpty)
        #expect(QueryParser.nearGroups(from: "name:(kafka NEAR prague) ").isEmpty)
    }

    @Test func distanceCountsWordsBetween() {
        let text = "a short story. Later a short, sad little story."
        #expect(spots("short NEAR/1 story ", in: text) == [["short", "story"]])
        #expect(spots("short NEAR/3 story ", in: text) == [["short", "story"], ["short", "story"]])
        #expect(spots("short NEAR/0 story ", in: text).count == 1)
    }

    @Test func eitherOrderAndAccents() {
        #expect(spots("kafka NEAR/2 kosice ", in: "In Košice, said Kafka.") == [["Košice", "Kafka"]])
    }

    @Test func farApartIsNotASpot() {
        #expect(spots("kafka NEAR/2 prague ", in: "kafka one two three four prague").isEmpty)
    }

    @Test func phrasesAndPrefixes() {
        #expect(spots(#""short story" NEAR/2 kafka "#, in: "Kafka wrote a short story") == [["Kafka", "short story"]])
        #expect(spots("transl* NEAR/1 kafka ", in: "translating Kafka") == [["translating", "Kafka"]])
    }

    @Test func otherTermsAreAddedInOrder() {
        let found = spots("kafka NEAR/1 prague letters ", in: "letters: Kafka in Prague", terms: ["letters"])
        #expect(found == [["letters"], ["Kafka", "Prague"]])
    }

    @Test func sameWordTwice() {
        #expect(spots("kafka NEAR/1 kafka ", in: "kafka x kafka") == [["kafka", "kafka"]])
        #expect(spots("kafka NEAR/1 kafka ", in: "kafka").isEmpty)
    }
}
