package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"golang.zx2c4.com/wireguard/tun"
	"io"
	"net"
	"net/url"
	"os"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/amnezia-vpn/amneziawg-apple/pkg/csqtt25"
	"github.com/pion/turn/v5"
)

type csqttTestEngine struct {
	packets      chan []byte
	stopped      chan struct{}
	once         sync.Once
	paths, wakes atomic.Int32
	failure      error
}

func (e *csqttTestEngine) Send(p []byte) error {
	if e.packets != nil {
		e.packets <- append([]byte(nil), p...)
	}
	return nil
}
func (e *csqttTestEngine) Close() { e.once.Do(func() { close(e.stopped) }) }
func (e *csqttTestEngine) Config() csqtt25.ConfigResponse {
	return csqtt25.ConfigResponse{TunnelIP: "10.66.67.2", DNS: "1.1.1.1,8.8.8.8", Port: "9000", Stream: "stream-v1"}
}
func (e *csqttTestEngine) Stats() csqtt25.Stats {
	return csqtt25.Stats{Live: 2, Ready: 3, Target: 3, TxBytes: 100, RxBytes: 200, Restarts: 4}
}
func (e *csqttTestEngine) OnPathChange()         { e.paths.Add(1) }
func (e *csqttTestEngine) Wake()                 { e.wakes.Add(1) }
func (e *csqttTestEngine) Done() <-chan struct{} { return e.stopped }
func (e *csqttTestEngine) Err() error            { return e.failure }

func csqttTestRuntime(t *testing.T) *csqttRuntime {
	t.Helper()
	r, err := newCSQTTRuntime(ProxyConfig{PeerAddr: "127.0.0.1:46000", VKLink: "https://vk.com/call/join/test", CSQTTPassword: "test-password", NumConns: 3})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(r.Stop)
	return r
}

func TestCSQTT25AdapterProvisionStatsAndLifecycle(t *testing.T) {
	r := csqttTestRuntime(t)
	engine := &csqttTestEngine{stopped: make(chan struct{})}
	r.dial = func(_ context.Context, cfg csqtt25.ClientConfig) (csqttEngine, error) {
		if cfg.Mode != csqtt25.ModeUnified || cfg.Keys != csqtt25.KeysAuto || cfg.WriteBound <= 0 {
			t.Error("adapter did not enable the 2.5 wrapper, handshake and bounded writes")
		}
		return engine, nil
	}
	r.WakeHealthCheck() // an event before bootstrap must be delivered too
	r.Start()
	conf, err := r.WaitProvision(time.Second)
	if err != nil {
		t.Fatal(err)
	}
	if conf.Address != "10.66.67.2/32" || conf.MTU != 1400 || conf.DNS != "1.1.1.1,8.8.8.8" {
		t.Fatalf("provision: %+v", conf)
	}
	r.OnPathChange()
	r.WakeHealthCheck()
	if engine.paths.Load() != 1 || engine.wakes.Load() != 2 {
		t.Fatal("lifecycle hooks did not reach the engine")
	}
	s := r.Stats()
	if s.ActiveWorkers != 2 || s.TargetWorkers != 3 || s.TotalBytesUp != 100 || s.TotalBytesDown != 200 || s.Restarts != 4 || s.Generation != "2.5" {
		t.Fatalf("stats: %+v", s)
	}
	r.Stop()
	select {
	case <-engine.Done():
	default:
		t.Fatal("engine still running after Stop")
	}
	r.Stop() // idempotent
}

func TestCSQTT25PathChangeCancelsBootstrapOnOldNetwork(t *testing.T) {
	r := csqttTestRuntime(t)
	began := make(chan struct{})
	var attempts atomic.Int32
	r.dial = func(ctx context.Context, _ csqtt25.ClientConfig) (csqttEngine, error) {
		if attempts.Add(1) == 1 {
			close(began)
			<-ctx.Done()
			return nil, ctx.Err()
		}
		return &csqttTestEngine{stopped: make(chan struct{})}, nil
	}
	r.Start()
	<-began
	r.OnPathChange()
	if err := r.WaitBootstrap(time.Second); err != nil {
		t.Fatal(err)
	}
	if attempts.Load() != 2 {
		t.Fatalf("dial attempts: %d", attempts.Load())
	}
}

func TestCSQTT25StopDuringBootstrap(t *testing.T) {
	r := csqttTestRuntime(t)
	began := make(chan struct{})
	r.dial = func(ctx context.Context, _ csqtt25.ClientConfig) (csqttEngine, error) {
		close(began)
		<-ctx.Done()
		return nil, ctx.Err()
	}
	r.Start()
	<-began
	r.Stop()
	if _, err := r.WaitProvision(time.Second); !errors.Is(err, context.Canceled) {
		t.Fatalf("wait after stop: %v", err)
	}
}

func TestCSQTT25TerminalDenialReachesBootstrap(t *testing.T) {
	r := csqttTestRuntime(t)
	denied := &csqtt25.DeniedError{Reason: "wrong_password"}
	r.dial = func(context.Context, csqtt25.ClientConfig) (csqttEngine, error) { return nil, denied }
	r.Start()
	if err := r.WaitBootstrap(time.Second); !errors.Is(err, denied) {
		t.Fatalf("denial lost: %v", err)
	}
}

func TestCSQTT25ProvisionRejectsIncompatibleServer(t *testing.T) {
	for _, conf := range []csqtt25.ConfigResponse{
		{TunnelIP: "invalid", Stream: "stream-v1"},
		{TunnelIP: "10.66.67.2", Stream: "stream-v2"},
	} {
		if _, err := csqttProvisionFor(conf); err == nil {
			t.Fatalf("accepted incompatible provision: %+v", conf)
		}
	}
}

func TestCSQTT25DownlinkQueueIsBoundedBeforeTUNAttach(t *testing.T) {
	r := csqttTestRuntime(t)
	for i := 0; i < csqttDownQueue+10; i++ {
		r.deliver([]byte{0x45})
	}
	if len(r.down) != csqttDownQueue || r.Stats().DroppedDownlink != 10 {
		t.Fatal("downlink queue did not bound packets")
	}
}

func TestCSQTT25WorkerLimits(t *testing.T) {
	cfg := ProxyConfig{PeerAddr: "127.0.0.1:46000", VKLink: "test", CSQTTPassword: "test"}
	for _, n := range []int{0, 1, 3, 100, 101} {
		cfg.NumConns = n
		r, err := newCSQTTRuntime(cfg)
		if n > 100 {
			if err == nil {
				r.Stop()
				t.Fatal("accepted more than 100 workers")
			}
			continue
		}
		if err != nil {
			t.Fatal(err)
		}
		if r.workerCount != max(3, n) {
			t.Fatalf("worker count: %d", r.workerCount)
		}
		r.Stop()
	}
}

func TestCSQTT25SeededCredentialsCoverEveryPoolIdentity(t *testing.T) {
	seed := &turnCred{user: "seed-user", pass: "seed-password", addr: "203.0.113.10:3478"}
	getter, _ := poolCreds(csqttSeededCredentialSource(seed), 3)
	for i := 0; i < 6; i++ {
		cred, err := getter(context.Background(), "unused")
		if err != nil || cred == seed || cred.user != seed.user || cred.pass != seed.pass || cred.addr != seed.addr {
			t.Fatalf("seeded identity: %+v, %v", cred, err)
		}
	}
}

// Exercise real TURN allocations and permission creation over both TCP and
// UDP. No VK account, public relay or root access is involved.
func TestCSQTT25RelayRoundTrip(t *testing.T) {
	for _, udp := range []bool{true, false} {
		name := "tcp"
		if udp {
			name = "udp"
		}
		t.Run(name, func(t *testing.T) {
			peer, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
			if err != nil {
				t.Fatal(err)
			}
			defer peer.Close()
			generator := &turn.RelayAddressGeneratorStatic{RelayAddress: net.IPv4(127, 0, 0, 1), Address: "127.0.0.1"}
			config := turn.ServerConfig{Realm: "test", AuthHandler: func(*turn.RequestAttributes) (string, []byte, bool) {
				return "user", turn.GenerateAuthKey("user", "test", "pass"), true
			}}
			var address string
			if udp {
				socket, err := net.ListenPacket("udp4", "127.0.0.1:0")
				if err != nil {
					t.Fatal(err)
				}
				defer socket.Close()
				address = socket.LocalAddr().String()
				config.PacketConnConfigs = []turn.PacketConnConfig{{PacketConn: socket, RelayAddressGenerator: generator}}
			} else {
				listener, err := net.Listen("tcp4", "127.0.0.1:0")
				if err != nil {
					t.Fatal(err)
				}
				defer listener.Close()
				address = listener.Addr().String()
				config.ListenerConfigs = []turn.ListenerConfig{{Listener: listener, RelayAddressGenerator: generator}}
			}
			server, err := turn.NewServer(config)
			if err != nil {
				t.Fatal(err)
			}
			defer server.Close()
			ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
			defer cancel()
			relay, err := dialCSQTTRelay(ctx, address, "user", "pass", peer.LocalAddr().(*net.UDPAddr), udp)
			if err != nil {
				t.Fatal(err)
			}
			defer relay.Close()
			// Cancel setup AFTER success: the returned stream must stay alive.
			cancel()
			_ = relay.SetWriteDeadline(time.Now().Add(time.Second))
			if _, err := relay.WriteTo([]byte("uplink"), peer.LocalAddr()); err != nil {
				t.Fatal(err)
			}
			_ = relay.SetWriteDeadline(time.Time{})
			_ = peer.SetReadDeadline(time.Now().Add(time.Second))
			buf := make([]byte, 128)
			n, from, err := peer.ReadFromUDP(buf)
			if err != nil || string(buf[:n]) != "uplink" {
				t.Fatalf("uplink: %q, %v", buf[:n], err)
			}
			_, err = peer.WriteToUDP([]byte("downlink"), from)
			if err != nil {
				t.Fatal(err)
			}
			_ = relay.SetReadDeadline(time.Now().Add(time.Second))
			n, _, err = relay.ReadFrom(buf)
			if err != nil || string(buf[:n]) != "downlink" {
				t.Fatalf("downlink: %q, %v", buf[:n], err)
			}
		})
	}
}

func TestCSQTT25RelaySetupCancellation(t *testing.T) {
	socket, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer socket.Close() // bound socket intentionally never answers Allocate
	ctx, cancel := context.WithTimeout(context.Background(), 50*time.Millisecond)
	defer cancel()
	done := make(chan error, 1)
	go func() {
		_, err := dialCSQTTRelay(ctx, socket.LocalAddr().String(), "user", "pass", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: 46000}, true)
		done <- err
	}()
	select {
	case err := <-done:
		if err == nil {
			t.Fatal("cancelled allocation succeeded")
		}
	case <-time.After(time.Second):
		t.Fatal("allocation ignored setup cancellation")
	}
}

func TestCSQTT25AnonymousTURNAuthPayload(t *testing.T) {
	// Quotes and form separators must survive JSON plus form encoding.
	id := `device"+&=%value`
	values, err := url.ParseQuery(anonymousSessionAuthPayload(id))
	if err != nil {
		t.Fatal(err)
	}
	var session struct {
		DeviceID string `json:"device_id"`
		Version  int    `json:"version"`
	}
	if err := json.Unmarshal([]byte(values.Get("session_data")), &session); err != nil {
		t.Fatal(err)
	}
	if session.DeviceID != id || session.Version != 2 || values.Get("method") != "auth.anonymLogin" {
		t.Fatal("anonymous TURN session request was corrupted")
	}
}

type csqttTestTUN struct {
	up, down chan []byte
	stopped  chan struct{}
	once     sync.Once
}

func (d *csqttTestTUN) File() *os.File           { return nil }
func (d *csqttTestTUN) MTU() (int, error)        { return csqttDefaultMTU, nil }
func (d *csqttTestTUN) Name() (string, error)    { return "test", nil }
func (d *csqttTestTUN) Events() <-chan tun.Event { return nil }
func (d *csqttTestTUN) BatchSize() int           { return 1 }
func (d *csqttTestTUN) Close() error             { d.once.Do(func() { close(d.stopped) }); return nil }
func (d *csqttTestTUN) Read(bufs [][]byte, sizes []int, offset int) (int, error) {
	select {
	case <-d.stopped:
		return 0, io.EOF
	case packet := <-d.up:
		sizes[0] = copy(bufs[0][offset:], packet)
		return 1, nil
	}
}
func (d *csqttTestTUN) Write(bufs [][]byte, offset int) (int, error) {
	for _, buffer := range bufs {
		select {
		case <-d.stopped:
			return 0, io.EOF
		case d.down <- append([]byte(nil), buffer[offset:]...):
		}
	}
	return len(bufs), nil
}

func TestCSQTT25TUNPumpPreservesIPPacketsAndStops(t *testing.T) {
	r := csqttTestRuntime(t)
	engine := &csqttTestEngine{stopped: make(chan struct{}), packets: make(chan []byte, 1)}
	r.dial = func(context.Context, csqtt25.ClientConfig) (csqttEngine, error) { return engine, nil }
	r.Start()
	if err := r.WaitBootstrap(time.Second); err != nil {
		t.Fatal(err)
	}
	device := &csqttTestTUN{up: make(chan []byte, 1), down: make(chan []byte, 1), stopped: make(chan struct{})}
	if err := r.attachTUNDevice(device); err != nil {
		t.Fatal(err)
	}
	packet := append([]byte{0x45}, bytes.Repeat([]byte{0xab}, 1399)...)
	device.up <- packet
	select {
	case got := <-engine.packets:
		if !bytes.Equal(got, packet) {
			t.Fatal("TUN uplink corrupted")
		}
	case <-time.After(time.Second):
		t.Fatal("TUN uplink blocked")
	}
	r.deliver(packet)
	select {
	case got := <-device.down:
		if !bytes.Equal(got, packet) {
			t.Fatal("TUN downlink corrupted")
		}
	case <-time.After(time.Second):
		t.Fatal("TUN downlink blocked")
	}
	r.Stop()
	select {
	case <-device.stopped:
	default:
		t.Fatal("Stop left TUN reader blocked")
	}
}

func TestCSQTT25SuccessfulBootstrapRacingPathChange(t *testing.T) {
	r := csqttTestRuntime(t)
	began, resume := make(chan struct{}), make(chan struct{})
	engine := &csqttTestEngine{stopped: make(chan struct{})}
	r.dial = func(context.Context, csqtt25.ClientConfig) (csqttEngine, error) {
		close(began)
		<-resume
		// The server's reply arrived as the old path was cancelled.
		return engine, nil
	}
	r.Start()
	<-began
	r.OnPathChange()
	close(resume)
	if err := r.WaitBootstrap(time.Second); err != nil {
		t.Fatal(err)
	}
	if engine.paths.Load() != 1 {
		t.Fatal("successful bootstrap lost the new physical path")
	}
}
