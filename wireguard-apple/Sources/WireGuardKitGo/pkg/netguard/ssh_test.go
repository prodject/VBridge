package netguard

import "testing"

func TestPreserveIncomingSSHSessions(t *testing.T) {
	peers := SSHPeers("tcp4 0 0 192.0.2.5.22 203.0.113.9.51234 ESTABLISHED\ntcp4 0 0 192.0.2.5.51234 203.0.113.10.22 ESTABLISHED\ntcp6 0 0 2001:db8::5.22 2001:db8::9.51234 ESTABLISHED\ntcp4 0 0 192.0.2.5.22 203.0.113.9.51235 ESTABLISHED")
	if len(peers) != 2 || peers[0] != "203.0.113.9" || peers[1] != "2001:db8::9" {
		t.Fatalf("SSH peers: %v", peers)
	}
}
