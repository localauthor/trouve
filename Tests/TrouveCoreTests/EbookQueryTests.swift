import Testing
@testable import TrouveCore

@Suite struct EbookQueryTests {
    private func found(_ typed: String, title: String = "Emma: A Novel", authors: [String] = ["Jane Austen"]) -> Bool {
        EbookQuery(typed: typed)?.matches(title: title, authors: authors) ?? false
    }

    @Test func plainWordsMustAllBeInTheTitleOrAuthors() {
        #expect(found("emma austen"))
        #expect(found("EMMA"))
        #expect(!found("emma kafka"))
    }

    @Test func nameAndAuthorLookInOnePlace() {
        #expect(found("name:emma a"))
        #expect(!found("name:austen"))
        #expect(found("author:austen"))
        #expect(!found("author:emma"))
        // The screenshot case: "name:emma a" must not match a book just because it has an "a".
        #expect(!found("name:emma a", title: "Dracula: A Novel", authors: ["Bram Stoker"]))
    }

    @Test func typeBookorbitAloneListsEverything() {
        #expect(found("type:bookorbit"))
        #expect(found("type:ebook austen"))
        #expect(EbookQuery(typed: "type:pdf") == nil)
    }

    @Test func lowercaseOperatorsAreWords() {
        #expect(found("crime and punishment", title: "Crime and Punishment", authors: ["Fyodor Dostoevsky"]))
        #expect(!found("crime and punishment", title: "Crime Punishment"))
        #expect(EbookQuery(typed: "crime AND punishment") == nil)
    }

    @Test func accentsDoNotMatter() {
        #expect(found("bronte", title: "Jane Eyre", authors: ["Charlotte Brontë"]))
        #expect(found("author:Brontë", title: "Jane Eyre", authors: ["Charlotte Bronte"]))
        #expect(found("ecole", title: "L’École des femmes"))
    }

    @Test func titleMatchesNeedEveryWordInTheTitle() {
        func inTitle(_ typed: String, _ title: String) -> Bool { EbookQuery(typed: typed)?.titleHasEveryWord(title) ?? false }
        #expect(inTitle("great expectations", "Great Expectations"))
        #expect(inTitle("expectations grea", "Great Expectations"))   // still typing
        #expect(inTitle("ecole", "L’École des femmes"))
        #expect(inTitle("name:emma", "Emma: A Novel"))
        #expect(inTitle("emma author:austen", "Emma: A Novel"))
        #expect(!inTitle("emma austen", "Emma: A Novel"))
        #expect(!inTitle("art", "Heart of Darkness"))
        #expect(!inTitle("author:austen", "Emma: A Novel"))
        #expect(!inTitle("type:bookorbit", "Emma: A Novel"))
    }

    @Test func operatorsItCannotApplyFindNothing() {
        for typed in ["emma OR dracula", "emma -novel", "emma NEAR novel", "kind:pdf emma", "path:/x emma", ""] {
            #expect(EbookQuery(typed: typed) == nil, "\(typed)")
        }
    }
}
