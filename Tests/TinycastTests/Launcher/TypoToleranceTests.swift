import Testing

@testable import Tinycast

/// A typo is a fallback: it reaches titles only when nothing matches for real.
struct TypoToleranceTests {
    typealias Entry = LauncherSuite.FuzzTests.Entry

    @Test(arguments: [
        ("chorme", ["Google Chrome"], ["Google Chrome"]),
        ("managment", ["Window Management"], ["Window Management"]),
        ("cat", ["Chess"], []),
        ("finder", ["Find My"], [])
    ])
    func aTypoFindsItsTitle(_ query: String, _ titles: [String], _ expected: [String]) {
        #expect(ranked(query, titles.map { Entry($0) }) == expected)
    }

    @Test func aRealMatchHidesTypos() {
        #expect(ranked("safar", [Entry("Sofar", frecency: 900), Entry("Safari")]) == ["Safari"])
    }

    @Test func theCloserTypoRanksFirst() {
        #expect(
            ranked("chrommes", [Entry("Chromebook", frecency: 900), Entry("Chromes")])
                == ["Chromes", "Chromebook"])
    }

    @Test func aTypoReachesTheTitleAlone() {
        #expect(ranked("chorme", [Entry("Browser", subtitle: "Chrome", keywords: ["chrome"])]).isEmpty)
    }

    @Test(arguments: [(3, 0), (6, 1), (9, 2)])
    func theAllowanceGrowsWithTheQuery(_ length: Int, _ typos: Int) {
        #expect(LauncherMatch.allowedTypos(forQueryLength: length) == typos)
    }

    private func ranked(_ query: String, _ candidates: [Entry]) -> [String] {
        LauncherOrder.ranked(
            candidates, query: LauncherOrder.Query(query), sensitivity: .high, limit: 200,
            profile: \.profile, signals: \.signals
        ).map(\.name)
    }
}
