import AppKit
import Foundation
import os

/// tinycast-space: what the old engine stored for an extension, carried into the host's own
/// settings once. It only fills what is unset, so anything chosen since then stays.
@MainActor
enum RaycastSettingsMigration {
    private static var running: Set<String> = []
    private static let doneKey = "spaceRaycastSettingsMigrated"
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.abueammar.tinycast", category: "Extensions")

    static func run(_ bundles: [ExtensionBundle], into store: InstalledExtensionStore) {
        let done = Set(UserDefaults.standard.stringArray(forKey: doneKey) ?? [])
        for bundle in bundles where !done.contains(bundle.id) && !running.contains(bundle.id) {
            guard let source = RaycastWrappers.source(of: bundle.url), !source.isEmpty else { continue }
            let directory = URL(filePath: source)
            guard let package = json(directory.appending(path: "package.json")),
                let name = package["name"] as? String,
                let stored = json(oldStore(for: name))?["preferences"] as? [String: Any], !stored.isEmpty
            else { continue }
            let old = stored.compactMapValues(unwrapped)
            running.insert(bundle.id)
            Task {
                await migrate(bundle, package: package, old: old, into: store)
                running.remove(bundle.id)
            }
        }
    }

    private static func oldStore(for name: String) -> URL {
        let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "@", with: "")
        return AppPaths.applicationSupport().appending(path: "extension-data/\(safe).json")
    }

    /// The old engine wrote its Swift enum: `{"string":{"_0":"x"}}`, `{"bool":{"_0":true}}`.
    static func unwrapped(_ value: Any) -> Any? {
        guard let cases = value as? [String: Any] else { return value }
        return (cases.values.first as? [String: Any])?["_0"]
    }

    private static func json(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func migrate(
        _ bundle: ExtensionBundle, package: [String: Any], old: [String: Any], into store: InstalledExtensionStore
    ) async {
        var record = store.record(for: bundle.id)
        var secrets: [String: String] = [:]
        let commands = package["commands"] as? [[String: Any]] ?? []
        var scopes: [(command: String?, preferences: [ExtensionManifest.Preference], schemas: [[String: Any]])] = [
            (nil, bundle.manifest.preferences, package["preferences"] as? [[String: Any]] ?? [])
        ]
        for command in bundle.manifest.commands {
            let schemas = commands.first { hostName($0["name"] as? String ?? "") == command.name }
            scopes.append(
                (command.name, command.preferences ?? [], schemas?["preferences"] as? [[String: Any]] ?? []))
        }
        for scope in scopes {
            for preference in scope.preferences {
                guard let schema = scope.schemas.first(where: {
                    hostName($0["name"] as? String ?? "") == preference.name
                }), let original = schema["name"] as? String, let value = old[original]
                else { continue }
                let key = ExtensionRecord.preferenceKey(preference.name, command: scope.command)
                let text = value as? String ?? (value as? NSNumber)?.stringValue ?? ""
                switch preference.kind {
                case .checkbox:
                    if let isOn = value as? Bool { record.preferences[key] = .bool(isOn) }
                case .secret:
                    if !text.isEmpty { secrets[key] = text }
                case .dropdown:
                    // The host's options are titles; the old store kept the value behind one.
                    let data = schema["data"] as? [[String: Any]] ?? []
                    let title = data.first { $0["value"] as? String == text }?["title"] as? String
                    if let title { record.preferences[key] = .text(title) }
                case .application:
                    let identifier = text.hasPrefix("/") ? Bundle(path: text)?.bundleIdentifier : text
                    if let identifier, !identifier.isEmpty { record.preferences[key] = .text(identifier) }
                case .file, .folder:
                    guard !text.isEmpty else { continue }
                    let url = URL(filePath: (text as NSString).expandingTildeInPath)
                    if let bookmark = try? await ExtensionFileBookmark.create(for: url, kind: nil) {
                        record[file: key] = .init(title: url.lastPathComponent, bookmark: bookmark)
                    }
                default:
                    if !text.isEmpty { record.preferences[key] = .text(text) }
                }
            }
        }
        // Read again: what the user set while this waited wins.
        let current = store.record(for: bundle.id)
        var merged = current
        merged.preferences = record.preferences.merging(current.preferences) { _, chosen in chosen }
        for scope in scopes {
            for preference in scope.preferences {
                let key = ExtensionRecord.preferenceKey(preference.name, command: scope.command)
                if current[file: key] == nil, let file = record[file: key] { merged[file: key] = file }
            }
        }
        do {
            if secrets.isEmpty {
                try store.save(merged, for: bundle.id)
            } else {
                let kept = try store.secrets(for: bundle.manifest)
                let all = secrets.merging(kept.filter { !$0.value.isEmpty }) { _, chosen in chosen }
                try store.save(merged, secrets: all, for: bundle.id)
            }
            let done = UserDefaults.standard.stringArray(forKey: doneKey) ?? []
            UserDefaults.standard.set(done + [bundle.id], forKey: doneKey)
        } catch {
            logger.error("Settings of \(bundle.id, privacy: .public) not migrated: \(error, privacy: .public)")
        }
    }

    /// The bridge's naming: lowercase with dashes, from Raycast's camelCase.
    private static func hostName(_ name: String) -> String {
        var result = ""
        for character in name {
            if character.isUppercase { result += "-" + character.lowercased() }
            else if character.isLetter || character.isNumber { result.append(character) }
            else { result += "-" }
        }
        return result.split(separator: "-").joined(separator: "-")
    }
}
