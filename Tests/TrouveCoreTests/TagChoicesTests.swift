import Testing
@testable import TrouveCore

/// The Tags window saves only what you changed in it.
struct TagChoicesTests {
    private let loaded = TagChoices(["on": true, "off": false, "mixed": nil])

    @Test func untouchedTagsAreNotSaved() {
        #expect(loaded.changes.isEmpty)
        #expect(loaded["on"] == true)
        #expect(loaded["off"] == false)
        #expect(loaded["mixed"] == nil)
        #expect(loaded["unknown"] == false)
    }

    @Test func clickedTagsAre() {
        var choices = loaded
        choices.toggle("on")
        choices.toggle("mixed")   // mixed → on
        #expect(choices["on"] == false)
        #expect(choices["mixed"] == true)
        #expect(choices.changes == ["on": false, "mixed": true])
        choices.toggle("mixed")   // → off, for every file
        #expect(choices.changes == ["on": false, "mixed": false])
    }

    @Test func aBoxClickedBackIsNotAChange() {
        var choices = loaded
        for tag in ["on", "off"] { choices.toggle(tag); choices.toggle(tag) }
        #expect(choices == loaded)
    }

    @Test func aTypedTagIsAlwaysPutOn() {
        var choices = loaded
        choices.turnOn("on")     // the index may be behind: Finder may have taken it off
        choices.turnOn("new")
        #expect(choices.changes == ["on": true, "new": true])
    }
}
