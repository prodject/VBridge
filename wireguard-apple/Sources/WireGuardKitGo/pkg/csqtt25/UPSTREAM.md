# CSQTT 2.5 engine

Imported from https://github.com/anton48/vk-turn-proxy-ios/tree/0fddeef5b70044a0cf9bcd9fe093edfc4956d8c6/pkg/csqtt25
(commit `0fddeef5b70044a0cf9bcd9fe093edfc4956d8c6`).

The runtime sources are unmodified. Licensed under GPL-3.0; see LICENSE.
Local test adjustment: wire_test.go bounds an observed gap by the complete
measured lifetime, since a gap may start before the current sampling window
(as documented and tested by wireClock.take). The upstream per-window bound
was intermittent under scheduler load.
The upstream package describes its independent protocol implementation in keys.go.
VBridge integration and TURN allocation ownership live in vbridge_csqtt*.go.
