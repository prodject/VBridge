// SPDX-License-Identifier: GPL-3.0-only
package mobile

import (
	"context"
	"errors"
	"fmt"
	"net"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/amnezia-vpn/amneziawg-apple/pkg/proxy"
	"github.com/pion/logging"
	"github.com/pion/turn/v5"
)

type credentialSlot struct {
	cred   proxy.TURNCreds
	active int
}
type credentialPool struct {
	mu       sync.Mutex
	slots    []*credentialSlot
	fetch    func(context.Context, int) (*proxy.TURNCreds, error)
	fetching chan struct{}
}

func (p *credentialPool) held() []string {
	p.mu.Lock()
	defer p.mu.Unlock()
	var a []string
	for _, s := range p.slots {
		if s.cred.QuotaKey != "" {
			if s.active >= 10 {
				a = append(a, s.cred.QuotaKey)
			}
		} else if s.active > 0 {
			a = append(a, s.cred.Address)
		}
	}
	return a
}
func fresh(c proxy.TURNCreds) bool {
	if c.IsInvalidated() {
		return false
	}
	if !c.RefreshAfter.IsZero() {
		return time.Now().Before(c.RefreshAfter)
	}
	if head, _, ok := strings.Cut(c.Username, ":"); ok {
		if n, e := strconv.ParseInt(head, 10, 64); e == nil {
			return time.Until(time.Unix(n, 0)) > 30*time.Second
		}
	}
	return true
}
func (p *credentialPool) acquire(ctx context.Context, id int) (proxy.TURNCreds, func(), error) {
	fetched := false
	for {
		if err := ctx.Err(); err != nil {
			return proxy.TURNCreds{}, nil, err
		}
		p.mu.Lock()
		if len(p.slots) > 0 {
			start := ((id - 1) / 10) % len(p.slots)
			for i := 0; i < len(p.slots); i++ {
				s := p.slots[(start+i)%len(p.slots)]
				if s.active < 10 && fresh(s.cred) {
					s.active++
					cred := s.cred
					p.mu.Unlock()
					var once sync.Once
					return cred, func() { once.Do(func() { p.mu.Lock(); s.active--; p.mu.Unlock() }) }, nil
				}
			}
		}
		if fetched {
			p.mu.Unlock()
			return proxy.TURNCreds{}, nil, errors.New("Нет свободной квоты TURN; уменьшите число потоков или добавьте другой звонок VK")
		}
		if pending := p.fetching; pending != nil {
			p.mu.Unlock()
			select {
			case <-ctx.Done():
				return proxy.TURNCreds{}, nil, ctx.Err()
			case <-pending:
			}
			continue
		}
		pending := make(chan struct{})
		p.fetching = pending
		p.mu.Unlock()
		cred, err := p.fetch(ctx, id)
		p.mu.Lock()
		if err == nil && cred != nil {
			retained := p.slots[:0]
			for _, s := range p.slots {
				if s.active > 0 || fresh(s.cred) {
					retained = append(retained, s)
				}
			}
			p.slots = retained
			if cred.QuotaKey != "" {
				var existing *credentialSlot
				for _, slot := range p.slots {
					if slot.cred.QuotaKey == cred.QuotaKey {
						existing = slot
						break
					}
				}
				if existing != nil {
					existing.cred = *cred
				} else {
					p.slots = append(p.slots, &credentialSlot{cred: *cred})
				}
			} else {
				for _, address := range append([]string{cred.Address}, cred.Addresses...) {
					if address == "" {
						continue
					}
					duplicate := false
					for _, s := range p.slots {
						if s.cred.Address == address && s.cred.Username == cred.Username && s.cred.Password == cred.Password {
							duplicate = true
							break
						}
					}
					if !duplicate {
						copy := *cred
						copy.Address = address
						copy.Addresses = []string{address}
						p.slots = append(p.slots, &credentialSlot{cred: copy})
					}
				}
			}
		}
		p.fetching = nil
		close(pending)
		p.mu.Unlock()
		if err != nil {
			return proxy.TURNCreds{}, nil, err
		}
		fetched = true
	}
}

type relayConn struct {
	net.PacketConn
	control net.PacketConn
	client  *turn.Client
	once    sync.Once
}

func (c *relayConn) SetWriteDeadline(t time.Time) error { return c.control.SetWriteDeadline(t) }
func (c *relayConn) Close() error {
	c.once.Do(func() {
		_ = c.control.SetWriteDeadline(time.Now().Add(500 * time.Millisecond))
		kill := time.AfterFunc(500*time.Millisecond, func() { _ = c.control.Close() })
		_ = c.PacketConn.Close()
		c.client.Close()
		_ = c.control.Close()
		kill.Stop()
	})
	return nil
}

func (s *Session) dialRelay(ctx context.Context, id int) (net.PacketConn, net.Addr, func(), error) {
	cred, release, err := s.pool.acquire(ctx, id)
	if err != nil {
		var captcha *proxy.CaptchaRequiredError
		var unavailable *proxy.CallUnavailableError
		if errors.As(err, &captcha) || errors.As(err, &unavailable) || errors.Is(err, proxy.ErrVKCookieRejected) {
			s.fail(err)
		}
		return nil, nil, nil, err
	}
	var control net.PacketConn
	if cred.UseUDP(false) {
		// Protect the control socket before first traffic, exactly as for
		// TCP, so the Android VPN cannot route its own TURN socket inward.
		control, err = (&net.ListenConfig{Control: s.control}).ListenPacket(ctx, "udp", ":0")
	} else {
		var conn net.Conn
		conn, err = (&net.Dialer{Timeout: 8 * time.Second, Control: s.control}).DialContext(ctx, "tcp", cred.Address)
		if err == nil {
			control = turn.NewSTUNConn(conn)
		}
	}
	if err != nil {
		release()
		return nil, nil, nil, err
	}
	lf := logging.NewDefaultLoggerFactory()
	lf.DefaultLogLevel = logging.LogLevelError
	family := turn.RequestedAddressFamilyIPv4
	if s.peer.IP.To4() == nil {
		family = turn.RequestedAddressFamilyIPv6
	}
	client, err := turn.NewClient(&turn.ClientConfig{TURNServerAddr: cred.Address, Conn: control, Username: cred.Username, Password: cred.Password, RequestedAddressFamily: family, LoggerFactory: lf})
	if err != nil {
		control.Close()
		release()
		return nil, nil, nil, err
	}
	failed := true
	defer func() {
		if failed {
			client.Close()
			control.Close()
			release()
		}
	}()
	if err = client.Listen(); err != nil {
		return nil, nil, nil, err
	}
	// Allocation is bounded by the setup context; a successful stream outlives it.
	stop := context.AfterFunc(ctx, func() { control.Close(); client.Close() })
	defer stop()
	allocated, err := client.Allocate()
	if err != nil {
		return nil, nil, nil, fmt.Errorf("TURN: %w", err)
	}
	relay := &relayConn{PacketConn: allocated, control: control, client: client}
	if err = client.CreatePermission(s.peer); err != nil {
		relay.Close()
		return nil, nil, nil, err
	}
	if ctx.Err() != nil {
		relay.Close()
		return nil, nil, nil, ctx.Err()
	}
	if !stop() {
		relay.Close()
		return nil, nil, nil, context.Canceled
	}
	failed = false
	return relay, s.peer, func() { relay.Close(); release() }, nil
}

func (p *credentialPool) invalidate() {
	p.mu.Lock()
	p.slots = nil
	p.mu.Unlock()
}
