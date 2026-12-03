# VBridge Connector for Android

A small, native Material 3 client for CSQTT and SRTP. The protocol implementation is
shared with the Apple app through a local Go module dependency; no Rust client
or PolyForm-licensed Android source is copied into this application.

## Included

- Encrypted CSQTT links, QR scanning, JSON file import/export and manual entry.
- Saved clients, rename/edit/delete, 3–100 requested streams.
- Android `VpnService`, foreground notification with disconnect action, session
  traffic totals, active streams, local diagnostics and network-change recovery.
  The persistent VPN notification offers disconnect and reconnect actions.
- Device-local VK sign-in and token-based call creation for links carrying tokens.
- About page with project links and credits, plus the VBridge app icon.
- Light, dark and system themes. Profiles and VK cookies are encrypted using
  Android Keystore; Android backup is disabled. Imports never auto-connect.

Requires Android 8.0+. Deployment, server administration and WDTT remain in the
main app. Existing CSQTT profiles keep their protocol; the editor offers SRTP
as a separate selection (default server port 57000).

## SRTP and DION

SRTP uses the shared DTLS/SRTP TURN transport plus the WireGuard Go engine. Paste
an ordinary wg-quick configuration in the client's WireGuard field, enter the
SRTP server's host/port, and choose VK or DION Call. The initial implementation
accepts one IPv4 interface address and one peer, with optional preshared key,
DNS, MTU and keepalive; Amnezia parameters and shell hooks are rejected. Client
JSON uses `mode: "srtp"` and `wgQuickConfig` alongside host, port, hashes and workers.
Apple SRTP profile JSON with `transportMode`, `peerAddr`, `nValue`, `vkLink` and
`wgQuickConfig` is also normalized on import. Existing encrypted CSQTT links
continue to select CSQTT.

Sign in through **Settings → DION Authorization** before enabling DION Call.
The browser opens DION's standalone passport. Saving stops the browser before
native refresh/verification; guest accounts cannot be saved as creators. The
creator account makes temporary rooms, while the VPN joins as a separate guest
with a random name. Both CSQTT and SRTP use the shared 55-minute rotation policy
(or an earlier token deadline), with a new call on rotation. Logs include the
current call URL. Account tokens are device-local, encrypted, excluded from
profile exports and updated synchronously before a rotated refresh token is
used again. Signing out stops the active VPN. Tests/builds are run by CI.


## Build

Use JDK 17, Go 1.26, Android SDK 36, Build Tools 35.0.0 and NDK 27.2.12479018.

```sh
export JAVA_HOME=/path/to/jdk17
export ANDROID_HOME=/path/to/android-sdk
./scripts/build-core.sh
./gradlew testDebugUnitTest assembleDebug
```

The local development APK is `app/build/outputs/apk/debug/app-debug.apk`.
The stable application ID is `com.prodject.vbridge.connector.preview`, retained
from the first device builds so existing installations can update in place.
The app version is set in `gradle.properties` (currently 1.0.0). CI uses a
monotonically increasing version code: 1,000,000 + the workflow run number.

For a signed distribution build, set `ANDROID_KEYSTORE_PATH`,
`ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS` and `ANDROID_KEY_PASSWORD`,
then run `./gradlew lintRelease assembleRelease`. The signed APK is
`app/build/outputs/apk/release/app-release.apk`.

GitHub Actions restores the same signing identity on every run from repository
secrets `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`,
`ANDROID_KEY_ALIAS` and `ANDROID_KEY_PASSWORD`. The repository variable
`ANDROID_SIGNING_CERT_SHA256` pins the expected certificate fingerprint; a
mismatch fails the build. Keep an offline backup of the keystore and credentials.
Do not replace the signing identity between releases. CI checks the signature,
publishes the signed APK directly in the common pre-release, without depending
on Actions artifact storage. The build order is IPA → DMG → APK; Android runs
only after the Apple packages have been published successfully.

Native libraries use 16-KB-compatible segment alignment. The wrapper and
dependencies are pinned. The generated AAR and signing credentials are not
committed. No Apple project files or Go package sources are moved by this port.

## Networking and scope

The service excludes its own package from VPN routing, and explicitly protects
TURN control sockets. This keeps Go's VK requests and DNS outside their own
transport and prevents recursive routing. Other apps use the VPN. IPv6 is
captured as well; the pinned IPv4 server does not provide IPv6 Internet service,
so IPv6-only destinations are not supported. The Go bridge handles raw Android
IP packets, without the four-byte Darwin utun prefix and without MTU ioctls.

VK can require an authenticated account or captcha. Sign in under Settings
when anonymous joins are rejected; a link's missing/revoked access token must
be replaced by the server owner. Interactive extension-style captcha solving,
always-on VPN, per-app split tunneling and automatic boot reconnect are outside
this first connector. A denied VPN permission never starts a tunnel.

Before release, verify a real client on an Android device: successful bootstrap,
bidirectional traffic, DNS, screen-off operation, disconnect/cancel, Wi-Fi to
cellular handover, and reconnect. Emulator/UI checks do not prove VPS reachability.

## Checks

```sh
(cd core && go test -race ./mobile)
./gradlew lintDebug assembleDebugAndroidTest
# With an authorized USB device:
./gradlew connectedDebugAndroidTest
```

The Go parser is checked against the same compatibility vectors as iOS. Device
smoke tests cover launch/import controls and a real Go/JNI + Android Keystore
round trip, without making a network connection or importing personal profiles.

To verify real notification actions on a device with an imported working client
and VPN consent already granted, run the opt-in integration test:

```sh
./gradlew connectedDebugAndroidTest -Pandroid.testInstrumentationRunnerArguments.class=com.prodject.vbridge.android.VpnNotificationDeviceTest -Pandroid.testInstrumentationRunnerArguments.liveVpn=true
```

This test connects, verifies the ongoing notification, reconnects the same
client and disconnects. It never exports the client configuration.
