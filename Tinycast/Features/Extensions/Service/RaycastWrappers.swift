import Dispatch
import Foundation

/// tinycast-space: keeps a `.tcext` wrapper for each Raycast extension still installed, so the
/// ones an earlier version downloaded show up without anyone packing them.
enum RaycastWrappers {
    private static let lock = NSLock()

    static func sync() {
        lock.lock()
        defer { lock.unlock() }
        let files = FileManager.default
        let helper = ExtensionBundle.raycastBridgeURL
        guard files.isExecutableFile(atPath: helper.path) else { return }
        let installed = AppPaths.applicationSupport().appending(path: "Extensions", directoryHint: .isDirectory)
        let output = ExtensionBundle.raycastFolder
        try? files.createDirectory(at: output, withIntermediateDirectories: true)
        let built = modified(helper)

        var wrapped: [String: Date] = [:]
        for wrapper in contents(of: output) where wrapper.pathExtension == "tcext" {
            let config = wrapper.appending(path: "Contents/Resources/bridge.json")
            guard let source = source(of: wrapper), !source.isEmpty else { continue }
            let manifest = URL(filePath: source).appending(path: "package.json")
            guard files.fileExists(atPath: manifest.path) else {
                // Uninstalled. Only our generated wrapper goes; its data stays.
                try? files.removeItem(at: wrapper)
                continue
            }
            let link = wrapper.appending(path: "Contents/MacOS/\(wrapper.deletingPathExtension().lastPathComponent)")
            guard link.resolvingSymlinksInPath().path == helper.resolvingSymlinksInPath().path else { continue }
            wrapped[URL(filePath: source).lastPathComponent] = modified(config)
        }

        for source in contents(of: installed) {
            let manifest = source.appending(path: "package.json")
            guard files.fileExists(atPath: manifest.path) else { continue }
            if let made = wrapped[source.lastPathComponent], made > modified(manifest), made > built { continue }
            let generate = Process()
            generate.executableURL = helper
            generate.arguments = ["generate", source.path, output.path]
            generate.standardOutput = FileHandle.nullDevice
            generate.standardError = FileHandle.nullDevice
            guard (try? generate.run()) != nil else { continue }
            generate.waitUntilExit()
        }

        let store = output.appending(path: "raycast-store.tcext/Contents/Resources/bridge.json")
        let link = output.appending(path: "raycast-store.tcext/Contents/MacOS/raycast-store")
        if modified(store) < built || link.resolvingSymlinksInPath().path != helper.resolvingSymlinksInPath().path {
            let generate = Process()
            generate.executableURL = helper
            generate.arguments = ["generate-store", output.path]
            if (try? generate.run()) != nil { generate.waitUntilExit() }
        }
    }

    /// The Raycast package a wrapper runs; empty for the bridge's own commands.
    static func source(of wrapper: URL) -> String? {
        let config = wrapper.appending(path: "Contents/Resources/bridge.json")
        guard let data = try? Data(contentsOf: config),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return json["source"] as? String
    }

    /// Uninstalling takes the package too, or the next sync would wrap it again.
    static func trashSource(of bundle: ExtensionBundle) throws {
        guard bundle.origin == .raycast, let path = source(of: bundle.url), !path.isEmpty,
            FileManager.default.fileExists(atPath: path)
        else { return }
        try FileManager.default.trashItem(at: URL(filePath: path), resultingItemURL: nil)
    }

    /// The store command writes wrappers while Tinycast runs; rescan when the folder changes.
    @MainActor private static var watcher: (any DispatchSourceFileSystemObject)?

    @MainActor static func watch(_ changed: @escaping @MainActor () -> Void) {
        guard watcher == nil else { return }
        let folder = ExtensionBundle.raycastFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: .write, queue: .main)
        var pending: Task<Void, Never>?
        source.setEventHandler {
            MainActor.assumeIsolated {
                pending?.cancel()
                pending = Task {
                    try? await Task.sleep(for: .seconds(1))
                    if !Task.isCancelled { changed() }
                }
            }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        watcher = source
    }

    private static func contents(of folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    }

    private static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }
}
