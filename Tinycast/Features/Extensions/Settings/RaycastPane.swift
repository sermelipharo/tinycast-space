import SwiftUI

/// tinycast-space: what the Extensions pane says about Raycast extensions, beside upstream's own rows.
@MainActor
enum RaycastPane {
    /// Rows are added in pages, so a long list never freezes the window as it opens.
    static let page = 20

    static func reveal(_ shown: Binding<Int>, of count: Int) async {
        while shown.wrappedValue < count {
            try? await Task.sleep(for: .milliseconds(30))
            guard !Task.isCancelled else { return }
            shown.wrappedValue += page
        }
    }

    /// Two engines, told apart on each row.
    static func subtitle(of item: ExtensionLibrary.Item) -> String {
        let engine = if case .raycast = item.bundle.origin { "Raycast" } else { "Tinycast" }
        return "\(engine) · \(item.manifest.description)"
    }

    static var footer: some View {
        Text(
            verbatim: """
                Raycast extensions run through the bridge: run “Raycast Store” in the launcher to \
                install or update them. Tinycast extensions are native.
                """)
    }

    struct LoadingRow: View {
        var body: some View {
            HStack(spacing: Theme.Spacing.sm) {
                ProgressView().controlSize(.small)
                Text(verbatim: "Loading extensions…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }
}
