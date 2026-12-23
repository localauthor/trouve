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

    // MARK: - Finder

    /// Every spot of the one NEAR group in `query`, found one at a time.
    private func found(_ query: String, in text: String) throws -> [NearSpots.Spot] {
        let finder = NearSpots.Finder(try #require(QueryParser.nearGroups(from: query).first), in: text as NSString)
        var result: [NearSpots.Spot] = []
        var location = 0
        while let spot = finder.next(from: location) {
            result.append(spot)
            location = spot.map(NSMaxRange).max()!
        }
        return result
    }

    @Test func finderFindsTheSameSpots() throws {
        let texts = [
            "a short story. Later a short, sad little story.",
            "In Košice, said Kafka. Kafka's cafe\u{301} in Kos\u{030C}ice; far one two three four five Kafka",
            "Kafka wrote a short story\u{C}Short stories, a short story by Kafka: translating Kafka",
            "kafka x kafka kafka kafkaesque kafka",
        ]
        let queries = ["short NEAR/1 story ", "short NEAR/3 story ", "kafka NEAR/2 kosice ", "kafka NEAR kosice ",
                       #""short story" NEAR/2 kafka "#, "transl* NEAR/1 kafka ", "kafka NEAR/1 kafka ",
                       "short NEAR/4 story NEAR/4 kafka "]
        for text in texts {
            for query in queries {
                let all = NearSpots.spots(near: QueryParser.nearGroups(from: query), terms: [], in: text)
                #expect(try found(query, in: text) == all, "\(query) in \(text)")
            }
        }
    }

    @Test func finderSkipsPlacesWhereWordsAreFarApart() throws {
        let filler = String(repeating: "one two three ", count: 200)
        let text = "Kafka " + filler + "Prague " + filler + "in Prague, Kafka " + filler + "Kafka"
        let spots = try found("kafka NEAR/3 prague ", in: text)
        #expect(spots.map { $0.map((text as NSString).substring(with:)) } == [["Prague", "Kafka"]])
    }
}
