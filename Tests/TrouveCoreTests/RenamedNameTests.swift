import Testing
@testable import TrouveCore

@Suite struct RenamedNameTests {
    @Test func onlyTheBaseIsEdited() {
        let name = RenamedName("Poems, Vol. 1.pdf")
        #expect(name.base == "Poems, Vol. 1")
        #expect(name.ending == "pdf")
        #expect(name.name(with: "Poems, Vol. 2") == "Poems, Vol. 2.pdf")
        #expect(name.name(with: "J.Smith") == "J.Smith.pdf")
        #expect(name.name(with: "notes.md") == "notes.md.pdf")
    }

    @Test func theExtensionIsNotAddedTwice() {
        let name = RenamedName("a.PDF")
        #expect(name.name(with: "Essay.pdf") == "Essay.PDF")
        #expect(name.name(with: "Essay.") == "Essay.PDF")
        #expect(name.name(with: ".pdf") == "")
        #expect(name.name(with: "  ") == "")
    }

    @Test(arguments: ["README", "Vol. 2", ".profile", "Draft."])
    func aNameWithoutAnExtensionIsEditedWhole(original: String) {
        let name = RenamedName(original)
        #expect(name.base == original)
        #expect(name.ending == nil)
        #expect(name.name(with: "notes.md") == "notes.md")
    }

    @Test func aFolderHasNoExtension() {
        #expect(RenamedName("site.old", isFolder: true).base == "site.old")
    }
}
