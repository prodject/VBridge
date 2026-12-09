# VBridge for macOS

A native SwiftUI/AppKit application for macOS 26 and later, with Liquid Glass controls, a desktop sidebar, connection statistics, profile management and an exportable activity log. It runs independently of the iOS app and does not use Mac Catalyst or its Network Extension target.

## Everyday use

Install `VBridge.app` from the macOS DMG and run **VBridge Helper.pkg** once, approving the administrator prompt. Import an SRTP, CSQTT or WDTT link or a VBridge profile JSON file, select a profile, and connect. DION and VK sign-in are available in Settings. Profiles and account sessions are stored in the Mac Keychain; existing Catalyst profile preferences migrate after a successful secure save. The bundle identifier remains `com.prodject.vbridge.mac`.

**Settings → Hide from Dock** removes the Dock icon immediately. VBridge remains in the menu bar, with Connect, Disconnect, Reconnect, profile selection, Open VBridge and Settings actions. Closing the window keeps the app running. Quitting while connected asks whether to disconnect or leave the VPN running.

**VBridge Share** sends SRTP profiles to iPhone, Android and Mac clients on the same local network. Both devices must compare and approve the displayed code. DION/VK account sessions are never transferred. A copied WireGuard identity must not be connected on two devices at once.

## Updates

**Settings → Autoupdate** checks GitHub at launch and every six hours and offers new Mac releases. Updates require an explicit **Download & Install** confirmation. The updater verifies the release asset's size and published SHA-256, mounts the DMG read-only, checks the app identity/version/code signature, and restarts the app using an unprivileged installer. A previous app bundle is retained as `.VBridge.previous.app` beside the installed app for rollback. Apps running from a read-only DMG must first be moved to a writable installation folder. After an update, VBridge offers the bundled helper installer separately; macOS administrator approval remains required.

The connection dashboard fits the available window size without scrolling. Its measured content scales proportionally when the window shrinks; the profile list and activity log retain scrolling for longer content.

## Source boundaries

- `Sources/VBridgeMac/`: the native Mac interface, application lifecycle, Keychain storage, WebKit authorization and connection state machine.
- `core/`: the Mac-only privileged Go helper entry point, network ownership/recovery and DION session persistence. It has its own Go module and build script.
- `../wireguard-apple/Sources/WireGuardKitGo/`: shared protocol implementations (SRTP, CSQTT, WDTT, TURN and WireGuard). Legacy helper source paths are symlinks to `core/` so existing protocol/source checks continue to resolve them.
- `scripts/prepare-sources.sh`: explicitly stages platform-neutral profile schemas, link parsing and authorization validation from `TurnBridge/`. No iOS view, UIKit app lifecycle or iOS tunnel controller enters the Mac target.
- `../TurnBridge/DeployAssets/`: common server resources, copied into the Mac bundle by packaging.

The native client provides connection/profile/account management and sharing. The iOS server-deployment and advanced routing screens are not compiled into this application; sharing the bundled server assets does not make those screens available on Mac. Existing helper network safety and route recovery remain in place.

## Builds

GitHub Actions builds the native universal app (Apple Silicon and Intel) with `bash osx/scripts/build-app.sh`, and the independent universal helper with `bash osx/scripts/build-helper.sh`. Both use the release's shared `APP_VERSION` and `APP_BUILD`. The macOS job depends only on version preparation and the common test gates, then runs in parallel with iOS and Android.

The helper build stages common low-level bridge adapters into an ignored build directory and combines them with this folder's own Go entry point/module. It does not copy or fork the shared protocol implementations. The app's Swift Package is `osx/Package.swift`; `TurnBridge.xcodeproj` now contains only the iOS targets.

The release is ad-hoc signed for the project's existing distribution flow. A full native build and an actual VPN/device check must be performed in CI/on macOS before calling a new release verified.
