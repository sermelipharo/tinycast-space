import AppKit
import AuthenticationServices

/// OAuth for an extension: the system's sign-in sheet, which catches the redirect by scheme without
/// anything registering `raycast://`.
@MainActor
final class SignInSession: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private let anchor: NSWindow

    override init() {
        NSApplication.shared.setActivationPolicy(.accessory)
        anchor = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1, height: 1), styleMask: .borderless,
            backing: .buffered, defer: true)
        anchor.center()
        super.init()
    }

    func run(url: URL, callbackScheme: String) async throws -> URL {
        NSApp.activate()
        return try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callback: .customScheme(callbackScheme)) {
                redirect, error in
                if let redirect {
                    continuation.resume(returning: redirect)
                } else {
                    continuation.resume(throwing: error ?? ExtensionHostError.unsupported("Sign-in"))
                }
            }
            session.presentationContextProvider = self
            self.session = session
            if !session.start() {
                continuation.resume(throwing: ExtensionHostError.unsupported("Starting the sign-in window"))
            }
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { anchor }
}
