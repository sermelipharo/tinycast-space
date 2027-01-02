import Testing

@testable import Tinycast

/// Saving a clipboard entry as a snippet (⌘S) and coming back from the draft.
@MainActor
struct SnippetDraftTests {
    @Test func closingASnippetDraftRestoresTheClipboardQuerySelectionAndFilter() {
        let state = PaletteSuite.PaletteNavigationTests.searchingLauncher()
        state.push(mode: .clipboard)
        state.query = "reusable"
        state.selection = 3
        state.clipboardFilter = .text
        state.push(mode: .snippetEditor)
        #expect(state.clipboardFilter == .all, "the editor opens with no clipboard filter of its own")

        #expect(state.pop(preservingSelection: true))
        #expect(state.mode == .clipboard)
        #expect(state.query == "reusable")
        #expect(state.restoredSelection == 3)
        #expect(state.clipboardFilter == .text)

        state.restoreSelection(4)
        #expect(state.selection == 4 && state.restoredSelection == 4, "a moved entry replaces both rows")
    }

    @Test(arguments: [
        PaletteSuite.PaletteShortcutTests.Chord(
            testDescription: "⌘S saves a clipboard entry as a snippet", key: "s", command: true,
            expected: .saveAsSnippet),
        PaletteSuite.PaletteShortcutTests.Chord(
            testDescription: "⇧⌘S is no row chord", key: "s", command: true, shift: true, expected: nil),
        PaletteSuite.PaletteShortcutTests.Chord(testDescription: "a bare S stays with the search field", key: "s", expected: nil)
    ])
    func saveAsSnippetChord(_ chord: PaletteSuite.PaletteShortcutTests.Chord) {
        #expect(chord.shortcut == chord.expected)
    }
}
