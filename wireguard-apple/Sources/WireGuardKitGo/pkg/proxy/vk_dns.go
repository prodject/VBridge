package proxy

import (
	"context"
	"fmt"
	"net"
	"time"

	fhttp "github.com/bogdanfinn/fhttp"
	tlsclient "github.com/bogdanfinn/tls-client"
	xproxy "golang.org/x/net/proxy"
)

// Match qWDTT's bounded system-DNS policy without changing TLS SNI or Host.
// Every physical socket still uses the VPN helper's route/protection hook.
type vkFallbackDialer struct {
	timeout time.Duration
	local   *net.TCPAddr
}

func vkDNSDialerFactory(_ string, timeout time.Duration, local *net.TCPAddr, _ fhttp.Header, _ tlsclient.Logger) (xproxy.ContextDialer, error) {
	return &vkFallbackDialer{timeout: timeout, local: local}, nil
}

func (d *vkFallbackDialer) Dial(network, address string) (net.Conn, error) {
	ctx, cancel := context.WithTimeout(context.Background(), d.timeout)
	defer cancel()
	return d.DialContext(ctx, network, address)
}

func (d *vkFallbackDialer) DialContext(ctx context.Context, network, address string) (net.Conn, error) {
	host, port, err := net.SplitHostPort(address)
	if err != nil {
		return nil, err
	}
	dial := &net.Dialer{Timeout: d.timeout, KeepAlive: 30 * time.Second, Control: dialControl}
	if d.local != nil {
		dial.LocalAddr = d.local
	}
	if net.ParseIP(host) != nil {
		return dial.DialContext(ctx, network, address)
	}
	ips, err := lookupVKWithFallback(ctx, host, 3*time.Second, net.DefaultResolver.LookupIPAddr, lookupVKDirectDNS)
	if err != nil {
		return nil, err
	}
	var last error
	for _, ip := range ips {
		attempt, cancel := context.WithTimeout(ctx, 5*time.Second)
		conn, e := dial.DialContext(attempt, network, net.JoinHostPort(ip.String(), port))
		cancel()
		if e == nil {
			return conn, nil
		}
		last = e
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
	}
	return nil, fmt.Errorf("VK connection failed after DNS lookup: %w", last)
}

type vkLookup func(context.Context, string) ([]net.IPAddr, error)

func lookupVKWithFallback(ctx context.Context, host string, systemWait time.Duration, system, direct vkLookup) ([]net.IPAddr, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	systemCtx, cancel := context.WithTimeout(ctx, systemWait)
	defer cancel()
	type result struct {
		ips []net.IPAddr
		err error
	}
	ready := make(chan result, 1)
	go func() { ips, err := system(systemCtx, host); ready <- result{ips, err} }()
	select {
	case <-ctx.Done():
		return nil, ctx.Err()
	case r := <-ready:
		if r.err == nil && len(r.ips) > 0 {
			return r.ips, nil
		}
	case <-systemCtx.Done():
	}
	if ctx.Err() != nil {
		return nil, ctx.Err()
	}
	return direct(ctx, host)
}

func lookupVKDirectDNS(ctx context.Context, host string) ([]net.IPAddr, error) {
	for _, server := range []string{"77.88.8.8:53", "77.88.8.1:53", "1.1.1.1:53", "8.8.8.8:53"} {
		attempt, cancel := context.WithTimeout(ctx, 2*time.Second)
		resolver := &net.Resolver{PreferGo: true, Dial: func(c context.Context, network, _ string) (net.Conn, error) {
			return (&net.Dialer{Control: dialControl}).DialContext(c, network, server)
		}}
		ips, err := resolver.LookupIP(attempt, "ip4", host)
		cancel()
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		if err == nil && len(ips) > 0 {
			out := make([]net.IPAddr, 0, len(ips))
			for _, ip := range ips {
				out = append(out, net.IPAddr{IP: ip})
			}
			return out, nil
		}
	}
	return nil, fmt.Errorf("VK DNS lookup failed for %s", host)
}
