# Multi-Link integration boundaries

## Current stage: VPS catalog and client selection

Settings → Server exposes Management and Multi-Link. Management lists saved VPS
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
reconcile its outcome. Client-side subscription import/sync is the next stage.

## Platform boundaries for subsequent stages

- `TurnBridge/MultiLinkDraft.swift`: Foundation-only authoring model/repository.
  The macOS preparation script stages it alongside the other shared Swift models.
  No iOS views are staged into the Mac application.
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
- Future client support belongs in a separate subscription model/parser and sync
  layer. Android needs client operations only, not admin drafts or SSH access.
  Keep the version-1 JSON contract and compatibility vectors shared across Go,
  Swift and Android; do not use the draft persistence format as the wire format.
- Add optional subscription/entry identifiers to profiles only when implementing
  sync. Do not overload profile UUIDs, names or draft IDs with remote identity.
- Keep SSH credentials and subscription capability URLs out of this draft model.
  Use the platform's secure storage when those features are introduced.

## Next steps

1. Client-side subscription import/sync with functional compatibility vectors for
   iOS/macOS/Android; keep existing profiles on failed/expired/revoked downloads.
2. Availability measurements and automatic selection before connecting.
3. A shared cross-VPS assignment registry if global concurrent exclusivity is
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
