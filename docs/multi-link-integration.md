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

There are no published subscriptions or tokens yet. Deleting a draft is local,
not subscription revocation. A duration becomes an absolute expiry on publication.
Blocking SSH calls have bounded timeouts; cancelling the editor discards their
results but does not immediately interrupt an already running C-bridge request.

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
  discovery script. Future subscription operations must reuse this common layer.
- `ServerClientCatalog.swift` describes fetched client rows and partial refresh
  behavior separately from the subscription wire format. A persisted draft holds
  only nonsecret client references; publication must fetch current configurations
  again, validate selections and check the remote assignment registry.
- Future client support belongs in a separate subscription model/parser and sync
  layer. Android needs client operations only, not admin drafts or SSH access.
  Keep the version-1 JSON contract and compatibility vectors shared across Go,
  Swift and Android; do not use the draft persistence format as the wire format.
- Add optional subscription/entry identifiers to profiles only when implementing
  sync. Do not overload profile UUIDs, names or draft IDs with remote identity.
- Keep SSH credentials and subscription capability URLs out of this draft model.
  Use the platform's secure storage when those features are introduced.

## Next steps

### Existing compatible server installations

Server management must discover compatible subscription services already installed
by another client, not only subscriptions created locally by VBridge. Through
authenticated SSH, detect the running service, its configured store, port and
legacy subscription files. Read the remote catalog as the source of truth and
offer listing, editing, copying/sharing and revocation for existing subscriptions.
Never expose the administrative catalog or mutation operations on the public
subscription HTTP endpoint.

Updates must preserve the original token, URL, unrelated entries and unknown
fields. Protect read-modify-write with a remote lock and conflict detection, and
read back the committed result before reporting success. Revocation must also
account for legacy files so they cannot resurrect a deleted store entry. Include
existing remote client assignments in the duplicate-use check.

Do not silently replace an existing service or move its store: management must
work in place. A later explicit migration to `vbridge-sub` must preserve existing
URLs, tokens and subscription data, with a backup and rollback. Product UI and
new deployment names use VBridge branding; compatibility detection stays inside
the common Go administration layer used by iOS and macOS. This is a requirement
for the server-management stage, not functionality implemented by the draft UI.

1. `vbridge-sub` service and common Go subscription admin operations, including
   existing compatible installations and remote client-assignment checks.
2. Actual publication in the draft editor; expose copy/share/revoke only after a
   confirmed remote result. Keep the token and URL stable on edits.
3. Shared subscription import/sync and platform-specific secure persistence for
   iOS/macOS/Android, then availability measurements and selection UI.

## Verification

- `sh script/test_server_catalog.sh`: migration failure/retry, isolated VPS data,
  secure-write failures, legacy drafts, client ownership and partial refresh.
  Uses an injected memory vault and never accesses the real Keychain.
- `python3 -m unittest discover -s script/tests -p test_server_catalog_probe.py -v`:
  read-only discovery fixtures and independent protocol errors.
- From `wireguard-apple/Sources/WireGuardKitGo`:
  `go test -race . -run 'TestServerCatalog|TestCSQTT' -count=1`.
- Device acceptance still requires adding a VPS, switching records in Deploy,
  loading real SRTP/CSQTT clients, retrying an unavailable server and verifying
  that selected clients remain intact. Full iOS build runs in Xcode/CI.
