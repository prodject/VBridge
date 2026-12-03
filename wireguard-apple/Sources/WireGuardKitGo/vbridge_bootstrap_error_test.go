package main

import (
	"github.com/amnezia-vpn/amneziawg-apple/pkg/proxy"
	"strings"
	"testing"
)

func TestBootstrapBridgeReportsLegacyProxyFailure(t *testing.T) {
	p := proxy.NewProxy(proxy.Config{UseSrtp: true, PeerAddr: "invalid:::port"})
	defer p.Stop()
	if err := p.Start(); err == nil {
		t.Fatal("malformed peer accepted")
	}
	const handle int32 = 2147483000
	tunnelsMu.Lock()
	tunnels[handle] = &tunnelEntry{proxy: p}
	tunnelsMu.Unlock()
	defer func() { tunnelsMu.Lock(); delete(tunnels, handle); tunnelsMu.Unlock() }()
	if message := bootstrapErrorText(handle); !strings.Contains(message, "resolve peer") {
		t.Fatalf("legacy SRTP error missing from bridge: %s", message)
	}
}
