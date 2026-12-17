import Foundation
import Testing

@testable import Tinycast

/// Spelling suggestions for a word no dictionary knows.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct DictionarySessionTests {
    @Test(arguments: [
        ("a", false), (String(repeating: "a", count: 129), false), ("two words", false), ("123", false),
        ("café", true), ("can't", true)
    ])
    func whichTermsAskForSuggestions(_ term: String, _ accepted: Bool) {
        #expect(DictionarySuggestions.accepts(term) == accepted)
    }

    @Test func echoesDuplicatesBlanksAndPhrasesDropOutInTheCheckersOrder() {
        let words = DictionarySuggestions.words(
            from: [" Reconize ", " Recognize \n", "recognize", "", "recognise", "two words"], for: "reconize")
        #expect(words == ["Recognize", "recognise"])
    }

    @Test func theListIsBounded() {
        #expect(DictionarySuggestions.words(from: (0..<20).map { "word\($0)" }, for: "query").count == 8)
    }

    @Test func aMissShowsSuggestionsAndAHitNeverAsksTheSpellChecker() async throws {
        let probe = Probe()
        let session = DictionarySession(
            findEntry: { term, _ in await probe.entry(term) },
            findSuggestions: { term in
                probe.suggestionQueries.append(term)
                return ["recognize", "recognise"]
            })
        session.lookUp("r")
        session.lookUp(" reconize \n")
        let miss = try #require(await Self.settled(session, on: "reconize"))
        #expect(probe.calls == ["reconize"], "typing is debounced and trimmed")
        #expect(miss.suggestions == ["recognize", "recognise"])

        session.lookUp("mango")
        let hit = try #require(await Self.settled(session, on: "mango"))
        #expect(hit.entry?.term == "mango")
        #expect(hit.suggestions.isEmpty)
        #expect(probe.suggestionQueries == ["reconize"])

        session.lookUp("zzzxqv")
        session.reset()
        #expect(session.lookup == nil)
    }

    @Test func noDefinitionAndNoCandidatesLeaveACompletedEmptyResult() async throws {
        let session = DictionarySession(findEntry: { _, _ in nil }, findSuggestions: { _ in [] })
        session.lookUp("zzzxqv")
        let lookup = try #require(await Self.settled(session, on: "zzzxqv"))
        #expect(lookup.entry == nil && lookup.suggestions.isEmpty)
    }

    private static func settled(_ session: DictionarySession, on term: String) async -> DictionarySession.Lookup? {
        for await lookup in Observations({ session.lookup }) where lookup?.term == term {
            return lookup
        }
        return nil
    }

    @MainActor
    private final class Probe {
        var calls: [String] = []
        var suggestionQueries: [String] = []

        func entry(_ term: String) async -> DictionaryEntry? {
            calls.append(term)
            return term == "mango" ? DictionaryEntry(term: term, plainText: "a fruit") : nil
        }
    }
}
