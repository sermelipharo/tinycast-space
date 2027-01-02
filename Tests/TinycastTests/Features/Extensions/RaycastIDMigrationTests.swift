import Foundation
import Testing

@testable import Tinycast

struct RaycastIDMigrationTests {
    @Test func movesWhatWasSavedAgainstOldIDsOnce() throws {
        let domain = "tinycast-tests.raycast-ids.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let ranking = FileManager.default.temporaryDirectory.appending(path: "\(domain).json")
        defer { try? FileManager.default.removeItem(at: ranking) }
        try Data(#"{"extension:brew/search":{"a":1},"com.apple.Safari":{}}"#.utf8).write(to: ranking)
        defaults.set(
            [
                "extension:kinopoisk/searchMovie": "kp", "extension:brew/search": "old",
                "extension-command:raycast-brew/search": "new", "com.apple.Safari": "safari"
            ], forKey: "launcherAliases")
        defaults.set(["extension:toothpick/refresh-all", "command:x"], forKey: "hiddenLauncherItems")
        defaults.set("shortcut", forKey: "hotkey.extensionCommand.extension:orion/tabs")

        RaycastIDMigration.run(defaults: defaults, domain: domain, ranking: ranking)

        #expect(
            defaults.dictionary(forKey: "launcherAliases") as? [String: String] == [
                "extension-command:raycast-kinopoisk/search-movie": "kp",
                "extension-command:raycast-brew/search": "new", "com.apple.Safari": "safari"
            ])
        #expect(
            defaults.stringArray(forKey: "hiddenLauncherItems") == [
                "extension-command:raycast-toothpick/refresh-all", "command:x"
            ])
        #expect(defaults.string(forKey: "hotkey.extensionCommand.raycast-orion/tabs") == "shortcut")
        #expect(defaults.object(forKey: "hotkey.extensionCommand.extension:orion/tabs") == nil)
        let written = try String(contentsOf: ranking, encoding: .utf8)
        #expect(written.contains("raycast-brew") && !written.contains(#""extension:"#))
        #expect(defaults.bool(forKey: RaycastIDMigration.doneKey))
    }
}
