package mobile

import "github.com/amnezia-vpn/amneziawg-apple/pkg/serverprobe"

// ProbeServers measures host ICMP RTT without connecting or sending credentials.
// All work finishes within four seconds; lack of ICMP response is inconclusive.
func ProbeServers(targetsJSON string) (string, error) {
	return serverprobe.MeasureJSON(targetsJSON)
}
