package main

import (
	"context"
	"fmt"
	"net"
	"sync"
	"time"

	"github.com/amnezia-vpn/amneziawg-apple/pkg/proxy"
	"github.com/pion/logging"
	"github.com/pion/turn/v5"
)

const csqttRelayCloseBudget = 500 * time.Millisecond

// Pion's relayed PacketConn does not enforce write deadlines. Put them on
// the underlying control socket, where a blocked TCP/UDP write really waits.
type csqttRelayConn struct {
	net.PacketConn
	control net.PacketConn
	client  *turn.Client
	mu      sync.Mutex
	closing bool
	once    sync.Once
}

func (c *csqttRelayConn) SetWriteDeadline(deadline time.Time) error {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.closing {
		deadline = time.Now().Add(csqttRelayCloseBudget)
	}
	return c.control.SetWriteDeadline(deadline)
}

func (c *csqttRelayConn) Close() error {
	c.once.Do(func() {
		c.mu.Lock()
		c.closing = true
		_ = c.control.SetWriteDeadline(time.Now().Add(csqttRelayCloseBudget))
		c.mu.Unlock()
		// Force even a relay implementation that ignores deadlines to release
		// pending writes before Close can leave the engine waiting for them.
		kill := time.AfterFunc(csqttRelayCloseBudget, func() { _ = c.control.Close() })
		_ = c.PacketConn.Close()
		c.client.Close()
		_ = c.control.Close()
		kill.Stop()
	})
	return nil
}

func (r *csqttRuntime) dialRelay(ctx context.Context, workerID int) (net.PacketConn, net.Addr, func(), error) {
	// Worker numbers on the 2.5 wire are one-based.
	var cred *turnCred
	var err error
	if proxy.VKCookieAuthEnabled() {
		var c *proxy.TURNCreds
		c, err = proxy.VKCookieCredForSlot(ctx, (workerID-1)/10, r.config.TurnServer, r.config.TurnPort, nil)
		if err == nil {
			cred = &turnCred{user: c.Username, pass: c.Password, addr: c.Address, turnURLs: c.Addresses, lifetime: 10 * time.Minute, fetchedAt: time.Now()}
		}
	} else {
		cred, err = r.getCreds(ctx, r.hashes[(workerID-1)%len(r.hashes)])
	}
	if err != nil {
		return nil, nil, nil, fmt.Errorf("csqtt 2.5: TURN credentials: %w", err)
	}
	address, host, err := csqttTURNAddress(cred, workerID, r.config.TurnServer, r.config.TurnPort)
	if err != nil {
		return nil, nil, nil, err
	}
	// Only the setup context bounds allocation. The engine owns the returned
	// socket for the entire stream; successful Dial does not end that socket.
	conn, err := dialCSQTTRelay(ctx, address, cred.user, cred.pass, r.peerAddr, r.config.UseUDP)
	if err != nil {
		return nil, nil, nil, err
	}
	r.turnServerIP.Store(host)
	return conn, r.peerAddr, func() { _ = conn.Close() }, nil
}

func csqttTURNAddress(cred *turnCred, workerID int, hostOverride, portOverride string) (string, string, error) {
	if cred == nil {
		return "", "", fmt.Errorf("csqtt 2.5: empty TURN credentials")
	}
	addresses := cred.turnURLs
	if len(addresses) == 0 && cred.addr != "" {
		addresses = []string{cred.addr}
	}
	if len(addresses) == 0 {
		return "", "", fmt.Errorf("csqtt 2.5: credentials have no TURN address")
	}
	host, port, err := net.SplitHostPort(addresses[(workerID-1)%len(addresses)])
	if err != nil {
		return "", "", fmt.Errorf("csqtt 2.5: invalid TURN address: %w", err)
	}
	if hostOverride != "" {
		host = hostOverride
	}
	if portOverride != "" {
		port = portOverride
	}
	return net.JoinHostPort(host, port), host, nil
}

func dialCSQTTRelay(ctx context.Context, address, user, password string, peer *net.UDPAddr, useUDP bool) (*csqttRelayConn, error) {
	var control net.PacketConn
	if useUDP {
		if err := proxy.BeforeDialUDP(address); err != nil {
			return nil, err
		}
		conn, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4zero})
		if err != nil {
			return nil, err
		}
		_ = conn.SetReadBuffer(625 * 1024)
		_ = conn.SetWriteBuffer(625 * 1024)
		control = conn
	} else {
		conn, err := (&net.Dialer{Timeout: 5 * time.Second, Control: proxy.DialControl}).DialContext(ctx, "tcp", address)
		if err != nil {
			return nil, err
		}
		control = turn.NewSTUNConn(conn)
	}
	family := turn.RequestedAddressFamilyIPv4
	if peer.IP.To4() == nil {
		family = turn.RequestedAddressFamilyIPv6
	}
	lf := logging.NewDefaultLoggerFactory()
	lf.DefaultLogLevel = logging.LogLevelWarn
	client, err := turn.NewClient(&turn.ClientConfig{
		TURNServerAddr: address, Conn: control, Username: user, Password: password,
		RequestedAddressFamily: family, LoggerFactory: lf,
	})
	if err != nil {
		_ = control.Close()
		return nil, err
	}
	failed := true
	defer func() {
		if failed {
			client.Close()
			_ = control.Close()
		}
	}()
	if err := client.Listen(); err != nil {
		return nil, err
	}
	// TURN registers new transactions between replies. Repeated Close fails
	// those registered behind cancellation too (Allocate is two round trips).
	stop, exited := make(chan struct{}), make(chan struct{})
	go func() {
		defer close(exited)
		select {
		case <-stop:
			return
		case <-ctx.Done():
		}
		_ = control.Close()
		ticker := time.NewTicker(20 * time.Millisecond)
		defer ticker.Stop()
		for {
			client.Close()
			select {
			case <-stop:
				return
			case <-ticker.C:
			}
		}
	}()
	defer func() { close(stop); <-exited }()
	relayed, err := client.Allocate()
	if err != nil {
		return nil, fmt.Errorf("csqtt 2.5: TURN allocate: %w", err)
	}
	result := &csqttRelayConn{PacketConn: relayed, control: control, client: client}
	if ctx.Err() != nil {
		_ = result.Close()
		return nil, ctx.Err()
	}
	if err := client.CreatePermission(peer); err != nil {
		_ = result.Close()
		return nil, fmt.Errorf("csqtt 2.5: TURN permission: %w", err)
	}
	if ctx.Err() != nil {
		_ = result.Close()
		return nil, ctx.Err()
	}
	failed = false
	return result, nil
}
