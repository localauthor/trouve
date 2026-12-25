import Testing
@testable import TrouveCore

@Suite struct RenamedNameTests {
    @Test(arguments: [
        ("a.pdf", "Essay", "Essay.pdf"),
        ("a.pdf", "Essay.", "Essay.pdf"),
        ("a.pdf", "Poems, Vol. 2", "Poems, Vol. 2.pdf"),
        ("a.pdf", "J.Smith", "J.Smith.pdf"),
        ("a.pdf", "Draft v2.1", "Draft v2.1.pdf"),
        ("a.pdf", "Essay.PDF", "Essay.PDF"),
        ("notes.txt", "notes.md", "notes.md"),
        ("notes.txt", "notes.org", "notes.org"),
        ("README", "Read me", "Read me"),
        ("Vol. 2", "Vol. 3", "Vol. 3"),
    ])
    func keepsTheExtensionLeftOff(original: String, typed: String, expected: String) {
        #expect(RenamedName.keepingExtension(of: original, in: typed) == expected)
    }
}
