# VBridge

**VBridge** is a network utility. It allows you to securely route your iOS network traffic through TURN servers and WireGuard / Amnezia WG endpoints.

To run the application, you must use a [server](https://github.com/cacggghp/vk-turn-proxy/releases/tag/v1.0.0) running on a VPS.

The project is based on the repositories listed in the **Acknowledgments** section.

## Extended features:

* **Auto-Update Pipeline:** The app can check GitHub Releases and download the latest IPA directly.
* **Manual Update Trigger:** Dedicated **Check update** action on the main screen.
* **Manual Captcha Mode:** Optional mode to disable automatic captcha solving and force manual flow.
* **Amnezia 2.0 Config Support:** Import and use Amnezia 2.0 `.conf` profiles directly.
* **Split Tunneling:** App-wide direct / tunnel routing rules for domains, wildcard domains, IPs, and CIDR ranges, with import/export support.
* **Widget Support:** Small and medium widgets with live connection state, relay IP, and ping dots for Cloudflare / Google / Yandex.
* **Live Activities / Dynamic Island:** Shows VPN connection progress, compact status, relay IP, and ETA while the app is in the background.
* **Shortcut Support:** Connect, disconnect, or toggle the VPN from Shortcuts.
* **Theme Control:** User-selectable app theme (System / Light / Dark).
* **Modernized UI:** Refreshed iOS-style layout with glass cards and status-focused connect controls.
* **CI/CD Release Automation:** GitHub Actions build pipeline with automatic versioning (`3.X`, starting at `3.1`) and release artifact publishing.
* **Built-In WDTT Server Management:** Deploy, inspect, and manage a WDTT server directly from the app, including client listing, create/edit/delete actions, cleanup actions, runtime limits, reinstall flows, and server state export.
  Deploy offers **WDTT Simple**, **WDTT**, **WDTT Plus**, **CSQTT 2.5**, and **SRTP**. WDTT Simple uses the [imported simple server](third_party/wdtt-stable/VBRIDGE.md). WDTT restores the implementation used before commit `92c0070`; WDTT and WDTT Plus build from `third_party/wdtt-server`, with separate installers and runtime settings. CSQTT deploy uses the pinned 2.5.0 server for Linux amd64/arm64, with a systemd service on Debian/Ubuntu.
* **Client Transfer and Share Flows:** Move a WDTT client separately via transfer code, file export/import, quick link, or QR code, with camera-based QR import and compatibility with modern `wdtt://connect?...` links.
  In WDTT client management, **Other Link** offers VK TURN Proxy (`vkturnproxy://import?data=...`, schema v1, SRTP-WRAP-A) and classic WDTT (`wdtt://host:dtls:wg:local:password:hash[,hash]`) exports. Clients can be created without VK calls. For VK TURN Proxy exports, leaving calls empty preserves the receiving app's existing call list; providing calls replaces it. Classic WDTT links require a call URL or hash in the client's Edit settings. Classic links cannot represent IPv6 hosts or passwords containing colons/whitespace; use the VK TURN Proxy option for those. SRTP client management has a **Quick Link** action for VK TURN Proxy's SRTP mode, including the client's WireGuard keys, address, DNS, AllowedIPs and optional PSK; the VK call URL/hash in the Quick Link section is optional and has the same preserve-or-replace behavior. Existing VBridge Copy Profile/Export actions remain available. Formats were checked against [vk-turn-proxy-ios](https://github.com/anton48/vk-turn-proxy-ios/blob/main/VKTurnProxy/VKTurnProxy/BackupManager.swift) and its [link generator](https://github.com/anton48/vk-turn-proxy-ios/blob/main/quick_link.py).
* **User and Admin Separation:** User-facing VPN connection workflows stay available without server administration, while deploy and server-management tools remain grouped under the admin flow.
* **Safer WDTT Reinstall and Recovery:** Reinstall, uninstall, update-preserve, backup, export, and import flows are integrated around the migrated WDTT-Plus-style server management model.
  WDTT Simple supports native Server Backups, including automatic schedules, retention settings, manual creation, verification, export and deletion. Exported snapshots and legacy state archives can be restored from Deploy → Restore Server, with database adaptation and rollback on failed startup. Simple keeps its server backup catalog separately from WDTT/Plus; current deployment credentials are retained during restore. This requires updating both VBridge and the installed WDTT Simple server.
  Before installing or updating WDTT Simple, WDTT or WDTT Plus, VBridge stops the service, validates and adapts `passwords.json`, and backs up the original database and `wg-keys.dat` under `/etc/vbridge-backups/wdtt/`. Missing owner credentials are restored from the deploy settings. Client keys, access passwords, expiry dates and traffic counters are retained. WDTT and WDTT Plus support one bound device per access: switching from a multi-device WDTT Simple access stops with an error until extra devices are unbound or given separate accesses. Invalid databases are never silently reset. Plus-only fields may be discarded by WDTT Simple when it saves its database; the original remains in the backup. This migration requires Python 3 on the VPS.
* **Advanced WDTT Runtime Controls:** Per-profile WDTT settings include VK Calls preflight, fingerprint mode, client ID filtering, worker import hints from WDTT links, and quick-link generation from the profile screen.
* **Resilient VK Bootstrap Path:** WDTT startup prefers the VK Calls path, supports pre-bootstrap TURN probing, preserves a stable device identity, and falls back into captcha-aware recovery only when required.
* **Shareable Admin-State Transfer:** Deploy settings and local server state can be exported from the app for migration or recovery workflows.

## DION call connector

Enable **DION call** below **VK Call** in the client settings. Connecting the
VPN uses a signed-in DION creator account to create a temporary room, then
registers a separate guest with a random name to join it. On Apple clients,
sign in once through **Settings → DION Authorization**, directly below
**VK Authorization**. The embedded browser opens DION's separate sign-in passport,
bypassing the video client's mobile-app and unsupported-browser screens. Successful
login responses and HttpOnly cookies supply the session. If only a refresh cookie
is available, **Save session** stops the web client and exchanges it for account
tokens before verification. Saving shows progress and failures show an alert;
closing cancels an unverified login.
The browser validates that this is an account rather than a guest; passwords are not stored. Account tokens are stored in Keychain
on Apple, transferred to the extension only through start options, and refreshed
by the extension as the single owner. Its latest refresh token is retained across
VPN restarts without requiring an App Group. The macOS privileged helper keeps
its renewed tokens in a root-owned 0600 file. Signing out revokes the local
binding and stops its active VPN session. Android also provides DION Authorization;
its account and rotated tokens are stored in the encrypted Android Keystore vault.
The original VK calls/token remain on this device for switching back.

Apple CSQTT/WDTT accept DION relays advertised by DNS name; the virtual tunnel's
remote address remains numeric as required by NetworkExtension. Runtime status
reports the real worker count and current DION call URL. App logs print
`Using DION Call, URL Call: https://dion.vc/event/...` when a room becomes available
and when rotation replaces it. The URL is a share link; access/refresh tokens
are never included.

For re-signed Apple builds where system provider messages return no response,
runtime telemetry and Bypass use an authenticated TCP channel bound only to
127.0.0.1. Its random port and per-start secret are saved with the VPN profile;
it accepts only runtime-status and bypass requests and stops with the tunnel.
Live Activity Reconnect restarts the saved VPN manager directly, using the
extension's latest Keychain session, without depending on a foreground view.

Apple and Android clients share the Go connector. DION never falls back to
VK login, captcha or VK credential caches.

Each VPN connection owns one DION call shared by its TURN workers and
credential refreshes. The creator account creates replacement calls at rotation;
the account token is never used as the guest's signaling token. Its signaling socket stays open until replacement or
disconnect; signaling loss reconnects to the same call. The call's elapsed-time deadline triggers a reconnect
through a newly created anonymous call within **55 minutes**, or earlier when
the guest JWT declares a sooner expiration (with a safety margin). This is a local
conservative rotation policy, not a verified DION limit of 60 or 70 minutes.
The published [DION conference guide](https://faq.dion.vc/ru/users/functionality_in_the_room)
currently describes other conference-duration/inactivity limits; guest and
TURN policies may differ. Creation and rotation failures are logged. Ambiguous room-creation timeouts
are not replayed automatically: a fresh manual connection is required, avoiding
duplicate room creation. Manual disconnect cancels outstanding work and timers.

The selected provider survives profile storage and transfer. Apple DION/CSQTT
quick sharing uses a versioned `vbridge://` envelope; native `csqtt://` and
classic WDTT/VK links cannot encode provider selection. Android JSON exports
retain the DION flag. Apple DION exports retain the VK call text but omit the
inactive Keychain CSQTT token; re-import the original token link to restore
that VK mode on another device.

**Compatibility:** the connector requires plain `turn:` credentials permitting
relay to the configured VPS, preserving the advertised UDP/TCP transport.
STUN-only and TURN-TLS-only responses return an explicit error. This does not
implement a DION SFU/video tunnel. Authenticated room creation after browser sign-in, TURN permission to an
arbitrary VPS, call keepalive without media exchange and long-running VPN
rotation still need end-to-end verification. Updated lifecycle tests run in
GitHub Actions and gate release builds.

### Protocol recovered from the DION APK

Inspected artifact: `Dion-5.68.0-c6153c3c-prod-web-release.apk`, SHA-256
`40bdd398551369aea301eb89e0d700219dcae5b7f32c7c5bf1f7dbe08f8e864a`.
REA archive parent evidence:
`ev_258895d903fb7fef44bb1bfcb44cb2a13fd51aa262409d807114e558522b163f`.
JADX 1.5.7 recovered the protocol interfaces/serializers statically; the APK
was not run. Some methods required instruction-dump recovery.

| Operation | Request / format | APK evidence |
| --- | --- | --- |
| Register a guest | `POST https://api.dion.vc/platform/v1/users/register/guest` with `name`; `event_id` may be omitted | `rgg`, `ubs`, `vbs`; live response confirmed 200 without account or room |
| Create a temporary room | `POST /conference/v1/events` with `{"type":"temporary"}` and the guest bearer | `lhd.h`, `uj9`, `vj9`, recovered `ijd.a` |
| Legacy temporary-room API | `POST https://api-clients.dion.vc/v2/events/temporary` | `jhd.a` |
| Generate a regular room slug | `GET /conference/v1/events/slug/generate` | `uuv`, `avv`, `i9m` |
| Create a regular room | `POST /conference/v1/events` with `slug`, `event_params`, `is_impersonal_slug`, `type` | `lhd`, `hf9`, `if9`, recovered `ijd.b` |
| Look up a room | `GET /conference/v1/events/slug/{slug}` | `uuv` |
| Obtain signaling ticket | `POST /conference/v1/connect/wss` with `session_id` | `sfa`, `jr7`, `kr7` |
| Native link | `dion://event/<slug>?client_id=...` | `mg9` |
| Public link | `https://dion.vc/event/<slug>` | `bad`, `qow`, `i02`, `yow`, `hb7` |

The recovered QuickLink handler (`qcr` -> `gif` -> `hjd` -> `ijd`) invokes
creation before reading user state. The APK guest serializer writes
`event_id`, but that does not make the field mandatory on the server: a live
request with only a guest name returned access/refresh tokens. Earlier 401
responses to unauthenticated slug generation did not establish that an account
is required. Temporary creation with a guest bearer could not be confirmed
in this environment because those requests timed out. No token values were
saved in the report or exposed in diagnostics.

The room's returned slug is used for signaling and is distinct from the
anonymous guest's random display name. Guest bootstrap/signaling was also
compared with the public
[whitelist-bypass DION implementation](https://github.com/kulikov0/whitelist-bypass/tree/main/relay/dion).
The low-level connector also recognizes existing-room HTTPS/native links;
the client switch uses automatic creation instead.

The existing VPS tunnel protocols do not consume call URLs: they receive the
same encrypted packets from a TURN relay. No server protocol change is needed
for this credential-source approach if DION permits the relay path and the
VPS firewall accepts it. Server-generated client links currently encode VK
hashes/tokens only; carrying a DION flag through those formats would require
a separate sharing-schema/admin extension. A full SFU/video-based DION tunnel
would require implementations on both ends.

## Android Connector

The standalone client in [`android/`](android/README.md) provides a Material 3
interface for importing and connecting CSQTT clients. It shares the Go
protocol engine with the Apple app. GitHub Actions also builds an installable
signed Android APK and attaches it to the common pre-release. The signing identity is preserved across builds, so updates retain existing app data.

## ✨ Features

* **Custom Routing:** Route your traffic through specific TURN protocols and WG endpoints.
* **WireGuard & Amnezia WG Integration:**
  - Complete WireGuard protocol support with key management, routing, and DNS configuration
  - Full Amnezia WireGuard obfuscation support including jitter parameters (Jc, Jmin, Jmax), packet size obfuscation (S1-S4), and magic headers (H1-H4)
* **Advanced TURN Controls:** Optional UDP/TCP transport override and TURN host/port override for edge cases and alternate TURN endpoints.
* **Split-Tunnel Rules:** Choose whether matching traffic bypasses the VPN or whether only matching traffic goes through the VPN. Supports `example.com`, `*.example.com`, `1.2.3.4`, and `1.2.3.0/24`.
* **Multi-Threaded Proxy:** Default multi-connection mode is tuned for higher throughput, with per-profile control for stability.
* **1-Click Import:** Quickly import complex configurations via base64-encoded clipboard links (`vbridge://`).
* **Multi-Profile Management:** Create, edit, and seamlessly switch between multiple VPN configurations using a convenient dropdown picker.

## 📸 Screenshot

![Main Screen](screen.png)

## 🚀 Installation & Build

To build and run VBridge locally, you need a macOS environment with Xcode installed, as well as Go (for compiling the WireGuard/TURN bridge).

> ⚠️ **Important:** VBridge uses a Network Extension (VPN). Signing with a **free Apple ID** (via standard AltStore or Sideloadly) **will not work** because free accounts lack the required VPN entitlements. You must use a paid Apple Developer account ($99/year) or a third-party paid signing service.

1. **Clone the repository:**

   ```bash
   git clone https://github.com/nullcstring/turnbridge.git
   cd VBridge
   ```
2. **Build the Go Bridge:**
   Ensure you have Go installed (`brew install go`).

Modify the Go path in the script at script/build_wireguard_go_bridge.sh, according to your setup. Refer to [this Stack Overflow answer](https://stackoverflow.com/a/64212121) for guidance.

3. **Open the project in Xcode:**
   Open the Xcode project (or `.xcworkspace` if applicable) in Xcode.
4. **Configure Code Signing:**

* Select the `VBridge` project in the Project Navigator.
* Go to the **Signing & Capabilities** tab.
* Select your personal Apple Developer Team.
* Ensure you update the Bundle Identifier (for both the main app and the `network-extension` target) to match your team provisioning profile.

5. **Build and Run:**
   Select your target device (iPhone/iPad) and press `Cmd + R` to build and run the app.

## 📲 Install Pre-built IPA

If you don't have a Mac or Xcode, you can download the pre-built unsigned IPA from the [Releases](https://github.com/nullcstring/turnbridge/releases) page and sign it yourself.

### Signing & Installation

**Manual Installation Tools:**
If you already possess a paid Apple Developer certificate (or bought one from the services above), you can sign and install the IPA yourself using:

| Tool                                 | Requirement                                                                                                                |
| ------------------------------------ | -------------------------------------------------------------------------------------------------------------------------- |
| [KravaSign](https://www.kravasign.com/) | ⚠️ Without a developer certificate, price $10 https://github.com/nullcstring/turnbridge/issues/2#issuecomment-4129716584 |
| [GBox](https://gbox.run)                | Paid Certificate Needed                                                                                                    |
| [ESign](https://esign.yyyue.xyz)        | Paid Certificate Needed                                                                                                    |

## 🛠 Usage (Configuration Import)

VBridge uses a specific JSON structure encoded in Base64 for fast configuration imports for WireGuard / Amnezia WG.

### Configuration JSON Structure

```json
{
  "turn": "https://vk.com/call/join/...",
  "peer": "SERVER_IP:PORT",
  "listen": "127.0.0.1:9000",
  "n": 16,
  "turnHost": "",
  "turnPort": "",
  "udp": true,
  "wg": "[Interface]\nPrivateKey = ...\nAddress = 10.100.0.2/32\nDNS = 8.8.8.8\nMTU = 1280\n\n[Peer]\nPublicKey = ...\nAllowedIPs = 0.0.0.0/0\nEndpoint = 127.0.0.1:9000\nPersistentKeepalive = 25"
}
```

### Generate a Quick Import Link

You can use the included `quick_link.py` script to easily generate valid `vbridge://` clipboard links.

1. Open `quick_link.py` in your text editor and replace the placeholder values in the `config` dictionary with your actual server parameters and WireGuard keys.
2. Run the script from your terminal:

   ```bash
   python3 quick_link.py
   ```
3. Copy the generated `vbridge://...` link from the terminal output to your iOS clipboard.
4. Open VBridge, tap the `+` icon, select **Paste from Clipboard**, and tap **Connect**.

You can also import an Amnezia WireGuard `.conf` file through **Import from File**. During import, the original `Endpoint` is saved as `Peer Address (IP:Port)`, while the stored WireGuard config is rewritten to use `Endpoint = 127.0.0.1:9000`.

## CSQTT 2.5 deployment

In **Deploy → CSQTT 2.5**, enter the server host, SSH login/password and port,
tunnel password, web-panel login/password, IPv4 DNS and server architecture.
Default ports are **46000/UDP** for the tunnel and **46002/TCP** for the HTTPS
panel; both must differ from the SSH port. A non-root SSH account needs sudo.
The VPS must run Debian/Ubuntu with systemd and support `/dev/net/tun`.
The server binary is verified locally by ELF architecture, size and SHA-256,
and checked again on the VPS before stopping an installed server.

**Update With Preserve** retains the installed ports, credentials, DNS and
client database. It stops the database writer before copying the installation
to `/var/backups/vbridge-csqtt.*`; a failed startup restores that snapshot.
**Reinstall** removes the installation and its client database, then installs
using the current Deploy fields. Status reports the server version and HTTPS
health; logs include the systemd journal. The service is `vbridge-csqtt` and its
private state is under `/opt/vbridge-csqtt/config`.

**Management** lists clients, stream limits, active sessions, traffic and expiry.
Create or edit a client's name, peer/local ports, VK call hashes (or call URLs),
server-token mode and stream limit (server default or 3–100). A custom access
password is optional when creating a client. Management also supports access
enable/disable, deleting clients, disconnecting sessions, resetting traffic,
and extending validity. Owner access supports its permitted actions only.
Share and QR export encrypted CSQTT 2.5 links using the public server host.

Import encrypted `csqtt://` links through **Paste from Clipboard**, **Scan QR**,
**Import from File** (`.txt` / `.vbridge`), or by opening the link in VBridge.
The optional `#name` sets the profile name. Embedded call hashes replace the
selected calls; links without hashes copy the selected profile's calls.
A link's VK access token is retained in the app Keychain, never profile JSON.
Sharing a CSQTT profile generates the native encrypted 2.5 format and retains
its hashes or token. Plain CSQTT links and old VBridge CSQTT wrappers are
unsupported. Import saves a profile; it does not start a connection.

Run `sh script/test_csqtt_link_import.sh` on macOS to validate the importer
against Go-generated vectors. Set `GO_BIN` to also regenerate and compare them.

VK can reject anonymous joins with `960` / `9005` ("anonymous calls are
disabled"). Sign in through **Settings → VK Authorization**. Successful login
enables **Use VK account for connections**; Settings checks the saved session
when opened and shows its expiry. The displayed deadline is the browser
session cookie expiry, not a guarantee that VK cannot revoke it earlier.

Account mode uses the [upstream authenticated TURN recipe](https://github.com/anton48/vk-turn-proxy-ios/blob/0fddeef5b70044a0cf9bcd9fe093edfc4956d8c6/pkg/proxy/creds_vkcookie.go):
`web_token → calls.getSettings → messages.getCallToken → auth.anonymLogin`
with `auth_token`, then `joinConversationByLink` with `session_key` and no
`anonymToken`. It applies to CSQTT 2.5, SRTP and WDTT. Rejected sessions stop
account bootstrap without an anonymous fallback. TURN slots use distinct
relays because refreshing an account token does not create another relay quota;
if relays run out, add a different VK call or lower Connections.

The session is stored in the app Keychain. On the first iOS connection, VBridge
passes it in transient VPN start options. The extension saves its own protected
Keychain copy for subsequent system VPN starts, without requiring an App Group.
VPN preferences contain only an authorization identifier, never the cookie.
Expired or revoked sessions require signing in again. macOS passes the session
to the local privileged helper. Raw cookies and access tokens are excluded from
diagnostics.

CSQTT 2.5 also starts without an App Group: the app obtains TURN credentials
before starting the VPN and passes all relay addresses in the VPN preferences.
The extension waits 1.5 seconds for iOS network policy to settle, then leases
at most ten connections per credential/relay pair. Shared credential files are
optional. Startup failures include the failed stage and CSQTT error in the
system disconnect report, which the app can read without shared storage.

CSQTT token links also use their profile token from Keychain with `calls.start`
to obtain a call before TURN bootstrap. Missing/rejected tokens offer VK
login/OAuth recovery; the replacement updates only that profile. Network and
permission failures do not silently fall back to inherited calls. Run
`sh script/test_csqtt_authorization.sh` and the Go cookie recipe tests in the
GitHub build environment; live VK/device verification is still required.

Saving a finite validity period in Edit sets it from the current time, as the
server API specifies; **Extend** adds days to the existing expiry (or from now
for expired access). Creating a client removes expired entries on the server.
Admin API requests use HTTPS over SSH and release their web session afterwards.
The SSH account must allow TCP forwarding to the server loopback web port.
Saved changes with a server reload warning are reported without retrying them.

Bundled server binaries are extracted from the upstream
[CSQTT v2.5.0 release](https://github.com/amurcanov/csqtt/releases/tag/v2.5.0).
Refresh and verify them with `python3 script/fetch_csqtt_server_assets.py`.
The upstream server license is included in `TurnBridge/DeployAssets/csqtt-LICENSE`.

## Split Tunneling

VBridge includes an app-wide **Split-Tunneling** screen available from the main toolbar and from **Settings → Extended Features**.

Supported rules:

* Exact domains: `example.com`
* Wildcard domains: `*.example.com`
* Single IP addresses: `1.2.3.4`
* CIDR ranges: `1.2.3.0/24`

Available modes:

* **Open domains and IPs directly**: matching traffic bypasses the VPN tunnel.
* **Open domains and IPs through tunnel**: only matching traffic goes through the VPN tunnel.

Lists can be edited manually, imported from local `.txt` files or remote text URLs, and exported as `vbridge-split-data.txt`.
The settings screen can also refresh the domain, CIDR subnet, and optional individual-IP lists from
[`hxehex/russia-mobile-internet-whitelist`](https://github.com/hxehex/russia-mobile-internet-whitelist).
The individual-IP list is very large; prefer the CIDR list unless exact host routes are required.

## Widget and Shortcuts

**Settings → Trusted Wi-Fi → Flow connect** keeps the VPN session running on
trusted SSIDs and temporarily routes traffic directly instead of disconnecting.
When leaving trusted Wi-Fi, the tunnel routes and DNS are restored (unless manual
**Bypass VPN Tunnel** is enabled). Both **Enabled** and **Flow connect** must be on.
Changes apply when leaving the Trusted Wi-Fi settings screen. The packet tunnel
monitors network changes and checks the SSID periodically, including while the
app is in the background. SSID checks require **Access Wi-Fi Information** in the
app/extension provisioning profiles; an unavailable SSID never enables automatic
bypass. With Flow connect off, the original disconnect/reconnect rules apply.
With Flow connect, the Live Activity displays **Trusted WiFi** while a trusted
SSID is detected and returns to **Connected** outside it. Its **Bypass / VPN**
button can temporarily override automatic routing until the trusted-network state
changes. Routing changes notify the running app to refresh ActivityKit; iOS may
defer the display update while the app is fully suspended. Without Flow connect,
trusted Wi-Fi disconnects the VPN and ends the Live Activity as before.

**Settings → Routing → Bypass VPN Tunnel** sends traffic directly while keeping the
VPN session running. Turning it off restores the tunnel's routes and DNS, including
split-tunneling rules. The preference also applies to the next connection.

The Live Activity shows the profile, connection status, session timer, and relay
details. On iOS 17 or later, its **Bypass VPN Tunnel / Use VPN Tunnel** and
**Disconnect** buttons work without opening the app. Bypass state changes after
the tunnel extension confirms the routing change. If the app stops refreshing the
activity, it keeps the last reported connection count, dims the status, shows
**Last update** separately, and hides the session timer until refreshed.
The compact **Reconnect** button opens VBridge and restarts the selected profile.

VBridge includes two widget sizes:

* **Small widget:** VPN state, connection count, relay IP, and tap-to-toggle behavior.
* **Medium widget:** everything from the small widget plus live ping dots for `Cloudflare`, `Google`, and `Yandex`. Ping values refresh about every 30 seconds while connected.

The app also exposes Shortcuts actions so you can connect, disconnect, or toggle the VPN from the Shortcuts app or Control Center shortcuts.

## macOS network ownership

The physical default stays intact, and only the helper's two IPv4 /1 routes
capture traffic. WireGuard transports wait for a successful end-to-end
handshake first; CSQTT waits for its authenticated configuration/bootstrap.

Every resolved TURN/VK/captcha destination is pinned before dialing, including
new relays after a network change. Incoming SSH sessions and physical DNS
servers are preserved. The helper has its own Go DNS resolver, so an existing
local DNS forwarder cannot create a bootstrap dependency on the VPN. System
DNS settings and IPv6 routes remain unchanged; this does not add DNS/IPv6 leak
prevention. IPv4 physical gateways are supported; a default through another
VPN or without an IPv4 gateway is refused rather than rewritten.

Installer scripts do not sweep utun interfaces or reconstruct default routes.
The helper atomically journals owned changes before mutation, serializes
sessions with a process lock, and checks route ownership before cleanup.
Failed undo records remain for retry. Crash recovery never deletes routes by
an old utun number that another VPN may have reused. The uninstaller uses the
current helper's cleanup mode and keeps state if cleanup fails. Older helpers
without that interface require an update before their recorded state can be
cleaned safely.

The release workflow builds and publishes packages sequentially: IPA first,
then DMG, then signed APK, all in the same non-draft pre-release. Each stage
starts only after the previous platform has built and published successfully.
Uploads verify the release state and the presence of the uploaded file;
optional Actions artifact backups do not block release publication.
Additional CSQTT/network checks are available through the scripts under
`script/` and Go tests under `pkg/netguard`; they do not add release jobs.
The final real-server, sleep/handover and concurrent-VPN checks still require
a device/VPS; automated mocks do not establish live-network stability.
Implementation/source comparison: `pkg/netguard/UPSTREAM.md` under
`wireguard-apple/Sources/WireGuardKitGo`. iOS continues to use Network Extension.

## Support VBridge

**Crypto:**

* **TON:** UQCwaqdfd_mAjc1GYvgYOI7CDDNXgOlTiZvRFI2SvjvfY8Tm

## License

VBridge is released under the [GNU General Public License v3.0](LICENSE).

Copyright (C) 2026 prodject

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
GNU General Public License for more details.

---

## Acknowledgements

This project was made possible thanks to the work of the open-source community. It includes code and concepts from the following excellent repositories:

* [turnbridge](https://github.com/nullcstring/turnbridge) — Original iOS client base and design direction.
* [WireGuard-Apple](https://github.com/ut360e/wireguard-apple) — Licensed under MIT / GPL.
* [Wireguardkit](https://github.com/Shahzainali/Wireguardkit) — Licensed under MIT / GPL.
* [vk-turn-proxy](https://github.com/cacggghp/vk-turn-proxy) — Licensed under the GNU GPL.
* [vk-turn-proxy-ios](https://github.com/anton48/vk-turn-proxy-ios) — Licensed under MIT; source for the DTLS+WG phased startup, SRTP-WRAP, and SRTP-WRAP-A / WDTT transport runtime integration.
* [Amneziawg-Apple](https://github.com/amnezia-vpn/amneziawg-apple.git) — Licensed under MIT.
* [WINGSV](https://github.com/WINGS-N/WINGSV) — Licensed under the GNU GPL.
* [proxy-turn-vk-android](https://github.com/amurcanov/proxy-turn-vk-android) — Licensed under the GPL-3.0.
* [proxy-turn-vk-android-server-fix](https://github.com/michaillepichow/proxy-turn-vk-android-server-fix) — Licensed under the GPL-3.0.
* [WDTT-Plus](https://github.com/Ivan4537/WDTT-Plus) — Source reference for the migrated WDTT server-management model, admin flows, and client transfer/share compatibility.
