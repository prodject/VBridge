package netguard

import (
	"net"
	"strings"
)

// SSHPeers follows the console's macOS netstat parser. Preserve incoming
// administrative sessions before enabling full traffic capture.
func SSHPeers(output string) []string {
	var peers []string
	seen := map[string]bool{}
	for _, line := range strings.Split(output, "\n") {
		fields := strings.Fields(line)
		if len(fields) < 6 || !strings.HasPrefix(fields[0], "tcp") || fields[5] != "ESTABLISHED" {
			continue
		}
		local, remote := fields[3], fields[4]
		split := strings.LastIndex(local, ".")
		end := strings.LastIndex(remote, ".")
		if split < 0 || end < 0 || local[split+1:] != "22" {
			continue
		}
		ip := net.ParseIP(strings.Trim(remote[:end], "[]"))
		if ip == nil || ip.IsLoopback() || ip.IsUnspecified() {
			continue
		}
		value := ip.String()
		if !seen[value] {
			peers = append(peers, value)
			seen[value] = true
		}
	}
	return peers
}
