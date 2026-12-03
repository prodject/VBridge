# DION protocol research

Internal engineering notes retained from the initial protocol investigation.
These historical findings describe that investigation, not the current account-based authorization flow.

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
