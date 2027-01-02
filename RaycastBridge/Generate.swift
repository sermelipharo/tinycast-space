import AppKit
import Foundation

/// Writes the `.tcext` wrapper Tinycast discovers: a manifest, a link back to this binary, the icon.
enum Generator {
    static func run(source: URL, into folder: URL, helper: URL, quiet: Bool = false) throws {
        let package = try RaycastPackage(directory: source)
        let id = "raycast-" + hostName(package.name)
        let bundle = folder.appending(path: "\(id).tcext", directoryHint: .isDirectory)
        let contents = bundle.appending(path: "Contents", directoryHint: .isDirectory)
        let resources = contents.appending(path: "Resources", directoryHint: .isDirectory)
        let files = FileManager.default
        try? files.removeItem(at: bundle)
        try files.createDirectory(at: contents.appending(path: "MacOS"), withIntermediateDirectories: true)
        try files.createSymbolicLink(at: contents.appending(path: "MacOS/\(id)"), withDestinationURL: helper)
        try agentPlist(id, into: contents)

        // Tinycast draws a tree's images from the bundle, so all of them come along; APFS clones them.
        try files.createDirectory(at: resources, withIntermediateDirectories: true)
        let assets = resources.appending(path: "assets")
        if files.fileExists(atPath: source.appending(path: "assets").path) {
            try files.copyItem(at: source.appending(path: "assets"), to: assets)
        } else {
            try files.createDirectory(at: assets, withIntermediateDirectories: true)
        }
        let icon = package.json["icon"] as? String ?? ""
        let iconFile = source.appending(path: "assets/\(icon)")
        if icon != "icon.png", files.fileExists(atPath: iconFile.path) {
            try? files.removeItem(at: assets.appending(path: "icon.png"))
            try files.copyItem(at: iconFile, to: assets.appending(path: "icon.png"))
        }

        let commands: [[String: Any]] = package.commands.map {
            let mode = $0["mode"] as? String ?? "view"
            var command: [String: Any] = [
                "name": hostName($0["name"] as? String ?? ""),
                "title": $0["title"] as? String ?? "", "mode": mode
            ]
            command["subtitle"] = $0["subtitle"] as? String ?? package.title
            command["keywords"] = $0["keywords"] as? [String]
            if let own = $0["icon"] as? String, own.wholeMatch(of: /[A-Za-z0-9._-]+\.png/) != nil,
                files.fileExists(atPath: assets.appending(path: own).path)
            {
                command["icon"] = "assets/\(own)"
            }
            command["preferences"] = ($0["preferences"] as? [[String: Any]])?.compactMap(preference)
            command["arguments"] = ($0["arguments"] as? [[String: Any]])?.prefix(3).map(argument)
            if mode != "view", let interval = $0["interval"] as? String { command["interval"] = interval }
            return command
        }
        let manifest: [String: Any] = [
            "api": "1.0", "id": id, "name": package.title,
            "version": package.json["version"] as? String ?? "1.0.0",
            "description": package.json["description"] as? String ?? "",
            "author": ["name": package.json["author"] as? String ?? "", "github": ""],
            "categories": package.json["categories"] as? [String] ?? [],
            "icon": "assets/icon.png",
            "permissions": ["network", "clipboard-read", "paste", "file-access", "accessibility"],
            "preferences": package.preferences.compactMap(preference), "commands": commands
        ]
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
            .write(to: resources.appending(path: "extension.json"))
        try JSONEncoder().encode(BridgeConfig(source: source.path))
            .write(to: resources.appending(path: "bridge.json"))
        if !quiet { print(bundle.path) }
    }

    /// The store's own wrapper.
    static func store(into folder: URL, helper: URL) throws {
        let id = "raycast-store"
        let contents = folder.appending(path: "\(id).tcext/Contents", directoryHint: .isDirectory)
        let resources = contents.appending(path: "Resources", directoryHint: .isDirectory)
        let files = FileManager.default
        try? files.removeItem(at: folder.appending(path: "\(id).tcext"))
        try files.createDirectory(at: contents.appending(path: "MacOS"), withIntermediateDirectories: true)
        try files.createDirectory(at: resources.appending(path: "assets"), withIntermediateDirectories: true)
        try files.createSymbolicLink(at: contents.appending(path: "MacOS/\(id)"), withDestinationURL: helper)
        try agentPlist(id, into: contents)
        try? icon().write(to: resources.appending(path: "assets/icon.png"))
        let manifest: [String: Any] = [
            "api": "1.0", "id": id, "name": "Raycast Store", "version": "1.0.0",
            "description": "Install and update Raycast extensions.",
            "author": ["name": "Tinycast Space Edition", "github": ""], "categories": [String](),
            "icon": "assets/icon.png", "permissions": ["network"], "preferences": [Any](),
            "commands": [["name": "store", "title": "Raycast Store", "subtitle": "Extensions", "mode": "view"]]
        ]
        try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
            .write(to: resources.appending(path: "extension.json"))
        try JSONEncoder().encode(BridgeConfig(source: "", builtin: "store"))
            .write(to: resources.appending(path: "bridge.json"))
    }

    /// Without it AppKit's first use makes the process a Dock app that bounces for good.
    private static func agentPlist(_ id: String, into contents: URL) throws {
        let info: [String: Any] = [
            "CFBundleExecutable": id, "CFBundlePackageType": "BNDL", "LSUIElement": true
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appending(path: "Info.plist"))
    }

    private static func icon() -> Data {
        let image = NSImage(size: NSSize(width: 128, height: 128), flipped: false) { rect in
            NSColor.systemRed.setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 8, dy: 8), xRadius: 28, yRadius: 28).fill()
            let config = NSImage.SymbolConfiguration(pointSize: 60, weight: .semibold)
                .applying(.init(paletteColors: [.white]))
            let symbol = NSImage(systemSymbolName: "puzzlepiece.extension.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(config)
            if let symbol {
                symbol.draw(
                    at: NSPoint(x: rect.midX - symbol.size.width / 2, y: rect.midY - symbol.size.height / 2),
                    from: .zero, operation: .sourceOver, fraction: 1)
            }
            return true
        }
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
            let png = bitmap.representation(using: .png, properties: [:])
        else { return Data() }
        return png
    }

    /// The host draws and stores these itself, secrets in the Keychain included.
    private static func preference(_ schema: [String: Any]) -> [String: Any]? {
        guard let name = schema["name"] as? String, let type = schema["type"] as? String else { return nil }
        let types = [
            "textfield": "text", "password": "secret", "checkbox": "checkbox", "dropdown": "dropdown",
            "appPicker": "application", "file": "file", "directory": "folder"
        ]
        guard let kind = types[type] else { return nil }
        let title = schema["title"] as? String ?? schema["label"] as? String ?? name
        var result: [String: Any] = [
            "name": hostName(name), "type": kind, "required": schema["required"] as? Bool ?? false,
            "title": kind == "checkbox" ? schema["label"] as? String ?? title : title
        ]
        result["description"] = schema["description"] as? String
        if kind == "dropdown" {
            let options = dropdownOptions(schema)
            result["options"] = options.map(\.title)
            result["default"] = options.first { $0.value == schema["default"] as? String }?.title
        } else if kind == "checkbox" {
            result["default"] = schema["default"] as? Bool ?? false
        } else if kind == "text" {
            result["default"] = schema["default"] as? String
        }
        return result
    }

    private static func argument(_ schema: [String: Any]) -> [String: Any] {
        let name = schema["name"] as? String ?? ""
        let kind = ["password": "secure", "dropdown": "choice"][schema["type"] as? String ?? ""] ?? "text"
        var result: [String: Any] = [
            "name": hostName(name), "title": schema["placeholder"] as? String ?? name, "kind": kind,
            "isRequired": schema["required"] as? Bool ?? false
        ]
        if kind == "choice" { result["options"] = dropdownOptions(schema).map(\.value) }
        return result
    }
}
