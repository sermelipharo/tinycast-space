import Foundation

/// tinycast-space: the native host names a Raycast command differently, so what was saved against
/// the old id (aliases, hidden rows, shortcuts, favorites, ranking) is renamed once.
nonisolated enum RaycastIDMigration {
    static let doneKey = "spaceRaycastIDsMigrated"
    private static let hotKeyPrefix = "hotkey.extensionCommand."

    static func run() {
        guard let domain = Bundle.main.bundleIdentifier else { return }
        run(
            defaults: .standard, domain: domain,
            ranking: AppPaths.applicationSupport().appending(path: "launcher-ranking.json"))
    }

    static func run(defaults: UserDefaults, domain: String, ranking: URL) {
        guard !defaults.bool(forKey: doneKey) else { return }
        for (key, value) in defaults.persistentDomain(forName: domain) ?? [:] {
            if key.hasPrefix(hotKeyPrefix),
                let renamed = renamed(String(key.dropFirst(hotKeyPrefix.count)))
            {
                let path = hotKeyPrefix + renamed.dropFirst(ExtensionCommandID.entryIDPrefix.count)
                if defaults.object(forKey: path) == nil { defaults.set(value, forKey: path) }
                defaults.removeObject(forKey: key)
            } else if let list = value as? [String] {
                var seen = Set<String>()
                let moved = list.map { renamed($0) ?? $0 }.filter { seen.insert($0).inserted }
                if moved != list { defaults.set(moved, forKey: key) }
            } else if let table = value as? [String: Any], table.keys.contains(where: { renamed($0) != nil }) {
                defaults.set(moved(table), forKey: key)
            }
        }
        if let data = try? Data(contentsOf: ranking),
            let table = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            table.keys.contains(where: { renamed($0) != nil }),
            let written = try? JSONSerialization.data(withJSONObject: moved(table))
        {
            try? written.write(to: ranking, options: .atomic)
        }
        defaults.set(true, forKey: doneKey)
    }

    /// Nil for anything that isn't an old Raycast id; a remembered input after `?` is kept.
    static func renamed(_ old: String) -> String? {
        guard let match = old.wholeMatch(of: /extension:([^\/?]+)\/([^\/?]+)(\?.*)?/) else { return nil }
        let id = ExtensionCommandID(
            extensionID: "raycast-" + hostName(String(match.1)), command: hostName(String(match.2)))
        return id.entryID + String(match.3 ?? "")
    }

    /// What was set under the new id since wins over the old one.
    private static func moved(_ table: [String: Any]) -> [String: Any] {
        var result = table.filter { renamed($0.key) == nil }
        for (key, value) in table {
            if let new = renamed(key), result[new] == nil { result[new] = value }
        }
        return result
    }

    static func hostName(_ name: String) -> String {
        var result = ""
        for character in name {
            if character.isUppercase { result += "-" + character.lowercased() }
            else if character.isLetter || character.isNumber { result.append(character) }
            else { result += "-" }
        }
        return result.split(separator: "-").joined(separator: "-")
    }
}
