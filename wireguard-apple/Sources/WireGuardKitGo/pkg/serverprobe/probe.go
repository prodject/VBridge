// Package serverprobe measures host reachability without starting a VPN or
// sending client credentials. An unanswered echo is not proof of service failure.
package serverprobe

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"net"
	"strings"
	"sync"
	"time"

	"golang.org/x/net/icmp"
	"golang.org/x/net/ipv4"
	"golang.org/x/net/ipv6"
)

type Target struct {
	ID   string `json:"id"`
	Host string `json:"host"`
}
type Sample struct {
	ID        string `json:"id"`
	LatencyMS *int64 `json:"latencyMs,omitempty"`
	Status    string `json:"status"`
}
type Result struct {
	Samples []Sample `json:"samples"`
}

// MeasureJSON is shared by the Apple C bridge and Android gomobile API.
func MeasureJSON(raw string) (string, error) {
	if len(raw) > 256*1024 {
		return "", errors.New("Too many multi-link servers")
	}
	var targets []Target
	if json.Unmarshal([]byte(raw), &targets) != nil || len(targets) > 512 {
		return "", errors.New("Invalid multi-link server list")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
	defer cancel()
	data, err := json.Marshal(measure(ctx, targets, echoHost))
	return string(data), err
}

type probeFunc func(context.Context, string) (int64, string)

// Deduplicate hosts, keep input order, and bound both parallelism and total time.
func measure(ctx context.Context, targets []Target, probe probeFunc) Result {
	result := Result{Samples: make([]Sample, len(targets))}
	groups := map[string][]int{}
	var hosts []string
	for i, target := range targets {
		result.Samples[i] = Sample{ID: target.ID, Status: "not_checked"}
		host := strings.Trim(strings.TrimSpace(target.Host), "[]")
		if !validHost(host) {
			result.Samples[i].Status = "unavailable"
			continue
		}
		host = strings.ToLower(host)
		if _, ok := groups[host]; !ok {
			hosts = append(hosts, host)
		}
		groups[host] = append(groups[host], i)
	}
	var wg sync.WaitGroup
	jobs := make(chan string)
	for range 6 {
		wg.Go(func() {
			for host := range jobs {
				if ctx.Err() != nil {
					continue
				}
				ms, status := probe(ctx, host)
				for _, i := range groups[host] {
					result.Samples[i].Status = status
					if status == "ok" && ms >= 0 {
						value := max(ms, 1)
						result.Samples[i].LatencyMS = &value
					}
				}
			}
		})
	}
send:
	for _, host := range hosts {
		select {
		case jobs <- host:
		case <-ctx.Done():
			break send
		}
	}
	close(jobs)
	wg.Wait()
	return result
}

func validHost(host string) bool {
	if host == "" || len(host) > 253 {
		return false
	}
	if net.ParseIP(host) != nil {
		return true
	}
	for _, c := range host {
		if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '.' || c == '-') {
			return false
		}
	}
	return true
}

func echoHost(ctx context.Context, host string) (int64, string) {
	ctx, cancel := context.WithTimeout(ctx, 1200*time.Millisecond)
	defer cancel()
	ips, err := net.DefaultResolver.LookupIPAddr(ctx, host)
	if err != nil || len(ips) == 0 {
		return 0, "no_reply"
	}
	// Probe one address of each family so an unreachable first DNS answer does
	// not hide a reachable IPv6/IPv4 route. The lower RTT wins.
	var candidates []net.IP
	seen := map[bool]bool{}
	for _, address := range ips {
		v4 := address.IP.To4() != nil
		if !seen[v4] {
			candidates = append(candidates, address.IP)
			seen[v4] = true
		}
	}
	type reply struct {
		ms     int64
		status string
	}
	replies := make(chan reply, len(candidates))
	for _, ip := range candidates {
		go func(ip net.IP) { ms, status := echoIP(ctx, ip); replies <- reply{ms, status} }(ip)
	}
	best, status := int64(-1), "unavailable"
	for range candidates {
		r := <-replies
		if r.status == "ok" && (best < 0 || r.ms < best) {
			best = r.ms
			status = "ok"
		}
		if r.status == "no_reply" && best < 0 {
			status = "no_reply"
		}
	}
	return best, status
}

func echoIP(ctx context.Context, ip net.IP) (int64, string) {
	network, local, protocol := "udp4", "0.0.0.0", 1
	var requestType icmp.Type = ipv4.ICMPTypeEcho
	var replyType icmp.Type = ipv4.ICMPTypeEchoReply
	if ip.To4() == nil {
		network, local, protocol = "udp6", "::", 58
		requestType, replyType = ipv6.ICMPTypeEchoRequest, ipv6.ICMPTypeEchoReply
	}
	conn, err := icmp.ListenPacket(network, local) // Unprivileged datagram ICMP; no raw socket/root fallback.
	if err != nil {
		return 0, "unavailable"
	}
	defer conn.Close()
	stop := context.AfterFunc(ctx, func() { _ = conn.Close() })
	defer stop()
	deadline, _ := ctx.Deadline()
	_ = conn.SetDeadline(deadline)
	payload := make([]byte, 24)
	if _, err = rand.Read(payload); err != nil {
		return 0, "unavailable"
	}
	packet, err := (&icmp.Message{Type: requestType, Body: &icmp.Echo{ID: 1, Seq: 1, Data: payload}}).Marshal(nil)
	if err != nil {
		return 0, "unavailable"
	}
	start := time.Now()
	if _, err = conn.WriteTo(packet, &net.UDPAddr{IP: ip}); err != nil {
		return 0, "no_reply"
	}
	buffer := make([]byte, 1500)
	for {
		n, peer, err := conn.ReadFrom(buffer)
		if err != nil {
			return 0, "no_reply"
		}
		message, err := icmp.ParseMessage(protocol, buffer[:n])
		if err != nil || message.Type != replyType {
			continue
		}
		echo, ok := message.Body.(*icmp.Echo)
		if !ok || echo.Seq != 1 || !bytes.Equal(echo.Data, payload) {
			continue
		}
		var source net.IP
		switch p := peer.(type) {
		case *net.UDPAddr:
			source = p.IP
		case *net.IPAddr:
			source = p.IP
		}
		if !ip.Equal(source) {
			continue
		}
		return max(time.Since(start).Milliseconds(), 1), "ok"
	}
}
