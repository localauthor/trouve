import Testing
@testable import TrouveCore

/// A shelf put in order while some of its entries are hidden.
struct ShelfOrderTests {
    private let hidden = { (key: String) in key.hasPrefix("bookorbit:") }

    @Test func hiddenEbooksKeepTheirPlaces() {
        let old = ["bookorbit:1", "/a", "bookorbit:2", "bookorbit:3", "/b"]
        #expect(ShelfOrder.keeping(hidden, of: old, in: ["/b", "/a"])
                == ["bookorbit:1", "/b", "/a", "bookorbit:2", "bookorbit:3"])
        #expect(ShelfOrder.keeping(hidden, of: old, in: ["/a", "/c", "/b"])
                == ["bookorbit:1", "/a", "bookorbit:2", "bookorbit:3", "/c", "/b"])
    }

    @Test func onlyHiddenOnesComeBack() {
        #expect(ShelfOrder.keeping(hidden, of: ["/gone", "bookorbit:1"], in: ["/a"])
                == ["bookorbit:1", "/a"])
    }
}
