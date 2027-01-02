import Testing

@testable import Tinycast

/// The `?` scope in the launcher searches Settings through the same catalog as Settings search.
@MainActor
struct SettingsSearchScopeTests {
    @Test(arguments: ["", "   "])
    func aBareScopeListsEveryPaneOnce(_ query: String) {
        let panes = SettingsSearchCatalog.scopeResults(for: query)
        #expect(panes.count == SettingsTab.allCases.count)
        #expect(Set(panes.map(\.tab)) == Set(SettingsTab.allCases))
        #expect(panes.allSatisfy { $0.target == nil }, "every row opens its pane")
    }

    @Test func aScopedSearchLandsOnThePane() {
        #expect(SettingsSearchCatalog.scopeResults(for: "extensions").first?.tab == .extensions)
    }

    @Test func anUnmatchedScopeReturnsNothing() {
        #expect(SettingsSearchCatalog.scopeResults(for: "nothing here matches at all").isEmpty)
    }
}
