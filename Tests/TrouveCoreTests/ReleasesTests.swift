import Foundation
import Testing
@testable import TrouveCore

struct ReleasesTests {
    @Test func comparesVersionsByNumber() throws {
        let v = { (text: String) in try #require(Releases.Version(text)) }
        #expect(try v("0.10") > v("0.9"))
        #expect(try v("1.0") > v("0.9.9"))
        #expect(try v("0.2.1") > v("0.2"))
        #expect(try v("v0.2") == v("0.2.0"))
    }

    @Test(arguments: ["", "v", "1", "0.2-beta", "0..2", "0.+2", "1.2.3.4", "nightly"])
    func refusesOtherTags(_ text: String) {
        #expect(Releases.Version(text) == nil)
    }

    @Test func picksTheHighestPublishedRelease() throws {
        // Prereleases count: Trouvé's early releases are marked that way.
        let data = Data("""
        [{"tag_name": "v0.9", "draft": true, "prerelease": false},
         {"tag_name": "v0.2", "draft": false, "prerelease": true},
         {"tag_name": "v0.3", "draft": false, "prerelease": true},
         {"tag_name": "nightly", "draft": false, "prerelease": false}]
        """.utf8)
        let newest = try #require(try Releases.newest(in: data))
        #expect(newest.description == "0.3")
        #expect(newest.page.absoluteString == "https://github.com/localauthor/trouve/releases/tag/v0.3")
    }

    @Test func noReleasesOrBadData() throws {
        #expect(try Releases.newest(in: Data("[]".utf8)) == nil)
        #expect(throws: (any Error).self) { try Releases.newest(in: Data(#"{"message": "Not Found"}"#.utf8)) }
    }
}
