import Foundation

/// The old engine's render tree, rebuilt as the host's `ExtensionUI`. It remembers what the host
/// needs asked back: each row's detail pane, and each form field's handlers.
final class Translator {
    struct Field {
        var node: RenderNode
        var sent: ExtensionUI.Form.Value?
        var fromHost: ExtensionUI.Form.Value?
    }

    var assets = URL(filePath: "/")
    private(set) var previews: [String: ExtensionUI.Detail] = [:]
    var fields: [String: Field] = [:]
    private(set) var filterHandler: String?
    private(set) var filterValue: String?

    func ui(_ root: RenderNode) -> ExtensionUI {
        previews = [:]
        filterHandler = nil
        switch root.type {
        case "List": return .list(list(root))
        case "Grid": return .grid(grid(root))
        case "Detail": return .detail(detail(root))
        case "Form": return .form(form(root))
        default: return .detail(.init(markdown: "This screen (`\(root.type)`) is not supported yet."))
        }
    }

    // MARK: - Collections

    private struct Collected {
        var title: String?
        var subtitle: String?
        var items: [RenderNode]
    }

    private func collect(_ root: RenderNode) -> (sections: [Collected], empty: RenderNode?) {
        var sections: [Collected] = []
        var loose: [RenderNode] = []
        var empty: RenderNode?
        for child in root.children where !child.isText {
            if child.type.hasSuffix(".Item") {
                loose.append(child)
            } else if child.type.hasSuffix(".Section") {
                if !loose.isEmpty { sections.append(.init(items: loose)); loose = [] }
                sections.append(
                    .init(
                        title: child.string("title"), subtitle: child.string("subtitle"),
                        items: child.children.filter { $0.type.hasSuffix(".Item") }))
            } else if child.type.hasSuffix(".EmptyView") {
                empty = child
            }
        }
        if !loose.isEmpty { sections.append(.init(items: loose)) }
        return (sections, empty)
    }

    private func emptyState(_ node: RenderNode?) -> ExtensionUI.EmptyState? {
        node.map {
            .init(
                kind: .noData, title: $0.string("title") ?? "No Results",
                message: $0.string("description"), action: actions($0.node("actions")).first,
                image: image($0.props["icon"]))
        }
    }

    private func searchesRemotely(_ root: RenderNode) -> Bool {
        root.handler("onSearchTextChange") != nil && root.bool("filtering") != true
    }

    /// The accessory dropdown beside the search field.
    private func filter(_ root: RenderNode) -> (ExtensionUI.Filter?, ExtensionUI.CollectionControls?) {
        guard let dropdown = root.node("searchBarAccessory"), dropdown.type.hasSuffix(".Dropdown") else {
            return (nil, nil)
        }
        filterHandler = dropdown.handler("onChange")
        var groups: [ExtensionUI.Filter.Group] = []
        var loose: [ExtensionUI.Filter.Option] = []
        func option(_ node: RenderNode) -> ExtensionUI.Filter.Option? {
            guard let value = node.string("value") else { return nil }
            return .init(id: value, title: node.string("title") ?? value, image: image(node.props["icon"]))
        }
        for child in dropdown.children where !child.isText {
            if child.type.hasSuffix(".Section") {
                groups.append(.init(title: child.string("title"), options: child.children.compactMap(option)))
            } else if let found = option(child) {
                loose.append(found)
            }
        }
        if !loose.isEmpty { groups.insert(.init(options: loose), at: 0) }
        guard !groups.isEmpty else { return (nil, nil) }
        filterValue = dropdown.string("value") ?? dropdown.string("defaultValue") ?? groups.first?.options.first?.id
        return (
            .init(title: dropdown.string("tooltip") ?? "Filter", groups: groups),
            .init(initialFilterID: filterValue))
    }

    private func list(_ root: RenderNode) -> ExtensionUI.List {
        let showsPreview = root.bool("isShowingDetail") ?? false
        let collected = collect(root)
        let (filter, controls) = filter(root)
        return .init(
            sections: collected.sections.map {
                .init(title: $0.title, subtitle: $0.subtitle, items: $0.items.map(item))
            },
            isLoading: root.bool("isLoading") ?? false, handlesSearch: searchesRemotely(root),
            searchPlaceholder: root.string("searchBarPlaceholder"), filter: filter,
            emptyState: emptyState(collected.empty), showsPreview: showsPreview ? true : nil,
            controls: controls)
    }

    private func item(_ node: RenderNode) -> ExtensionUI.List.Item {
        let title = node.string("title") ?? node.object("content")?["title"]?.stringValue ?? ""
        let id = node.string("id") ?? "node-\(node.id)"
        if let pane = node.node("detail") { previews[id] = detail(pane) }
        return .init(
            id: id, title: title, subtitle: node.string("subtitle"), image: image(node.props["icon"]),
            accessories: node.array("accessories").compactMap(accessory),
            keywords: node.array("keywords").compactMap(\.stringValue),
            actions: actions(node.node("actions")))
    }

    private func grid(_ root: RenderNode) -> ExtensionUI.Grid {
        let collected = collect(root)
        let (filter, controls) = filter(root)
        let columns = Int(root.double("columns") ?? 5)
        return .init(
            sections: collected.sections.map {
                .init(title: $0.title, subtitle: $0.subtitle, items: $0.items.compactMap(cell))
            },
            columns: min(max(columns, 1), 8), isLoading: root.bool("isLoading") ?? false,
            handlesSearch: searchesRemotely(root), searchPlaceholder: root.string("searchBarPlaceholder"),
            filter: filter, emptyState: emptyState(collected.empty), controls: controls)
    }

    private func cell(_ node: RenderNode) -> ExtensionUI.Grid.Item? {
        let content = node.props["content"]
        let picture = image(content) ?? image(content?.objectValue?["value"])
        return .init(
            id: node.string("id") ?? "node-\(node.id)",
            image: picture ?? .init(.symbol("square.fill"), tint: color(content?.objectValue?["color"])),
            title: node.string("title"), subtitle: node.string("subtitle"),
            keywords: node.array("keywords").compactMap(\.stringValue),
            actions: actions(node.node("actions")))
    }

    // MARK: - Detail

    private func detail(_ node: RenderNode) -> ExtensionUI.Detail {
        let metadata = node.node("metadata")?.children.compactMap(metadata) ?? []
        return .init(
            markdown: node.string("markdown") ?? "", isLoading: node.bool("isLoading") ?? false,
            actions: actions(node.node("actions")), metadata: metadata.isEmpty ? nil : metadata)
    }

    private func metadata(_ node: RenderNode) -> ExtensionUI.Detail.Metadata? {
        let title = node.string("title") ?? ""
        switch node.type {
        case "Detail.Metadata.Label":
            let text = node.string("text") ?? node.object("text")?["value"]?.stringValue ?? ""
            return .text(label: title, value: text, icon: image(node.props["icon"]))
        case "Detail.Metadata.Separator":
            return .separator
        case "Detail.Metadata.Link":
            guard let target = node.string("target"), let url = URL(string: target) else { return nil }
            return .link(label: title, title: node.string("text") ?? target, url: url)
        case "Detail.Metadata.TagList":
            let tags = node.children.filter { !$0.isText }.map {
                ExtensionUI.Detail.Metadata.Tag($0.string("text") ?? "", color: color($0.props["color"]) ?? .primary)
            }
            return .tags(label: title, values: tags)
        default:
            return nil
        }
    }

    // MARK: - Forms

    private func form(_ root: RenderNode) -> ExtensionUI.Form {
        var result: [ExtensionUI.Form.Field] = []
        var note: String?
        var seen: Set<String> = []
        for node in root.children where !node.isText {
            if node.type == "Form.Description" {
                note = [node.string("title"), node.string("text")].compactMap(\.self).joined(separator: ": ")
                continue
            }
            if node.type == "Form.Separator" {
                result.append(.init(id: "node-\(node.id)", title: "", kind: .separator))
                continue
            }
            guard let id = node.string("id"), seen.insert(id).inserted,
                let field = field(node, id: id, note: note)
            else { continue }
            note = nil
            result.append(field)
        }
        if let note { result.append(.init(id: "note", title: "", kind: .separator, description: note)) }
        fields = fields.filter { seen.contains($0.key) }
        return .init(fields: result, actions: actions(root.node("actions")))
    }

    private func field(_ node: RenderNode, id: String, note: String?) -> ExtensionUI.Form.Field? {
        var state = fields[id] ?? Field(node: node)
        state.node = node
        let current = value(of: node)
        // Echoing what the user typed back as a new default would overwrite newer keystrokes.
        if current != state.fromHost || state.sent == nil {
            state.sent = current
            state.fromHost = current
        }
        fields[id] = state
        let text: String = if case .text(let text) = state.sent { text } else { "" }
        let placeholder = node.string("placeholder")
        let kind: ExtensionUI.Form.Field.Kind
        switch node.type {
        case "Form.TextField": kind = .text(value: text, placeholder: placeholder)
        case "Form.TextArea": kind = .textArea(value: text, placeholder: placeholder)
        case "Form.PasswordField": kind = .secureText(placeholder: placeholder)
        case "Form.Checkbox": kind = .checkbox(state.sent == .bool(true))
        case "Form.Dropdown": kind = .dropdown(options: options(node), value: text.isEmpty ? nil : text)
        case "Form.TagPicker":
            let chosen: [String] = if case .texts(let values) = state.sent { values } else { [] }
            kind = .multiSelect(options: options(node), values: chosen)
        case "Form.DatePicker": kind = .date(value: text)
        case "Form.FilePicker":
            kind = .picker(node.bool("canChooseDirectories") == true && node.bool("canChooseFiles") == false ? .folder : .file)
        default: return nil
        }
        var title = node.string("title") ?? node.string("label") ?? ""
        if title.isEmpty { title = node.string("label") ?? id }
        let help = [note, node.string("info"), node.string("error")].compactMap(\.self).joined(separator: "\n")
        return .init(
            id: id, title: title, kind: kind, description: help.isEmpty ? nil : help,
            events: node.type == "Form.PasswordField" ? nil : [.change, .blur])
    }

    private func value(of node: RenderNode) -> ExtensionUI.Form.Value {
        let raw = node.props["value"]
        switch node.type {
        case "Form.Checkbox": return .bool(raw?.boolValue ?? false)
        case "Form.TagPicker", "Form.FilePicker": return .texts(raw?.arrayValue?.compactMap(\.stringValue) ?? [])
        case "Form.DatePicker":
            guard let date = raw?.dateValue else { return .text("") }
            return .text(Self.day.string(from: date))
        default: return .text(raw?.stringValue ?? "")
        }
    }

    static let day: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private func options(_ node: RenderNode) -> [ExtensionUI.Form.Option] {
        var seen: Set<String> = []
        func walk(_ node: RenderNode) -> [ExtensionUI.Form.Option] {
            node.children.flatMap { child -> [ExtensionUI.Form.Option] in
                if child.type.hasSuffix(".Section") { return walk(child) }
                guard let value = child.string("value"), seen.insert(value).inserted else { return [] }
                return [.init(value: value, title: child.string("title") ?? value)]
            }
        }
        return walk(node)
    }

    // MARK: - Menu bar

    func menuBar(_ root: RenderNode) -> ExtensionUI.MenuBar {
        var sections: [ExtensionUI.MenuBar.Section] = []
        var loose: [ExtensionUI.MenuBar.Item] = []
        for child in root.children where !child.isText {
            if child.type.hasSuffix(".Section") {
                if !loose.isEmpty { sections.append(.init(items: loose)); loose = [] }
                sections.append(.init(title: child.string("title"), items: child.children.compactMap(menuItem)))
            } else if child.type.hasSuffix(".Separator") {
                if !loose.isEmpty { sections.append(.init(items: loose)); loose = [] }
            } else if let item = menuItem(child) {
                loose.append(item)
            }
        }
        if !loose.isEmpty { sections.append(.init(items: loose)) }
        let picture = image(root.props["icon"])
        let title = root.string("title")
        return .init(
            title: title, image: picture ?? (title == nil ? .init(.symbol("puzzlepiece.extension")) : nil),
            tooltip: root.string("tooltip"), isLoading: root.bool("isLoading") ?? false, sections: sections)
    }

    private func menuItem(_ node: RenderNode) -> ExtensionUI.MenuBar.Item? {
        guard !node.isText else { return nil }
        let title = node.string("title") ?? ""
        let subtitle = node.string("subtitle")
        let picture = image(node.props["icon"])
        let tooltip = node.string("tooltip")
        if node.type.hasSuffix(".Submenu") {
            let inner = node.children.compactMap(menuItem)
            return .init(
                title: title, image: picture, tooltip: tooltip, kind: .submenu([.init(items: inner)]))
        }
        guard node.type.hasSuffix(".Item") else { return nil }
        guard let handler = node.handler("onAction") else {
            return .init(title: title, subtitle: subtitle, image: picture, tooltip: tooltip, kind: .label)
        }
        return .init(
            title: title, subtitle: subtitle, image: picture, tooltip: tooltip,
            kind: .action(id: handler, shortcut: shortcut(node.object("shortcut")), alternate: nil, isChecked: false))
    }

    // MARK: - Shared

    private func accessory(_ value: RenderValue) -> ExtensionUI.List.Accessory? {
        guard let fields = value.objectValue else { return nil }
        if let tag = fields["tag"] {
            let text = tag.stringValue ?? tag.objectValue?["value"]?.stringValue
            return text.map { .tag($0, color: color(tag.objectValue?["color"]) ?? .primary) }
        }
        if let text = fields["text"] {
            return (text.stringValue ?? text.objectValue?["value"]?.stringValue).map { .text($0) }
        }
        if let date = fields["date"]?.dateValue { return .date(date) }
        if let icon = image(fields["icon"]) {
            return .icon(icon, tooltip: fields["tooltip"]?.stringValue ?? "")
        }
        return nil
    }

    private func color(_ value: RenderValue?) -> ExtensionUI.Color? {
        guard let text = value?.stringValue ?? value?.objectValue?["light"]?.stringValue else { return nil }
        let names = ["magenta": "pink", "primary-text": "primary", "secondary-text": "secondary"]
        let name = text.replacingOccurrences(of: "raycast-", with: "")
        return ExtensionUI.Color(rawValue: names[name] ?? name)
    }

    private func image(_ value: RenderValue?) -> ExtensionUI.Image? {
        guard let value else { return nil }
        if let fields = value.objectValue {
            if let path = fields["fileIcon"]?.stringValue { return fileIcon(path, tint: nil) }
            let source = fields["source"]?.stringValue ?? fields["source"]?.objectValue?["light"]?.stringValue
            guard let source else { return image(fields["value"]) }
            return image(named: source, tint: color(fields["tintColor"]))
        }
        return value.stringValue.flatMap { image(named: $0, tint: nil) }
    }

    private func image(named name: String, tint: ExtensionUI.Color?) -> ExtensionUI.Image? {
        if name.hasPrefix("http"), let url = URL(string: name) { return .init(.remote(url), tint: tint) }
        if name.hasSuffix("-16") { return .init(.symbol(RaycastIcons.symbol(for: name)), tint: tint) }
        if name.hasPrefix(assets.path + "/") { return asset(String(name.dropFirst(assets.path.count + 1)), tint: tint) }
        if name.hasPrefix("/") { return fileIcon(name, tint: tint) }
        if FileManager.default.fileExists(atPath: assets.appending(path: name).path) {
            return asset(name, tint: tint)
        }
        return nil
    }

    /// The host rejects the whole screen over one path it won't take, so such a picture is left out.
    private func fileIcon(_ path: String, tint: ExtensionUI.Color?) -> ExtensionUI.Image? {
        let full = (path as NSString).expandingTildeInPath
        return full.hasPrefix("/") ? .init(.fileIcon(full), tint: tint) : nil
    }

    private func asset(_ path: String, tint: ExtensionUI.Color?) -> ExtensionUI.Image? {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { return nil }
        return .init(.asset(path), tint: tint)
    }

    func actions(_ panel: RenderNode?) -> [ExtensionUI.Action] {
        guard let panel else { return [] }
        return panel.children.compactMap { node in
            switch node.type {
            case "Action":
                guard let handler = node.handler("onAction") else { return nil }
                return ExtensionUI.Action(
                    id: handler, title: node.string("title") ?? "Action", image: image(node.props["icon"]),
                    shortcut: shortcut(node.object("shortcut")),
                    role: node.string("style") == "destructive" ? .destructive : nil)
            case "ActionPanel.Section":
                return .section(node.string("title"), actions: actions(node))
            case "ActionPanel.Submenu":
                return .submenu(node.string("title") ?? "", id: "node-\(node.id)", actions: actions(node))
            default:
                return nil
            }
        }
    }

    private func shortcut(_ value: [String: RenderValue]?) -> ExtensionUI.Shortcut? {
        guard var value else { return nil }
        value = value["macOS"]?.objectValue ?? value
        guard let key = value["key"]?.stringValue else { return nil }
        let names: [String: ExtensionUI.Shortcut.Modifier] = [
            "cmd": .command, "ctrl": .control, "opt": .option, "shift": .shift
        ]
        let modifiers = (value["modifiers"]?.arrayValue ?? []).compactMap { $0.stringValue.flatMap { names[$0] } }
        return .init(key: key, modifiers: modifiers)
    }
}
