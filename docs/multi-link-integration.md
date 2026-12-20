# Multi-Link integration boundaries

## Current stage: iOS administration navigation

Settings → Server exposes Management (the existing DeployView, including all
existing client/backup/outbound screens) and Multi-Link. Automatic server-update
prompts still open Deploy directly. Deploy settings and credentials are unchanged.

Multi-Link supports local drafts: create, edit, persist and delete. There are no
published subscriptions, tokens, server selections or client assignments yet.
Deleting a draft is a local action, not subscription revocation. A draft lifetime
is a duration choice; it becomes an absolute expiry only on publication.

## Platform boundaries for subsequent stages

- `TurnBridge/MultiLinkDraft.swift`: Foundation-only authoring model/repository.
  The macOS preparation script stages it alongside the other shared Swift models.
  No iOS views are staged into the Mac application.
- `TurnBridge/ServerAdminView.swift`: iOS presentation and navigation only. It
  contains no SSH commands, protocol parsing or publication implementation.
- Future server operations belong in the common Go administration layer:
  catalog clients, list/publish/update/revoke subscriptions, service deployment.
  iOS and macOS should call the same operations through their platform adapters.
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

1. Server catalog with stable IDs and secure credentials; migrate existing Deploy
   settings without changing its controls or silently dropping stored settings.
2. `vbridge-sub` service and common Go admin operations, with atomic server writes.
3. Server/client selection and actual publication in the iOS draft editor; expose
   copy/share/revoke only after a confirmed remote result.
4. Shared subscription import/sync and platform-specific secure persistence for
   iOS/macOS/Android, then availability measurements and selection UI.
