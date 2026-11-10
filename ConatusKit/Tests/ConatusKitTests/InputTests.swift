import Testing
@testable import ConatusKit

// Android's InputTest and EscapeLikeTest, and search against the database.

@Suite struct InputTests {
    @Test func textFitsUpToTheLimitCountedTrimmed() {
        #expect(tooLong("  " + String(repeating: "a", count: 10) + "  ", limit: 10) == nil)
        #expect(tooLong(String(repeating: "a", count: 11), limit: 10) == "1 character too long. The limit is 10.")
        #expect(tooLong(String(repeating: "a", count: 15), limit: 10) == "5 characters too long. The limit is 10.")
    }

    @Test func charactersCountAsTheServerCountsThem() {
        // One grapheme, but two UTF-16 units, as JavaScript counts it.
        #expect(tooLong(String(repeating: "😀", count: 6), limit: 10) == "2 characters too long. The limit is 10.")
    }

    @Test func findsWebAddressesWithoutThePunctuationAfterThem() {
        let text = "See https://example.com/a?b=1, or (http://x.org). Not ftp://y.org"
        #expect(linkRanges(text).map { String(text[$0]) } == ["https://example.com/a?b=1", "http://x.org"])
        #expect(linkRanges("no links here").isEmpty)
    }
}

@Suite struct SearchTests {
    private func database(_ titles: [String]) async throws -> ConatusDatabase {
        let db = try ConatusDatabase.inMemory()
        let tasks = titles.enumerated().map { TaskEntity(id: "t\($0.offset)", projectId: "p", content: $0.element) }
        try await db.write { try $0.tasks.upsert(tasks) }
        return db
    }

    private func found(_ db: ConatusDatabase, _ query: String) async throws -> [String] {
        try await db.read { try $0.tasks.search(query) }.map(\.content).sorted()
    }

    @Test func escapesTheWildcardsAndTheEscapeCharacter() {
        #expect(escapeLike(#"50% off a_b c\d"#) == #"50\% off a\_b c\\d"#)
    }

    @Test func wildcardsArePlainCharacters() async throws {
        let db = try await database(["100% done", "100 done", "a_b", "axb", #"c\d"#])
        #expect(try await found(db, "100%") == ["100% done"])
        #expect(try await found(db, "a_b") == ["a_b"])
        #expect(try await found(db, #"c\d"#) == [#"c\d"#])
    }

    @Test func caseIsIgnoredBeyondEnglish() async throws {
        let db = try await database(["ŠALTIBARŠČIAI", "Überraschung", "Москва", "plain"])
        #expect(try await found(db, "šaltibarščiai") == ["ŠALTIBARŠČIAI"])
        #expect(try await found(db, "überRASCHUNG") == ["Überraschung"])
        #expect(try await found(db, "МОСКВА") == ["Москва"])
        #expect(try await found(db, "PLAIN") == ["plain"])
    }

    @Test func theLimitCountsOnlyMatches() async throws {
        let db = try await database((0..<150).map { "other \($0)" } + (0..<120).map { "Žemė \($0)" })
        let results = try await db.read { try $0.tasks.search("žemė") }
        #expect(results.count == 100)
        #expect(results.allSatisfy { $0.content.hasPrefix("Žemė") })
    }
}
