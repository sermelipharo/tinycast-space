import Testing

@testable import Tinycast

@MainActor
struct RaycastSettingsMigrationTests {
    @Test func readsTheOldEnginesWrappedValues() {
        let text = RaycastSettingsMigration.unwrapped(["string": ["_0": "Ear"]])
        #expect(text as? String == "Ear")
        let flag = RaycastSettingsMigration.unwrapped(["bool": ["_0": true]])
        #expect(flag as? Bool == true)
        #expect(RaycastSettingsMigration.unwrapped("plain") as? String == "plain")
    }
}
