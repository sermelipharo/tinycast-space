import Foundation

enum ExtensionCommandMode: String, Sendable, Codable {
    case view
    case noView = "no-view"
    case menuBar = "menu-bar"
}

enum ExtensionLaunchType: String, Sendable { case userInitiated, background }

enum ExtensionPreferenceValue: Sendable, Hashable {
    case string(String)
    case bool(Bool)
    case number(Double)
    case application(String)

    var jsonValue: Any {
        switch self {
        case .string(let value): value
        case .bool(let value): value
        case .number(let value): value
        case .application(let path):
            [
                "name": URL(filePath: path).deletingPathExtension().lastPathComponent, "path": path,
                "bundleId": Bundle(path: path)?.bundleIdentifier as Any? ?? NSNull()
            ] as [String: Any]
        }
    }
}

enum ExtensionHostError: LocalizedError {
    case unsupported(String)
    var errorDescription: String? {
        switch self {
        case .unsupported(let what): "\(what) is not supported by the Raycast bridge yet"
        }
    }
}

/// The wrapper's `bridge.json`: which Raycast extension this process stands in for.
struct BridgeConfig: Codable {
    let source: String
    /// A command this binary answers itself, with no Raycast package behind it.
    var builtin: String?
}

/// Host names are lowercase with dashes; Raycast names are camelCase.
func hostName(_ name: String) -> String {
    var result = ""
    for character in name {
        if character.isUppercase { result += "-" + character.lowercased() }
        else if character.isLetter || character.isNumber { result.append(character) }
        else { result += "-" }
    }
    return result.split(separator: "-").joined(separator: "-")
}

/// The Raycast extension's own `package.json`.
struct RaycastPackage {
    let directory: URL
    let json: [String: Any]

    init(directory: URL) throws {
        self.directory = directory
        let data = try Data(contentsOf: directory.appending(path: "package.json"))
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.json = json
    }

    var name: String { json["name"] as? String ?? directory.lastPathComponent }
    var title: String { json["title"] as? String ?? name }
    var commands: [[String: Any]] { json["commands"] as? [[String: Any]] ?? [] }
    var preferences: [[String: Any]] { json["preferences"] as? [[String: Any]] ?? [] }
    func command(hostNamed: String) -> [String: Any]? {
        commands.first { hostName($0["name"] as? String ?? "") == hostNamed }
    }
}

/// The host's dropdown knows only strings, so it shows titles and the bridge turns them back.
func dropdownOptions(_ schema: [String: Any]) -> [(title: String, value: String)] {
    (schema["data"] as? [[String: Any]] ?? []).compactMap {
        guard let value = $0["value"] as? String else { return nil }
        return ($0["title"] as? String ?? value, value)
    }
}
