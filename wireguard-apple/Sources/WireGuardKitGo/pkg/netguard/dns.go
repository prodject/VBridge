package netguard

import (
	"net"
	"strings"
)

// PhysicalDNS keeps the console's bootstrap resolver separate from system
// DNS. When resolv.conf points at a local forwarding app, use DHCP's servers
// for the helper alone; that app's upstream could otherwise depend on us.
func PhysicalDNS(resolv, dhcp string) []string {
	var servers []string
	seen := map[string]bool{}
	appendIP := func(value string) {
		if strings.Contains(value, ":") {
			value, _, _ = strings.Cut(value, "%")
		}
		ip := net.ParseIP(value)
		if ip == nil || ip.IsLoopback() || ip.IsLinkLocalUnicast() || ip.IsUnspecified() {
			return
		}
		value = ip.String()
		if !seen[value] {
			seen[value] = true
			servers = append(servers, value)
		}
	}
	for _, line := range strings.Split(resolv, "\n") {
		fields := strings.Fields(line)
		if len(fields) > 1 && fields[0] == "nameserver" {
			appendIP(fields[1])
		}
	}
	if len(servers) == 0 {
		for _, value := range strings.FieldsFunc(dhcp, func(r rune) bool {
			return r == '{' || r == '}' || r == ',' || r == ' ' || r == '\t' || r == '\r' || r == '\n'
		}) {
			appendIP(value)
		}
	}
	return servers
}
