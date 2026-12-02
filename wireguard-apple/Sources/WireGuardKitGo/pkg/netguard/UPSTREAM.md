Networking comparison: `anton48/vk-turn-proxy-ios`, commit
`0fddeef5b70044a0cf9bcd9fe093edfc4956d8c6` (remote HEAD verified 2026-12-02).

The console at `tools/vk-turn-proxy-console` currently runs **SRTP + WireGuard**,
not the CSQTT 2.5 raw-IP engine. The shared networking principles are:

- retain the physical default, add only two IPv4 /1 routes;
- pin every resolved proxy destination before dial;
- preserve incoming SSH and the network's DNS reachability;
- journal undo before mutation and recover after a crash;
- wait for the real WireGuard handshake before capturing system traffic;
- restore pins before notifying the runtime of a new network;
- detect sleep using wall time, not the clock that pauses during sleep.

Relevant source: `cmds.go`, `state.go`, `pins.go`, `main.go` (run, attach,
waitHandshake, activate, shutdown), `sshpeers.go`, `netmon.go`, `paths.go`.
`pkg/proxy/dialhook.go` is copied from that commit with exported wrappers for
the CSQTT adapter. Its upstream repository license is GPL-3.0; see the root
LICENSE. The console networking files themselves carry SPDX MIT headers.
`netguard` is a VBridge implementation of the ownership/journaling policy,
with injected OS commands and failure tests, not a second protocol engine.

VBridge deliberately keeps existing system DNS settings and IPv6 routing.
Unlike the console, it does not persistently edit every network service with
`networksetup`. This is not a DNS/IPv6 leak-prevention implementation.
It currently requires an IPv4 physical default gateway; a default through
another VPN or a point-to-point route without an IPv4 gateway is refused.
Existing /1 routes are not replaced. A crashed utun's number may have been
reused, so recovery never deletes persisted utun routes; macOS removes the
original routes when their TUN descriptor closes. Only matching recorded
physical /32 routes are eligible for crash cleanup. Failed cleanup remains
journaled. State files are atomically replaced, mode 0600, under an exclusive
helper process lock. Successful cleanup removes /1 capture before /32 pins.
