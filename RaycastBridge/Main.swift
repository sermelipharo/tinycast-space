import AppKit
import Foundation

@MainActor
final class Bridge: ExtensionRuntimeDelegate, ExtensionHostAPI {
    private var runtime: ExtensionRuntime!
    private let package: RaycastPackage
    private let output = FileHandle.standardOutput
    private let session = "main"
    private let translator = Translator()
    private var mode = ExtensionCommandMode.view

    private var revision = 0
    private var lastUI: ExtensionUI?
    /// The engine's `buffer` module comes up without `Blob` and `File`, which bundled HTTP
    /// clients subclass as they load (Google Translate).
    private static let prelude =
        "{const b=require('buffer');if(!b.Blob)b.Blob=globalThis.Blob;if(!b.File)b.File=globalThis.File;}\n"
    private var searchText = ""
    private var filterValue: String?
    private var previewRequest: ExtensionWire.PreviewRequest?
    private var lastPreview: ExtensionUI.Detail?
    private var searchHandler: String?
    private var selectionHandler: String?
    private var depth = 1
    private var screenToken: UUID?
    private var screenID: String?
    private var nextRequest = 0
    private var waiting: [Int: CheckedContinuation<ExtensionWire.Value?, Error>] = [:]
    private var toasts: [UUID] = []
    private lazy var sockets = ExtensionWebSocketBridge()
    private var storageURL: URL?
    private var storage: [String: Any] = [:]

    init(package: RaycastPackage) {
        self.package = package
        translator.assets = package.directory.appending(path: "assets")
        runtime = ExtensionRuntime(hostAPI: self)
        runtime.setDelegate(self)
    }

    private func send(_ message: ExtensionWire.ToMainApp) {
        try? PipeFraming.write(message, to: output, maximum: ExtensionWire.maximumFrameBytes)
    }

    @discardableResult
    private func ask(_ call: ExtensionWire.HostCall) async throws -> ExtensionWire.Value? {
        nextRequest += 1
        let id = nextRequest
        return try await withCheckedThrowingContinuation {
            waiting[id] = $0
            send(.request(.init(id: id, call: call)))
        }
    }

    private func tell(_ call: ExtensionWire.HostCall) {
        Task { _ = try? await ask(call) }
    }

    // MARK: - From Tinycast

    func receive(_ message: ExtensionWire.ToExtension) async {
        switch message {
        case .start(let start):
            await run(start)
        case .event(let event):
            await handle(event.input, token: event.actionToken)
        case .screen(let screen):
            // Tinycast went back a screen: the engine pops the same one.
            if let id = screen.id, let target = Int(id.dropFirst()), target < depth {
                _ = await runtime.popNavigation(session: session)
            } else if screen.id == nil, depth > 1 {
                _ = await runtime.popNavigation(session: session)
            }
            screenToken = screen.token
            filterValue = nil
            // The screen Tinycast just opened is empty until drawn, even if nothing changed.
            if let ui = lastUI {
                lastUI = nil
                present(ui)
            }
        case .reply(let reply):
            guard let continuation = waiting.removeValue(forKey: reply.id) else { return }
            switch reply.result {
            case .success(let value): continuation.resume(returning: value)
            case .failure(let error): continuation.resume(throwing: error)
            }
        case .stop:
            await runtime.stop(session: session)
            flush()
            exit(0)
        }
    }

    private func run(_ start: ExtensionWire.Start) async {
        guard let command = package.command(hostNamed: start.command),
            let name = command["name"] as? String
        else { return fail("Unknown command \(start.command)") }
        storageURL = start.dataFolder.appending(path: "bridge-storage.json")
        try? FileManager.default.createDirectory(at: start.dataFolder, withIntermediateDirectories: true)
        if let url = storageURL, let data = try? Data(contentsOf: url) {
            storage = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        }
        let chosen = start.preferences.merging(start.commandPreferences ?? [:]) { _, command in command }
        var preferences: [String: ExtensionPreferenceValue] = [:]
        for schema in package.preferences + (command["preferences"] as? [[String: Any]] ?? []) {
            guard let key = schema["name"] as? String else { continue }
            preferences[key] = await preference(schema, chosen: chosen[hostName(key)])
        }
        var launchArguments: [String: String] = [:]
        for schema in command["arguments"] as? [[String: Any]] ?? [] {
            guard let key = schema["name"] as? String else { continue }
            launchArguments[key] = start.arguments?[hostName(key)]
        }
        mode = (command["mode"] as? String).flatMap(ExtensionCommandMode.init(rawValue:)) ?? .view
        let file = package.directory.appending(path: "\(name).js")
        do {
            let code = try String(contentsOf: file, encoding: .utf8)
            try await runtime.boot(config: .current(supportDirectory: start.dataFolder))
            await runtime.start(
                session: session, code: Self.prelude + code, file: file, mode: mode,
                context: ExtensionLaunchContext(
                    extensionName: package.name, extensionTitle: package.title, commandName: name,
                    commandMode: mode, assetsPath: package.directory.appending(path: "assets").path,
                    supportPath: start.dataFolder.path, preferences: preferences,
                    caches: storage["caches"] as? [String: [String: String]] ?? [:],
                    arguments: launchArguments,
                    launchType: start.reason == .schedule ? .background : .userInitiated,
                    isDarkAppearance: start.appearance == .dark))
        } catch {
            fail(error.localizedDescription)
        }
    }

    /// What Tinycast's settings hold, in the shape the extension expects; the manifest default else.
    private func preference(
        _ schema: [String: Any], chosen: ExtensionWire.Value?
    ) async -> ExtensionPreferenceValue? {
        let type = schema["type"] as? String ?? ""
        switch chosen {
        case .bool(let value):
            return .bool(value)
        case .text(let text):
            if type == "dropdown" {
                return .string(dropdownOptions(schema).first { $0.title == text }?.value ?? text)
            }
            if type == "appPicker" { return .application(applicationPath(text)) }
            return .string(text)
        case .file(let target):
            // A picked file is a grant Tinycast holds; it answers with the URL.
            guard case .text(let text) = try? await ask(.selectedFile(target)) else { return nil }
            return .string(URL(string: text)?.path ?? text)
        case nil:
            if let value = schema["default"] as? Bool { return .bool(value) }
            if type == "checkbox" { return .bool(false) }
            guard let value = schema["default"] as? String else { return nil }
            return type == "appPicker" ? .application(applicationPath(value)) : .string(value)
        }
    }

    private func applicationPath(_ value: String) -> String {
        if value.hasPrefix("/") { return value }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: value)?.path ?? value
    }

    private func handle(_ input: ExtensionWire.Input, token: UUID?) async {
        switch input {
        case .search(let text, let filterID):
            // Tinycast's first report is the option it settled on itself, not a pick of the user's.
            if let filterID, filterID != filterValue {
                let picked = filterValue != nil
                filterValue = filterID
                if picked, let handler = translator.filterHandler { await dispatch(handler, [filterID]) }
            }
            if let searchHandler, text != searchText {
                searchText = text
                await dispatch(searchHandler, [text])
            }
        case .select(let item):
            if let selectionHandler { await dispatch(selectionHandler, [item as Any? ?? NSNull()]) }
        case .loadPreview(let request):
            if let request { reply(to: request) }
        case .action(let id), .rightClick(let id):
            await dispatch(id, [])
        case .previewAction(let id, _):
            await dispatch(id, [])
        case .formChange(let field, let value):
            await change(field, to: value)
        case .formBlur(let field, _):
            if let handler = translator.fields[field]?.node.handler("onTinycastBlur") { await dispatch(handler, []) }
        case .submit(let action, let values):
            // The engine reads its own field state, so it has to hold what the host holds.
            for (field, value) in values { await change(field, to: value) }
            await dispatch(action, [])
            if let token { send(.formSubmission(.init(id: token, screenToken: screenToken))) }
        default:
            break
        }
    }

    private func change(_ id: String, to value: ExtensionUI.Form.Value) async {
        guard var field = translator.fields[id], field.fromHost != value,
            let handler = field.node.handler("onTinycastChange")
        else { return }
        field.fromHost = value
        translator.fields[id] = field
        let argument: Any
        switch value {
        case .bool(let value): argument = value
        case .texts(let values): argument = values
        case .text(let text):
            if field.node.type == "Form.FilePicker" {
                let picked = try? await ask(.selectedFile(.init(selection: text)))
                guard case .text(let url) = picked else { return }
                argument = [URL(string: url)?.path ?? url]
            } else if field.node.type == "Form.DatePicker" {
                argument = Translator.day.date(from: text).map { ISO8601DateFormatter().string(from: $0) } as Any? ?? NSNull()
            } else {
                argument = text
            }
        }
        await dispatch(handler, [argument])
    }

    private func reply(to request: ExtensionWire.PreviewRequest) {
        previewRequest = request
        send(
            .preview(
                .init(
                    request: request, screenToken: screenToken,
                    detail: translator.previews[request.itemID] ?? .init(markdown: "", isLoading: true))))
    }

    private func dispatch(_ handler: String, _ arguments: [Any]) async {
        await runtime.dispatch(
            session: session, handler: handler, payload: ExtensionRuntime.jsonString(from: arguments))
    }

    private func fail(_ message: String) {
        revision += 1
        send(.render(.init(revision: revision, ui: .detail(.init(markdown: "```\n\(message)\n```")))))
    }

    // MARK: - From the engine

    func runtime(_ runtime: ExtensionRuntime, session: String, didRender tree: RenderTree) {
        guard let root = tree.activeRoot else { return }
        if root.type == "MenuBarExtra" {
            present(.menuBar(translator.menuBar(root)))
            if root.bool("isLoading") != true { send(.finish(.init())) }
            return
        }
        searchHandler = root.handler("onSearchTextChange")
        selectionHandler = root.handler("onSelectionChange")
        if tree.depth != depth {
            let deeper = tree.depth > depth
            depth = tree.depth
            if deeper {
                screenID = "s\(depth)"
                tell(.navigate(screen: "s\(depth)", replacing: false, origin: nil))
            }
        }
        present(translator.ui(root))
        // A pane the host already asked for may have filled in since.
        if let previewRequest, translator.previews[previewRequest.itemID] != lastPreview {
            lastPreview = translator.previews[previewRequest.itemID]
            reply(to: previewRequest)
        }
    }

    private func present(_ ui: ExtensionUI) {
        guard ui != lastUI else { return }
        lastUI = ui
        revision += 1
        send(.render(.init(revision: revision, ui: ui, screenToken: screenToken)))
    }

    func runtime(_ runtime: ExtensionRuntime, session: String, didFail message: String) { fail(message) }
    func runtime(_ runtime: ExtensionRuntime, session: String, navigationDepth: Int) {}
    func runtime(_ runtime: ExtensionRuntime, session: String, didFinish: Void) {
        // A `no-view` command is done: write what it stored, then let Tinycast stop this process.
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            flush()
            send(.finish(.init()))
        }
    }
    func runtime(_ runtime: ExtensionRuntime, log level: String, message: String) {
        FileHandle.standardError.write(Data("[\(level)] \(message)\n".utf8))
    }

    nonisolated func sessionEnded() {}

    func perform(api: String, method: String, arguments: [RenderValue]) async throws -> String {
        if ProcessInfo.processInfo.environment["BRIDGE_TRACE"] != nil {
            let what = arguments.first?.stringValue ?? ""
            FileHandle.standardError.write(Data("call \(api).\(method) \(what.prefix(60))\n".utf8))
        }
        return ExtensionRuntime.jsonString(from: try await dispatchHost(api, method, arguments))
    }

    private func dispatchHost(_ api: String, _ method: String, _ arguments: [RenderValue]) async throws -> Any? {
        let first = arguments.first
        switch (api, method) {
        case ("fetch", _):
            return try await ExtensionFetcher().request(first)
        case ("proc", "read"): return try await ExtensionAsyncProcess.read(arguments)
        case ("proc", _): return try await ExtensionAsyncProcess.wait(first)
        case ("clipboard", "copy"), ("clipboard", "paste"):
            let content = first?.objectValue
            let text = content?["text"]?.stringValue ?? content?["html"]?.stringValue ?? ""
            try await ask(method == "copy" ? .copy(text: text) : .paste(text: text))
            return nil
        case ("clipboard", "readText"):
            return NSPasteboard.general.string(forType: .string) ?? ""
        case ("storage", "get"):
            return first?.stringValue.flatMap { local[$0] }
        case ("storage", "all"):
            return local
        case ("storage", "set"):
            if let key = first?.stringValue, arguments.count > 1 { local[key] = arguments[1].jsonValue }
            return nil
        case ("storage", "remove"):
            if let key = first?.stringValue { local[key] = nil }
            return nil
        case ("storage", "clear"):
            local = [:]
            return nil
        case ("cache", _):
            var caches = storage["caches"] as? [String: [String: String]] ?? [:]
            let space = first?.stringValue ?? "default"
            let key = arguments.count > 1 ? arguments[1].stringValue : nil
            if method == "set", let key {
                caches[space, default: [:]][key] = arguments.count > 2 ? arguments[2].stringValue : nil
            } else {
                caches[space] = nil
            }
            storage["caches"] = caches
            save()
            return nil
        case ("window", "clearSearchBar"):
            return nil
        case ("window", "close"), ("window", "popToRoot"):
            try await ask(.closePalette)
            return nil
        case ("window", _):
            return nil
        case ("feedback", "showToast"), ("feedback", "updateToast"):
            let payload = (method == "showToast" ? first : arguments.last)?.objectValue ?? [:]
            let message = [payload["title"]?.stringValue, payload["message"]?.stringValue]
                .compactMap(\.self).joined(separator: " — ")
            let style: ExtensionWire.Toast.Style =
                switch payload["style"]?.stringValue?.lowercased() {
                case "animated": .progress
                case "failure": .failure
                default: .success
                }
            let toast = ExtensionWire.Toast(message: message, style: style)
            if method == "showToast" {
                let id = UUID()
                toasts.append(id)
                tell(.showToast(id: id, content: toast, origin: nil))
                return toasts.count
            }
            if let index = first?.doubleValue.map(Int.init), toasts.indices.contains(index - 1) {
                tell(.updateToast(id: toasts[index - 1], content: toast))
            }
            return nil
        case ("feedback", "hideToast"):
            if let index = first?.doubleValue.map(Int.init), toasts.indices.contains(index - 1) {
                tell(.dismissToast(id: toasts[index - 1]))
            }
            return nil
        case ("feedback", "showHUD"):
            tell(.showHUD(first?.stringValue ?? ""))
            return nil
        case ("feedback", "confirmAlert"):
            let payload = first?.objectValue ?? [:]
            let answer = try await ask(
                .confirm(
                    title: payload["title"]?.stringValue ?? "",
                    message: payload["message"]?.stringValue ?? "",
                    destructiveLabel: payload["primaryAction"]?.objectValue?["title"]?.stringValue ?? "OK"))
            return answer == .bool(true)
        case ("system", "open"):
            if let target = first?.stringValue, let url = URL(string: target), url.scheme != nil {
                // Theme and confetti links are the fork's own; hand them to this app, not to Raycast.
                if url.scheme == "raycast", ["theme", "confetti"].contains(where: target.contains) {
                    let app = Bundle.main.executableURL!.resolvingSymlinksInPath()
                        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                    _ = try? await NSWorkspace.shared.open(
                        [url], withApplicationAt: app, configuration: .init())
                } else {
                    NSWorkspace.shared.open(url)
                }
            } else if let path = first?.stringValue {
                NSWorkspace.shared.open(URL(filePath: (path as NSString).expandingTildeInPath))
            }
            return nil
        case ("system", "showInFinder"):
            if let path = first?.stringValue {
                NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
            }
            return nil
        case ("system", "applications"):
            if let path = first?.stringValue, !path.isEmpty {
                let target = URL(filePath: (path as NSString).expandingTildeInPath)
                return NSWorkspace.shared.urlsForApplications(toOpen: target).map(describe(application:))
            }
            return applications
        case ("system", "defaultApplication"):
            guard let target = first?.stringValue else { return nil }
            let url = URL(string: target).flatMap { $0.scheme == nil ? nil : $0 } ?? URL(filePath: target)
            return NSWorkspace.shared.urlForApplication(toOpen: url).map(describe(application:))
        case ("system", "frontmostApplication"):
            return NSWorkspace.shared.frontmostApplication?.bundleURL.map(describe(application:))
        case ("system", "updateCommandMetadata"):
            if let fields = first?.objectValue, fields.keys.contains("subtitle") {
                tell(.setSubtitle(fields["subtitle"]?.stringValue))
            }
            return nil
        case ("system", "openWith"):
            if let path = first?.stringValue {
                NSWorkspace.shared.open(URL(filePath: (path as NSString).expandingTildeInPath))
            }
            return nil
        case ("system", "trash"):
            for path in (first?.arrayValue ?? []).compactMap(\.stringValue) {
                try FileManager.default.trashItem(
                    at: URL(filePath: (path as NSString).expandingTildeInPath), resultingItemURL: nil)
            }
            return nil
        case ("system", "selectedText"):
            guard case .text(let text) = try await ask(.selectedText) else {
                throw ExtensionHostError.unsupported("getSelectedText without a selection")
            }
            return text
        case ("system", "selectedFinderItems"):
            return try finderSelection()
        case ("system", "launchCommand"):
            let options = first?.objectValue ?? [:]
            if let other = options["extensionName"]?.stringValue, other != package.name {
                throw ExtensionHostError.unsupported("Launching another extension's command")
            }
            guard let name = options["name"]?.stringValue else { return nil }
            var passed: [String: String] = [:]
            for (key, value) in options["arguments"]?.objectValue ?? [:] { passed[hostName(key)] = value.stringValue }
            let context = options["context"].map { ExtensionRuntime.jsonString(from: $0.jsonValue) }
            try await ask(
                .launch(
                    command: hostName(name), arguments: passed, context: context,
                    inBackground: options["type"]?.stringValue == "background"))
            return nil
        case ("window", "openPreferences"):
            tell(.openSettings)
            return nil
        case ("oauth", "authorize"):
            guard let url = first?.stringValue.flatMap(URL.init(string:)), arguments.count > 1,
                let scheme = arguments[1].stringValue
            else { throw URLError(.badURL) }
            return try await SignInSession().run(url: url, callbackScheme: scheme).absoluteString
        case ("oauth", "getTokens"):
            return tokens[first?.stringValue ?? ""]
        case ("oauth", "setTokens"):
            var all = tokens
            all[first?.stringValue ?? ""] = arguments.count > 1 ? arguments[1].stringValue : nil
            tokens = all
            return nil
        case ("form", "store"):
            return nil
        case ("dns", _):
            return await ExtensionNameResolver.resolve(first)
        case ("websocket", _):
            return try await sockets.perform(method: method, arguments: arguments)
        default:
            throw ExtensionHostError.unsupported("\(api).\(method)")
        }
    }

    /// Read once: an extension may ask once per row.
    private lazy var applications: [[String: Any]] = installedApplications().map(describe(application:))

    /// Asked of Finder, which macOS attributes to Tinycast.
    private func finderSelection() throws -> [[String: String]] {
        let source = """
            tell application "Finder" to set chosen to selection as alias list
            set out to ""
            repeat with anItem in chosen
                set out to out & POSIX path of anItem & linefeed
            end repeat
            return out
            """
        var error: NSDictionary?
        guard let text = NSAppleScript(source: source)?.executeAndReturnError(&error).stringValue else {
            throw ExtensionHostError.unsupported("getSelectedFinderItems without Finder access")
        }
        return text.split(separator: "\n").map { ["path": String($0)] }
    }

    private func installedApplications() -> [URL] {
        ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities"]
            .flatMap {
                (try? FileManager.default.contentsOfDirectory(
                    at: URL(filePath: $0), includingPropertiesForKeys: nil)) ?? []
            }
            .filter { $0.pathExtension == "app" }
    }

    private func describe(application url: URL) -> [String: Any] {
        let name = url.deletingPathExtension().lastPathComponent
        return [
            "name": name, "localizedName": name, "path": url.path,
            "bundleId": Bundle(url: url)?.bundleIdentifier as Any? ?? NSNull()
        ]
    }

    /// Kept beside the extension's data, readable by this user only.
    private var tokensURL: URL? { storageURL?.deletingLastPathComponent().appending(path: "bridge-tokens.json") }

    private var tokens: [String: String] {
        get {
            guard let tokensURL, let data = try? Data(contentsOf: tokensURL) else { return [:] }
            return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
        }
        set {
            guard let tokensURL, let data = try? JSONEncoder().encode(newValue) else { return }
            FileManager.default.createFile(
                atPath: tokensURL.path, contents: data, attributes: [.posixPermissions: 0o600])
        }
    }

    private var local: [String: Any] {
        get { storage["local"] as? [String: Any] ?? [:] }
        set { storage["local"] = newValue; save() }
    }

    private var pendingSave: Task<Void, Never>?

    /// One write for a burst of changes; `flush` covers a stop that lands first.
    private func save() {
        guard pendingSave == nil else { return }
        pendingSave = Task {
            try? await Task.sleep(for: .milliseconds(500))
            flush()
        }
    }

    private func flush() {
        pendingSave = nil
        guard let storageURL, let data = try? JSONSerialization.data(withJSONObject: storage) else { return }
        try? data.write(to: storageURL, options: .atomic)
    }
}

@main
enum RaycastBridge {
    @MainActor
    static func main() {
        let arguments = CommandLine.arguments
        let executable = Bundle.main.executableURL!.resolvingSymlinksInPath()
        if arguments.count == 4, arguments[1] == "generate" {
            do {
                try Generator.run(
                    source: URL(filePath: arguments[2]), into: URL(filePath: arguments[3]), helper: executable)
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("\(error)\n".utf8))
                exit(1)
            }
        }
        if arguments.count == 3, arguments[1] == "generate-store" {
            do {
                try Generator.store(into: URL(filePath: arguments[2]), helper: executable)
                exit(0)
            } catch {
                exit(1)
            }
        }
        // Spawned as `<wrapper>.tcext/Contents/MacOS/<id>`, a link to this binary.
        let wrapper = URL(filePath: arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
        guard
            let data = try? Data(contentsOf: wrapper.appending(path: "Resources/bridge.json")),
            let config = try? JSONDecoder().decode(BridgeConfig.self, from: data)
        else { exit(2) }
        let receive: @MainActor (ExtensionWire.ToExtension) async -> Void
        if config.builtin == "store" {
            let store = Store(helper: executable)
            receive = { store.receive($0) }
        } else {
            guard let package = try? RaycastPackage(directory: URL(filePath: config.source)) else { exit(2) }
            let bridge = Bridge(package: package)
            receive = { await bridge.receive($0) }
        }
        let messages = AsyncStream<ExtensionWire.ToExtension> { continuation in
            Thread.detachNewThread {
                while let message = try? PipeFraming.read(
                    ExtensionWire.ToExtension.self, from: .standardInput,
                    maximum: ExtensionWire.maximumFrameBytes)
                {
                    continuation.yield(message)
                }
                continuation.finish()
            }
        }
        Task { @MainActor in
            for await message in messages {
                // Replies must not queue behind a call that is waiting for them.
                if case .reply = message { await receive(message) }
                else { Task { await receive(message) } }
            }
            exit(0)
        }
        // A run loop rather than `dispatchMain`: the sign-in window needs one.
        RunLoop.main.run()
    }
}
