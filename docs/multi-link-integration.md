# Multi-Link integration boundaries

## Current stage: VPS catalog and client selection

The server icon in the iOS home toolbar opens a menu with Management and
Multi-Link. Management opens a sheet listing saved VPS
records (add, rename, remove) and opens the existing Deploy controls for a selected
server, including client/backup/outbound screens. Each record has a stable UUID
and its own complete Deploy workspace. Automatic server-update prompts still open
Deploy directly for the active record.

`ServerCatalogRepository` migrates the existing `deploy.*` workspace into one
atomic Keychain item with the catalog, including SSH, panel and server secrets.
Legacy preferences are removed only after a successful secure save. Failed reads
or writes do not reset the catalog or remove legacy settings. Server imports and
update checks use the same catalog; secrets are not mirrored back to preferences.

Multi-Link supports local drafts with name, duration, publication-server ID and
selected client references. Loading clients uses up to three concurrent VPS
requests. Each server and protocol reports failures independently and preserves
previously loaded rows on failure. Selected references survive reloads and missing
servers. Fetched connection links stay in memory and are never stored in draft
preferences. The duplicate-assignment check currently covers local drafts only.

The shared Go `catalog` admin action is read-only. Over SSH it reads SRTP clients
and the actual service port; CSQTT configuration/credentials are read on the VPS,
and `/api/clients` is accessed through an authenticated SSH tunnel to loopback.
The existing CSQTT session login/logout lifecycle is reused. No client creation,
service installation, restart or remote subscription mutation occurs on loading.
The VPS needs Python 3 and root/sudo access, as with the existing admin tools.

## Subscription hosting and existing remote links

Multi-Link → Published Multi-Links lists the actual subscriptions on a selected
VPS, including compatible existing services. No local publication history is
required. The app can install/update `vbridge-sub`, publish a draft, copy/share a
confirmed URL, edit name/expiry/enabled clients, replace clients from a saved draft
and revoke a link. Replacements retain the URL, name and expiry. Unsupported
payloads cannot be silently rewritten. The public API never exposes admin lists
or write operations; all administration goes through authenticated SSH.

New installations use `/opt/vbridge-sub/server.py`,
`/opt/vbridge-sub/subscriptions.json` and `vbridge-sub.service`, on TCP 18080 by
default. The VPS needs Linux/systemd, Python 3.8+ and root/sudo access. The chosen TCP
port must be reachable by recipients. No existing VPN service or firewall policy
is replaced. The installer checks port conflicts, service state and `/health`;
failed updates restore previous code/unit files. A failed fresh install retains a
private layout marker and data so the next explicit update can repair it.

Existing compatible units are detected through systemd and their Python
configuration without executing the installed script. Their script, unit, data
location and port remain unchanged. VBridge operates on that store in place and
also recognizes legacy static subscription files. Unknown layouts or invalid
stores stop with an error; they are never reset or automatically replaced.

The HTTP contract is version 1: `/sub/<token>` and `/<token>.json`, JSON by default,
`?format=json` and `?format=base64`, `/health`, ETag/304, 400 for invalid formats,
404 for unknown/revoked tokens, and 410 for expiry. Disabled entries are filtered
on every request. Successful responses use `public, max-age=120`. New tokens use
128 bits of secure randomness; the full URL is a secret containing access to
client configurations. The VBridge service logs a token prefix and redacts full
tokens. URLs, remote payloads and inventories are kept in memory, not draft
preferences. The public HTTP service has bounded connections and read timeouts.

Writes preserve unrelated subscriptions and unknown payload/client fields, save
private backups under `.vbridge-backups`, use atomic replace/fsync and re-read the
result. Expected revisions prevent stale edits; revocation leaves a tombstone and
removes the legacy file, preventing fallback resurrection. Administration uses a
VPS-wide lock across recognized stores and a per-store lock. An unknown save
outcome or edit conflict blocks further UI changes until a successful reload.
Mutations are not retried automatically.

Client reservations are enforced across recognized stores on the target VPS.
Publication also preflights subscriptions on all saved VPS and re-fetches every
selected client configuration. An unavailable VPS/client blocks publication
instead of publishing stale or partial data. This preflight is not a distributed
transaction: concurrent publications on independent VPS require a shared global
assignment registry for strict global exclusivity. An older external editor may
not honor VBridge locks; coordinate simultaneous edits and reload on conflicts.

Blocking SSH calls have bounded timeouts. Leaving a screen does not immediately
interrupt an already running remote mutation; reload the remote catalog to
reconcile its outcome.

## Client import and synchronization (iOS)

Paste or scan any HTTP(S) subscription URL, import a text file containing it,
or use Add Configuration → Multi-Link URL. Imported
servers appear as a group in the existing profile picker, with a Multi-Link icon.
The client management page shows the URL, server list/count, expiry, server update
and last successful sync, with manual refresh and local subscription removal.
The home-screen Multilink control adds server selection and automatic ranking,
as described below; subscription management remains available separately.

The shared Go `pkg/subscription` validates version 1, JSON/base64, entry identities,
protocols, endpoint overrides and disabled entries, and bounds response sizes and
redirects. Downloads use a 20-second timeout, revalidate with ETags and carry no
capability-bearing referrer through redirects. HTTPS certificates are verified;
HTTPS-to-HTTP redirects are refused. HTTP compatibility uses the Go transport,
without weakening Apple's App Transport Security policy globally. Errors omit
URLs, tokens and response bodies. Both `/sub/<token>` and legacy/static `.json`
URLs use the same path; arbitrary HTTP(S) paths and query parameters also work.

Every entry is mapped using the existing native link parser before committing.
DION is authoritative, CSQTT hashes never become VK calls, an entry's `peer`
overrides the embedded endpoint, and the WireGuardKit parser checks SRTP config
structure. Optional `subId`/`subEntryId` fields preserve profile UUIDs on refresh.
Manual and other subscriptions' profiles are untouched. Successful empty lists
remove only that subscription's profiles. Download, schema, entry, 404/410 and
storage failures preserve the previous complete state. A 304 updates only sync
metadata; an incomplete local cache must first receive a full response.

`ProfileLibraryRepository` atomically stores profiles, subscription metadata and
capability URLs, selection, and CSQTT link tokens in one device-local Keychain
item. Existing profile preferences migrate only after a successful secure write;
failed/corrupt reads cannot reset the library. Only the nonsecret selected UUID
is mirrored to defaults for existing routing helpers. Subscription tokens require
no sidecar writes/rollback; the token reader supports the atomic library and old
standalone token items. Single-profile sharing/import detaches subscription
ownership rather than copying the source device's group.

The launch refresh runs asynchronously once per controller lifetime, leaves
cached profiles usable, and reports failures only in the management page. It
does not reconnect the VPN. Manual refresh uses the same transaction plan. A
late refresh cannot resurrect a subscription removed while downloading.

macOS uses the shared secure repository, transaction planner and fetch bridge
in its native Multi-Link page. Its Servers page includes VPS management,
deployment, client management and subscription publishing/editing/revocation.
Android uses `FetchSubscription` and `ImportSubscription` in its Go mobile API
and a native Material 3 Multi-Link page with encrypted atomic persistence,
refresh, removal and grouped profiles. Both clients preserve cached profiles
when a refresh fails and never restart an active tunnel automatically.

## Server list and automatic selection (iOS, macOS, Android)

The connection screen shows an additional **Multilink** control only when the
selected profile belongs to a subscription. Its native popover/dropdown contains
Auto-select, the subscription's server names (including publisher-supplied flags),
protocol badges and measured latency, plus a refresh action. Ordinary profiles
keep their existing connection interface. Subscription import, synchronization,
management and direct profile selection remain available.

`pkg/serverprobe` sends unprivileged ICMP echo requests to profile hosts without
opening tunnels or transmitting credentials. DNS and IPv4/IPv6 probing have a
bounded deadline, at most six hosts run concurrently, repeated hosts are measured
once, and the complete request finishes within four seconds. Results distinguish
an unanswered ping, unavailable ICMP and hosts not reached within the time budget;
no fabricated latency is assigned. A ping measures host RTT, not authenticated
SRTP/CSQTT service health or performance through TURN.

Auto-select is remembered per subscription and resolves a destination before
bootstrap. Only responding members of that same subscription are ranked; lowest
RTT wins, ties retain the current server. If no host answers (ICMP may be blocked),
the client attempts its current server. Manual server selection turns Auto-select
off for that group. Apple clients reuse measurements for up to 30 seconds; opening
the menu revalidates the profile/host list and explicit refresh forces a new probe.
Android performs a fresh measurement on connection, including notification
reconnects. Changing/removing profiles while a probe is running cannot select
another subscription or recreate deleted data. Cancellation prevents bootstrap.

Changing destinations and refreshing pings are disabled while connecting or
connected. Auto-select never periodically switches a running tunnel. Existing
cached profiles remain usable when ICMP is unavailable. The shared C/gomobile
probe API allows both Apple clients and Android to use the same network behavior.

## Platform boundaries

- `TurnBridge/MultiLinkDraft.swift`: Foundation-only authoring model/repository.
  The macOS preparation script stages it alongside the other shared Swift models.
  The shared `MultiLinkServerPicker` uses platform-native SwiftUI presentation;
  iOS-specific administration views are not staged into the Mac application.
- `TurnBridge/ServerAdminView.swift`: iOS presentation and navigation only. It
  contains no SSH commands, protocol parsing or publication implementation.
- Client discovery lives in the common Go administration layer, exposed through
  the existing `VBridgeWGSRTPAdmin` bridge with action `catalog`. The macOS source
  preparation also stages the catalog models, Keychain repository, store, bridge
  and loader, without staging any iOS views. Its helper build includes the embedded
  discovery script. Subscription actions (`sub.list`, `sub.install`, `sub.publish`,
  `sub.patch`, `sub.delete`) use the same bridge. The Mac preparation script also
  stages the Foundation subscription models/bridge/store, and its helper build
  embeds the HTTP service and transient SSH administration script.
- `ServerClientCatalog.swift` describes fetched client rows and partial refresh
  behavior separately from the subscription wire format. A persisted draft holds
  only nonsecret client references. Publication fetches current configurations
  again, validates selections and checks known remote assignments.
- Client support uses a separate subscription model/parser and sync layer.
  Android needs client operations only, not admin drafts or SSH access.
  Keep the version-1 JSON contract and compatibility vectors shared across Go,
  Swift and Android; do not use the draft persistence format as the wire format.
- Profiles use optional subscription/entry identifiers for sync. Profile UUIDs,
  names and draft IDs are independent of remote identity.
- Keep SSH credentials and subscription capability URLs out of this draft model.
  Use the platform's secure storage when those features are introduced.

## Next steps

1. A shared cross-VPS assignment registry if global concurrent exclusivity is
   required across independent publishing hosts.

## Verification

- `sh script/test_server_catalog.sh`: migration failure/retry, isolated VPS data,
  secure-write failures, legacy drafts, client ownership and partial refresh.
  Uses an injected memory vault and never accesses the real Keychain.
- `python3 -m unittest discover -s script/tests -p test_server_catalog_probe.py -v`:
  read-only discovery fixtures and independent protocol errors.
- From `wireguard-apple/Sources/WireGuardKitGo`:
  `go test -race . -run 'TestServerCatalog|TestCSQTT|TestSubscription' -count=1`.
- `sh script/test_subscription_models.sh`: token generation, identity/expiry,
  explicit null expiry patches and preservation of unknown payload fields.
- `python3 -m unittest discover -s script/tests -p test_subscriptions.py -v`:
  HTTP formats/status/cache/logging/connection limits, compatible stores,
  unknown-field preservation, stale edits, concurrent writers, backups,
  revocation, install rollback/repair and unknown save outcomes.
- Device acceptance requires a full Xcode build, a fresh VPS installation and an
  existing compatible service: publish/import in the Windows client, edit in
  both directions, verify old URLs, restart the service, revoke legacy URLs,
  and verify public reachability. Local tests use temporary stores, mocked
  systemd calls and loopback HTTP; they do not prove live VPS interoperability.

Client checks added to CI:

- `go test -race ./pkg/subscription`: formats, fallback IDs, DION defaults,
  malformed/partial payloads, limits, HTTP errors/expiry/304, URL normalization,
  TLS trust and redirect referrer redaction.
- `sh script/test_client_subscriptions.sh`: real native link vectors, profile
  UUID/selection stability, storage migration/failure rollback, atomic token
  mapping, invalid/empty payloads, quiet errors, cache invalidation and deletion
  during a pending refresh. Uses injected vault/network/token cleanup only.
- Android `go test -race ./mobile`: shared import vectors, DION/hash handling,
  token retention, IPv6/peer priority and whole-response failure.

Live acceptance still needs an iPhone/Xcode build and a real compatible publisher,
including cold launch, cached 404/410/offline use and updates while a VPN is active.
