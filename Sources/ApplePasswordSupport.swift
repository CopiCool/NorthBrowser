import AuthenticationServices
import AppKit

// MARK: - ApplePasswordSupport

/// Uses Apple's native Password AutoFill / iCloud Keychain presentation
/// (ASAuthorizationAppleIDButton) wherever the system provides it.
final class ApplePasswordSupport {
    static let shared = ApplePasswordSupport()

    private init() {}

    /// Adds an "Sign in with Apple" button to a given view.
    func addAppleSignInButton(to view: NSView) {
        let button = ASAuthorizationAppleIDButton(authorizationButtonType: .signIn,
                                                  authorizationButtonStyle: .black)
        button.frame = NSRect(x: 16, y: 8, width: 200, height: 36)
        view.addSubview(button)
    }
}
