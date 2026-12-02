import SwiftUI

/// Reuses VBridge's VK login/OAuth flow. A saved cookie is only a way to
/// request a fresh token; the connection still checks that token with VK.
struct CSQTTAuthorizationView: View {
    let onToken: (String) -> Void
    let onCancel: () -> Void

    @State private var needsLogin = !VKCookieStore.isValid()

    var body: some View {
        Group {
            if needsLogin {
                VKAuthorizationView(onSuccess: {
                    needsLogin = false
                }, onCancel: onCancel, dismissOnCompletion: false)
            } else {
                VKCallURLCreatorView(onSuccess: { _ in }, onCancel: onCancel, onNeedsLogin: {
                    needsLogin = true
                }, onAccessToken: onToken, dismissOnCompletion: false)
            }
        }
    }
}
