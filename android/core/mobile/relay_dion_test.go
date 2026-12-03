package mobile

import (
	"context"
	"net"
	"sync/atomic"
	"testing"
	"time"

	"github.com/amnezia-vpn/amneziawg-apple/pkg/proxy"
)

type dionSocketObserver struct{ protected atomic.Int32 }

func (o *dionSocketObserver) Protect(int) bool { o.protected.Add(1); return true }
func (*dionSocketObserver) OnLog(string)       {}

// Exercise the real relay path against a local UDP socket. A TCP-only dial
// would fail before emitting any TURN request, and cannot pass this test.
func TestDIONUDPRelayProtectsSocketAndCancels(t *testing.T) {
	for _, tc := range []struct{ network, address string }{{"udp4", "127.0.0.1:0"}, {"udp6", "[::1]:0"}} {
		t.Run(tc.network, func(t *testing.T) {
			server, err := net.ListenPacket(tc.network, tc.address)
			if err != nil {
				if tc.network == "udp6" {
					t.Skip("IPv6 loopback unavailable")
				}
				t.Fatal(err)
			}
			defer server.Close()
			observer := &dionSocketObserver{}
			s := &Session{observer: observer, peer: &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: 46000}}
			s.pool = &credentialPool{fetch: func(context.Context, int) (*proxy.TURNCreds, error) {
				return &proxy.TURNCreds{Address: server.LocalAddr().String(), Username: "opaque-dion-user", Password: "p", Transport: "udp", RefreshAfter: time.Now().Add(time.Minute)}, nil
			}}
			ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			defer cancel()
			result := make(chan error, 1)
			go func() {
				_, _, closeConn, err := s.dialRelay(ctx, 1)
				if closeConn != nil {
					closeConn()
				}
				result <- err
			}()
			server.SetReadDeadline(time.Now().Add(2 * time.Second))
			packet := make([]byte, 1500)
			n, _, err := server.ReadFrom(packet)
			if err != nil || n < 20 {
				t.Fatalf("DION UDP TURN request missing: n=%d err=%v", n, err)
			}
			if observer.protected.Load() == 0 {
				t.Fatal("DION socket was not protected from VPN routing")
			}
			cancel()
			select {
			case err := <-result:
				if err == nil {
					t.Fatal("unanswered local TURN allocation unexpectedly succeeded")
				}
			case <-time.After(2 * time.Second):
				t.Fatal("DION TURN allocation did not cancel")
			}
			s.pool.mu.Lock()
			defer s.pool.mu.Unlock()
			if len(s.pool.slots) != 1 || s.pool.slots[0].active != 0 {
				t.Fatal("failed allocation retained TURN quota")
			}
		})
	}
}

func TestDIONOpaqueCredentialExpiresLocally(t *testing.T) {
	c := proxy.TURNCreds{Username: "opaque-dion-user", RefreshAfter: time.Now().Add(time.Minute)}
	if !fresh(c) {
		t.Fatal("DION opaque credential rejected")
	}
	c.RefreshAfter = time.Now().Add(-time.Second)
	if fresh(c) {
		t.Fatal("expired DION local reuse deadline ignored")
	}
}

func TestDIONRevokedCallIsNeverReused(t *testing.T) {
	revoked := make(chan struct{})
	c := proxy.TURNCreds{Username: "opaque", Invalidated: revoked, RefreshAfter: time.Now().Add(time.Hour)}
	if !fresh(c) {
		t.Fatal("fresh call rejected")
	}
	close(revoked)
	if fresh(c) {
		t.Fatal("rotated call credentials reused by Android")
	}
}
