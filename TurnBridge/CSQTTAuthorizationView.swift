import SwiftUI

/// Shared VK login for authenticated TURN and token-link recovery.
struct CSQTTAuthorizationView: View {
    let onToken: (String) -> Void
    let onCancel: () -> Void
    var requiresLinkToken = true
    var onSession: () -> Void = {}

    @State private var needsLogin = !VKCookieStore.isValid()

    var body: some View {
        Group {
            if needsLogin || !requiresLinkToken {
                VKAuthorizationView(onSuccess: {
                    if requiresLinkToken { needsLogin = false } else { onSession() }
                }, onCancel: onCancel, dismissOnCompletion: false)
            } else {
                VKCallURLCreatorView(onSuccess: { _ in }, onCancel: onCancel, onNeedsLogin: {
                    needsLogin = true
                }, onAccessToken: onToken, dismissOnCompletion: false)
            }
        }
    }
}
