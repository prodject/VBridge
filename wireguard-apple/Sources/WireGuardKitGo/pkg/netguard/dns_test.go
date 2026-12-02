package netguard

import "testing"

func TestPhysicalResolverCanBypassALocalDNSForwarder(t *testing.T) {
	servers := PhysicalDNS("nameserver 127.0.0.1\nnameserver ::1\n", "{192.0.2.53, 192.0.2.54}")
	if len(servers) != 2 || servers[0] != "192.0.2.53" {
		t.Fatalf("network DNS: %v", servers)
	}
	servers = PhysicalDNS("nameserver 9.9.9.9\n", "192.0.2.53")
	if len(servers) != 1 || servers[0] != "9.9.9.9" {
		t.Fatalf("custom external resolver changed: %v", servers)
	}
	if servers = PhysicalDNS("nameserver ::1\n", ""); len(servers) != 0 {
		t.Fatal("guessed an external DNS server")
	}
}
