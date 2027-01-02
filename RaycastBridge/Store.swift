import AppKit
import Foundation

/// The Raycast Store, as one more command this binary answers: search, install, update.
/// Only prebuilt packages from the store; nothing is compiled here.
@MainActor
final class Store {
    struct Listing: Codable, Sendable {
        let name: String
        let title: String
        let summary: String
        let author: String
        let icon: URL?
        let downloads: Int?
        let download: URL
        let sha: String?
    }

    private struct Installed {
        let name: String
        let title: String
        let owner: String
        let icon: URL
    }

    private let output = FileHandle.standardOutput
    private let helper: URL
    private var support = URL(filePath: "/")
    private var revision = 0
    private var query = ""
    private var found: [Listing] = []
    private var updates: [Listing] = []
    private var busy: Set<String> = []
    private var loading = false
    private var note: String?
    private var searching: Task<Void, Never>?

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    init(helper: URL) { self.helper = helper }

    private var extensions: URL { support.appending(path: "Extensions", directoryHint: .isDirectory) }
    private var wrappers: URL { support.appending(path: "RaycastBridge", directoryHint: .isDirectory) }
    /// The file the old engine kept, so what it installed keeps updating.
    private var versionsURL: URL { support.appending(path: "extension-versions.json") }

    private var versions: [String: [String: String]] {
        get {
            guard let data = try? Data(contentsOf: versionsURL) else { return [:] }
            return (try? JSONDecoder().decode([String: [String: String]].self, from: data)) ?? [:]
        }
        set {
            try? JSONEncoder().encode(newValue).write(to: versionsURL, options: .atomic)
        }
    }

    func receive(_ message: ExtensionWire.ToExtension) {
        switch message {
        case .start(let start):
            support = start.dataFolder.deletingLastPathComponent().deletingLastPathComponent()
            render()
            Task { await checkUpdates() }
        case .event(let event):
            switch event.input {
            case .search(let text, _): search(text)
            case .action(let id), .rightClick(let id): perform(id)
            default: break
            }
        case .stop:
            exit(0)
        default:
            break
        }
    }

    // MARK: - Screen

    private func installed() -> [Installed] {
        let folders =
            (try? FileManager.default.contentsOfDirectory(at: extensions, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { folder in
            guard let package = try? RaycastPackage(directory: folder) else { return nil }
            let owner = package.json["owner"] as? String ?? package.json["author"] as? String ?? ""
            let icon = folder.appending(path: "assets/\(package.json["icon"] as? String ?? "")")
            return Installed(name: package.name, title: package.title, owner: owner, icon: icon)
        }.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    /// The host draws only from the store's own bundle or the network, so the icon is copied in.
    private func picture(of item: Installed) -> ExtensionUI.Image {
        let name = "\(item.name).\(item.icon.pathExtension)"
        let copy = wrappers.appending(path: "raycast-store.tcext/Contents/Resources/assets/\(name)")
        let files = FileManager.default
        if !files.fileExists(atPath: copy.path) { try? files.copyItem(at: item.icon, to: copy) }
        return files.fileExists(atPath: copy.path)
            ? .init(.asset(name)) : .init(.symbol("puzzlepiece.extension"))
    }

    private func render() {
        let here = installed()
        let names = Set(here.map(\.name))
        let behind = Set(updates.map(\.name))
        var sections: [ExtensionUI.List.Section] = []
        if query.isEmpty {
            if !updates.isEmpty {
                var rows = updates.map { row($0, installed: true, behind: true) }
                if updates.count > 1 {
                    rows.insert(
                        .init(
                            id: "all", title: "Update All", subtitle: "\(updates.count) extensions",
                            image: .init(.symbol("arrow.down.circle")), accessories: [], keywords: [],
                            actions: [.init(id: "all", title: "Update All")]),
                        at: 0)
                }
                sections.append(.init(title: "Updates", items: rows))
            }
            let rest = here.filter { !behind.contains($0.name) }.map { item in
                ExtensionUI.List.Item(
                    id: "local-\(item.name)", title: item.title, subtitle: nil,
                    image: picture(of: item), accessories: [.text("Installed")], keywords: [],
                    actions: [.init(id: "web:\(item.owner)/\(item.name)", title: "Open in Browser")])
            }
            if !rest.isEmpty { sections.append(.init(title: "Installed", items: rest)) }
        } else {
            let rows = found.map { row($0, installed: names.contains($0.name), behind: behind.contains($0.name)) }
            if !rows.isEmpty { sections.append(.init(title: "Raycast Store", items: rows)) }
        }
        revision += 1
        let list = ExtensionUI.List(
            sections: sections, isLoading: loading || !busy.isEmpty, handlesSearch: true,
            searchPlaceholder: "Search the Raycast Store",
            emptyState: .init(
                kind: .noData, title: note ?? (loading ? "Searching…" : "Nothing Found"), message: nil))
        send(.render(.init(revision: revision, ui: .list(list), screenToken: nil)))
    }

    private func row(_ listing: Listing, installed: Bool, behind: Bool) -> ExtensionUI.List.Item {
        var accessories: [ExtensionUI.List.Accessory] = []
        if busy.contains(listing.name) {
            accessories.append(.tag("Installing…", color: .orange))
        } else if behind {
            accessories.append(.tag("Update", color: .blue))
        } else if installed {
            accessories.append(.tag("Installed", color: .green))
        } else if let count = listing.downloads {
            accessories.append(.text(count < 1000 ? "\(count)" : "\(count / 1000)k"))
        }
        var actions: [ExtensionUI.Action] = []
        if behind {
            actions.append(.init(id: "install:\(listing.name)", title: "Update"))
        } else {
            actions.append(.init(id: "install:\(listing.name)", title: installed ? "Reinstall" : "Install"))
        }
        actions.append(.init(id: "web:\(listing.author)/\(listing.name)", title: "Open in Browser"))
        return .init(
            id: "store-\(listing.name)", title: listing.title, subtitle: listing.summary,
            image: listing.icon.map { .init(.remote($0)) } ?? .init(.symbol("puzzlepiece.extension")),
            accessories: accessories, keywords: [], actions: actions)
    }

    private func send(_ message: ExtensionWire.ToMainApp) {
        try? PipeFraming.write(message, to: output, maximum: ExtensionWire.maximumFrameBytes)
    }

    private var requests = 0

    private func toast(_ message: String, failed: Bool) {
        requests += 1
        send(
            .request(
                .init(
                    id: requests,
                    call: .showToast(
                        id: UUID(), content: .init(message: message, style: failed ? .failure : .success),
                        origin: nil))))
    }

    // MARK: - Work

    private func search(_ text: String) {
        guard text != query else { return }
        query = text
        searching?.cancel()
        found = []
        note = nil
        loading = !text.isEmpty
        render()
        guard !text.isEmpty else { return }
        searching = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            var components = URLComponents(string: "https://www.raycast.com/frontend_api/extensions/search")!
            components.queryItems = [
                .init(name: "q", value: text), .init(name: "page", value: "1"),
                .init(name: "platform", value: "macOS")
            ]
            do {
                let data = try await Self.get(components.url!)
                let entries = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["data"]
                guard !Task.isCancelled else { return }
                found = (entries as? [[String: Any]] ?? []).compactMap(Self.listing)
            } catch {
                guard !Task.isCancelled else { return }
                note = error.localizedDescription
            }
            loading = false
            render()
        }
    }

    private func perform(_ id: String) {
        if id == "all" {
            let pending = updates
            Task { for listing in pending { await install(listing) } }
        } else if id.hasPrefix("install:") {
            let name = String(id.dropFirst("install:".count))
            guard let listing = (updates + found).first(where: { $0.name == name }) else { return }
            Task { await install(listing) }
        } else if id.hasPrefix("web:"), let url = URL(string: "https://www.raycast.com/\(id.dropFirst(4))") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Only what was installed from the store is compared; an unknown version adopts the store's.
    private func checkUpdates() async {
        let tracked = versions
        let candidates = installed().filter { tracked[$0.name] != nil && !$0.owner.isEmpty }
        var latest: [Listing] = []
        await withTaskGroup(of: Listing?.self) { group in
            var remaining = candidates.makeIterator()
            func add(_ item: Installed) {
                let owner = item.owner, name = item.name
                group.addTask { await Self.lookup(owner: owner, name: name) }
            }
            for _ in 0..<8 { if let item = remaining.next() { add(item) } }
            for await listing in group {
                if let listing { latest.append(listing) }
                if let item = remaining.next() { add(item) }
            }
        }
        var all = versions
        var behind: [Listing] = []
        for listing in latest {
            guard let sha = listing.sha else { continue }
            if let have = all[listing.name]?["commitSHA"] {
                if have != sha { behind.append(listing) }
            } else {
                all[listing.name] = ["commitSHA": sha]
            }
        }
        versions = all
        updates = behind.sorted { $0.title < $1.title }
        render()
    }

    private func install(_ listing: Listing) async {
        guard !busy.contains(listing.name) else { return }
        busy.insert(listing.name)
        render()
        do {
            let folder = try await Self.fetch(listing, into: extensions)
            try Generator.run(source: folder, into: wrappers, helper: helper, quiet: true)
            var all = versions
            all[listing.name] = listing.sha.map { ["commitSHA": $0] } ?? [:]
            versions = all
            updates.removeAll { $0.name == listing.name }
            toast("\(listing.title) installed", failed: false)
        } catch {
            note = error.localizedDescription
            toast("\(listing.title): \(error.localizedDescription)", failed: true)
        }
        busy.remove(listing.name)
        render()
    }

    // MARK: - Network and files

    private nonisolated static func get(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("Tinycast", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ExtensionHostError.unsupported("The Raycast Store (HTTP \(http.statusCode))")
        }
        return data
    }

    private nonisolated static func listing(_ entry: [String: Any]) -> Listing? {
        guard let name = entry["name"] as? String, !name.contains("/"), !name.hasPrefix("."),
            entry["status"] as? String ?? "active" == "active",
            let download = (entry["download_url"] as? String).flatMap(URL.init(string:)), download.scheme == "https"
        else { return nil }
        let author = entry["author"] as? [String: Any]
        let owner = entry["owner"] as? [String: Any]
        let icons = entry["icons"] as? [String: Any]
        return Listing(
            name: name, title: entry["title"] as? String ?? name, summary: entry["description"] as? String ?? "",
            author: owner?["handle"] as? String ?? author?["handle"] as? String ?? "",
            icon: ((icons?["dark"] ?? icons?["light"]) as? String).flatMap(URL.init(string:)),
            downloads: entry["download_count"] as? Int, download: download, sha: entry["commit_sha"] as? String)
    }

    private nonisolated static func lookup(owner: String, name: String) async -> Listing? {
        guard let base = URL(string: "https://www.raycast.com/api/v1/extensions"),
            let data = try? await get(base.appending(path: owner).appending(path: name)),
            let entry = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return listing(entry)
    }

    /// Downloads, unpacks and moves the package into place; the old copy returns if that fails.
    private nonisolated static func fetch(_ listing: Listing, into extensions: URL) async throws -> URL {
        let files = FileManager.default
        let work = files.temporaryDirectory.appending(path: "raycast-install-\(UUID().uuidString)")
        try files.createDirectory(at: work.appending(path: "x"), withIntermediateDirectories: true)
        defer { try? files.removeItem(at: work) }
        let archive = work.appending(path: "extension.zip")
        try await get(listing.download).write(to: archive)
        let unzip = Process()
        unzip.executableURL = URL(filePath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", archive.path, work.appending(path: "x").path]
        try unzip.run()
        unzip.waitUntilExit()
        let expanded = work.appending(path: "x")
        let children = (try? files.contentsOfDirectory(at: expanded, includingPropertiesForKeys: nil)) ?? []
        guard unzip.terminationStatus == 0,
            let root = ([expanded] + children).first(where: {
                files.fileExists(atPath: $0.appending(path: "package.json").path)
            }),
            try RaycastPackage(directory: root).name == listing.name
        else { throw ExtensionHostError.unsupported("That download") }
        restoreExecutables(in: root.appending(path: "assets"))
        try files.createDirectory(at: extensions, withIntermediateDirectories: true)
        let destination = extensions.appending(path: listing.name, directoryHint: .isDirectory)
        let previous = work.appending(path: "previous")
        let replaced = files.fileExists(atPath: destination.path)
        if replaced { try files.moveItem(at: destination, to: previous) }
        do {
            try files.moveItem(at: root, to: destination)
        } catch {
            if replaced { try files.moveItem(at: previous, to: destination) }
            throw error
        }
        return destination
    }

    /// Zips drop the execute bit from the helper binaries some extensions ship.
    private nonisolated static func restoreExecutables(in assets: URL) {
        let files = FileManager.default
        let enumerator = files.enumerator(at: assets, includingPropertiesForKeys: [.isRegularFileKey])
        while let file = enumerator?.nextObject() as? URL {
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                let handle = try? FileHandle(forReadingFrom: file)
            else { continue }
            let head = Array((try? handle.read(upToCount: 4)) ?? Data())
            try? handle.close()
            let machO: [[UInt8]] = [[0xCA, 0xFE, 0xBA, 0xBE], [0xCF, 0xFA, 0xED, 0xFE]]
            if head.starts(with: [0x23, 0x21]) || machO.contains(head) {
                try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
            }
        }
    }
}
