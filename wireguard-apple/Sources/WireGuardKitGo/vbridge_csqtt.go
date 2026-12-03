package main

// CSQTT 2.5 adapter. The protocol engine is pinned in pkg/csqtt25/UPSTREAM.md.

// #include <stdint.h>
import "C"

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net"
	"os"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/amnezia-vpn/amneziawg-apple/pkg/csqtt25"
	"github.com/amnezia-vpn/amneziawg-apple/pkg/proxy"
	"golang.org/x/sys/unix"
	"golang.zx2c4.com/wireguard/tun"
)

const (
	csqttTunOffset    = 4
	csqttSeededSettle = 1500 * time.Millisecond
	// Keep the interface below the iOS tunnel's MTU ceiling. The 2.5 engine
	// fragments IP packets larger than WholeMax itself.
	csqttDefaultMTU       = 1400
	csqttDefaultLocalPort = 9000
	csqttMaxPacketSize    = 4096
	csqttDownQueue        = 256
)

type csqttProvision struct {
	Address       string   `json:"address"`
	DNS           string   `json:"dns"`
	MTU           int      `json:"mtu"`
	LocalPort     int      `json:"local_port"`
	TURNAddresses []string `json:"turn_addresses,omitempty"`
}

type csqttStats struct {
	CallURL         string `json:"call_url,omitempty"`
	ActiveWorkers   int32  `json:"active_workers"`
	TotalBytesUp    int64  `json:"total_bytes_up"`
	TotalBytesDown  int64  `json:"total_bytes_down"`
	TargetWorkers   int    `json:"target_workers"`
	Restarts        int64  `json:"restarts"`
	DroppedDownlink int64  `json:"dropped_downlink"`
	Generation      string `json:"generation"`
}

// Keep the adapter testable without VK, a real TURN relay or a privileged TUN.
type csqttEngine interface {
	Send([]byte) error
	Close()
	Config() csqtt25.ConfigResponse
	Stats() csqtt25.Stats
	OnPathChange()
	Wake()
	Done() <-chan struct{}
	Err() error
}

type csqttRuntime struct {
	ctx         context.Context
	cancel      context.CancelFunc
	peerAddr    *net.UDPAddr
	hashes      []string
	config      ProxyConfig
	localPort   string
	workerCount int
	creds       *csqttCredentialPool
	dion        *proxy.DIONSession
	settleDelay time.Duration

	mu          sync.Mutex // engine, setupCancel, pendingWake, TUN and provisioning
	engine      csqttEngine
	setupCancel context.CancelFunc
	pendingWake bool
	tunDevice   tun.Device
	provision   *csqttProvision
	fatalErr    error

	startOnce    sync.Once
	stopOnce     sync.Once
	readyOnce    sync.Once
	readyCh      chan struct{}
	doneCh       chan struct{}
	down         chan []byte
	droppedDown  atomic.Int64
	turnServerIP atomic.Value
	dial         func(context.Context, csqtt25.ClientConfig) (csqttEngine, error)
	openTUN      func(*os.File, int) (tun.Device, error)
}

var csqttStartError struct {
	sync.Mutex
	err error
}

// The app receives this through fetchLastDisconnectError, even when the
// extension cannot write into a shared App Group log directory.
//
//export VBridgeWGGetCSQTTError
func VBridgeWGGetCSQTTError(handle C.int32_t) *C.char {
	return C.CString(csqttErrorText(int32(handle)))
}

func csqttErrorText(handle int32) string {
	if handle < 0 {
		csqttStartError.Lock()
		defer csqttStartError.Unlock()
		if csqttStartError.err != nil {
			return csqttStartError.err.Error()
		}
		return ""
	}
	tunnelsMu.Lock()
	entry := tunnels[handle]
	tunnelsMu.Unlock()
	if entry == nil || entry.csqtt == nil {
		return ""
	}
	r := entry.csqtt
	err := r.fatalError()
	if err == nil {
		return ""
	}
	message := err.Error()
	secrets := []string{r.config.CSQTTPassword}
	if seed := r.config.SeededTURN; seed != nil {
		secrets = append(secrets, seed.Password, seed.Username)
	}
	for _, secret := range secrets {
		if secret != "" {
			message = strings.ReplaceAll(message, secret, "[redacted]")
		}
	}
	return message
}

func newCSQTTRuntime(config ProxyConfig) (*csqttRuntime, error) {
	hashes := ParseHashes(config.VKLink)
	if len(hashes) == 0 {
		return nil, errors.New("csqtt 2.5: no VK call hashes configured")
	}
	if strings.TrimSpace(config.CSQTTPassword) == "" {
		return nil, errors.New("csqtt 2.5: password is empty")
	}
	peerAddr, err := net.ResolveUDPAddr("udp", config.PeerAddr)
	if err != nil || peerAddr.Port < 1 {
		return nil, fmt.Errorf("csqtt 2.5: invalid peer address %q", config.PeerAddr)
	}
	localPort := strconv.Itoa(csqttDefaultLocalPort)
	if config.ListenAddr != "" {
		_, port, err := net.SplitHostPort(strings.TrimSpace(config.ListenAddr))
		n, parseErr := strconv.Atoi(port)
		if err != nil || parseErr != nil || n < 1 || n > 65535 {
			return nil, errors.New("csqtt 2.5: invalid local port")
		}
		localPort = port
	}
	// Legacy extra-thread, device-id and masking options do not belong to 2.5.
	// Every 2.5 session uses the unified wrapper and its own epoch identity.
	workers := config.NumConns
	if !proxy.IsDIONLink(config.VKLink) && proxy.VKCookieAuthEnabled() {
		workers = proxy.VKAccountWorkerLimit(workers)
	}
	if workers < csqtt25.MinWorkers {
		workers = csqtt25.MinWorkers
	}
	if workers > csqtt25.MaxWorkers {
		return nil, fmt.Errorf("csqtt 2.5: worker count exceeds %d", csqtt25.MaxWorkers)
	}
	ctx, cancel := context.WithCancel(context.Background())
	r := &csqttRuntime{
		ctx: ctx, cancel: cancel, peerAddr: peerAddr, hashes: hashes,
		config: config, localPort: localPort, workerCount: workers,
		readyCh: make(chan struct{}), doneCh: make(chan struct{}),
		down:    make(chan []byte, csqttDownQueue),
		openTUN: tun.CreateTUNFromFile,
		dial: func(ctx context.Context, cfg csqtt25.ClientConfig) (csqttEngine, error) {
			return csqtt25.Dial(ctx, cfg)
		},
	}
	source := getCredsFunc(getVKTurnCredWithFallback)
	if proxy.IsDIONLink(config.VKLink) {
		r.dion = proxy.NewDIONSession(ctx, config.VKLink, func() {
			if r.ctx.Err() != nil {
				return
			}
			r.creds.invalidate()
			r.OnPathChange()
			r.WakeHealthCheck()
		}, r.setFatalError)
		source = func(ctx context.Context, _ string) (*turnCred, error) {
			c, err := r.dion.Credentials(ctx)
			if err != nil {
				return nil, err
			}
			return dionTurnCred(c), nil
		}
	}
	var seed *turnCred
	if c := config.SeededTURN; !proxy.IsDIONLink(config.VKLink) && c != nil && strings.TrimSpace(c.Address) != "" {
		creds := c.credentials()
		if proxy.VKCookieAuthEnabled() {
			creds = proxy.VKAccountSeed(creds)
		}
		if creds != nil {
			seed = &turnCred{user: creds.Username, pass: creds.Password, addr: creds.Address,
				turnURLs: creds.Addresses, quotaKey: creds.QuotaKey, refreshAfter: creds.RefreshAfter,
				lifetime: 10 * time.Minute, fetchedAt: time.Now()}
			r.settleDelay = csqttSeededSettle
		}
	}
	if !proxy.IsDIONLink(config.VKLink) && proxy.VKCookieAuthEnabled() {
		// The lease pool owns the active relay set. Reuse the mint slot so
		// released/expired relays are not permanently reserved by old slots.
		source = func(ctx context.Context, _ string) (*turnCred, error) {
			c, err := proxy.VKCookieCredForSlot(ctx, 0, config.TurnServer, config.TurnPort, r.creds.activeAddresses())
			if err != nil {
				return nil, err
			}
			return &turnCred{user: c.Username, pass: c.Password, addr: c.Address,
				turnURLs: c.Addresses, quotaKey: c.QuotaKey, refreshAfter: c.RefreshAfter, lifetime: 10 * time.Minute, fetchedAt: time.Now()}, nil
		}
	}
	normalizedSource := func(ctx context.Context, hash string) (*turnCred, error) {
		cred, err := source(ctx, hash)
		if err != nil {
			return nil, err
		}
		return normalizeCSQTTCred(cred, config.TurnServer, config.TurnPort)
	}
	if seed != nil {
		seed, err = normalizeCSQTTCred(seed, config.TurnServer, config.TurnPort)
		if err != nil {
			cancel()
			return nil, err
		}
	}
	r.creds = newCSQTTCredentialPool(seed, normalizedSource)
	return r, nil
}

func normalizeCSQTTCred(cred *turnCred, host, port string) (*turnCred, error) {
	if cred == nil {
		return nil, errors.New("csqtt 2.5: empty TURN credentials")
	}
	copy := cloneTurnCred(cred)
	copy.turnURLs = nil
	addresses := append([]string{cred.addr}, cred.turnURLs...)
	seen := make(map[string]bool)
	for _, address := range addresses {
		if address == "" {
			continue
		}
		endpoint, _, err := csqttTURNAddress(&turnCred{addr: address}, 1, host, port)
		if err != nil {
			return nil, err
		}
		if !seen[endpoint] {
			copy.turnURLs = append(copy.turnURLs, endpoint)
			seen[endpoint] = true
		}
	}
	if len(copy.turnURLs) == 0 {
		return nil, errors.New("csqtt 2.5: credentials have no TURN address")
	}
	copy.addr = copy.turnURLs[0]
	return copy, nil
}

func (r *csqttRuntime) Start() {
	r.startOnce.Do(func() { go r.run() })
}

func (r *csqttRuntime) run() {
	defer close(r.doneCh)
	defer r.closeTUN()
	if r.settleDelay > 0 {
		timer := time.NewTimer(r.settleDelay)
		defer timer.Stop()
		select {
		case <-r.ctx.Done():
			return
		case <-timer.C:
		}
	}
	var engine csqttEngine
	for {
		r.mu.Lock()
		if r.ctx.Err() != nil {
			r.mu.Unlock()
			return
		}
		setupCtx, cancel := context.WithCancel(r.ctx)
		r.setupCancel = cancel
		r.mu.Unlock()
		cfg := csqtt25.ClientConfig{
			Password: strings.TrimSpace(r.config.CSQTTPassword), Workers: r.workerCount,
			Mode: csqtt25.ModeUnified, Keys: csqtt25.KeysAuto, LocalPort: r.localPort,
			Dial: r.dialRelay, Deliver: r.deliver, Logf: log.Printf,
			WriteBound: csqtt25.DefaultWriteBound,
		}
		if !r.config.UseUDP {
			cfg.WakeWindow = 10 * time.Second
		}
		var err error
		engine, err = r.dial(setupCtx, cfg)
		if err != nil && !proxy.IsDIONLink(r.config.VKLink) && proxy.VKCookieAuthError() != "" {
			cancel()
			r.setFatalError(errors.New(proxy.VKCookieAuthError()))
			return
		}

		r.mu.Lock()
		endedSetup := setupCtx.Err() != nil
		r.setupCancel = nil
		cancel()
		if err == nil && r.ctx.Err() == nil {
			// A successful dial can race cancellation of the old path. Its
			// first provision is usable, but its streams must be reallocated.
			if endedSetup {
				engine.OnPathChange()
			}
			r.engine = engine
			if r.pendingWake {
				engine.Wake()
				r.pendingWake = false
			}
		}
		r.mu.Unlock()
		if r.ctx.Err() != nil {
			if engine != nil {
				engine.Close()
			}
			return
		}
		if err != nil {
			// A physical path change cancels setup on the old path. Start
			// again; this says nothing about the password or the relay.
			if endedSetup {
				continue
			}
			r.setFatalError(err)
			return
		}
		break
	}
	defer engine.Close()
	provision, err := csqttProvisionFor(engine.Config())
	if err != nil {
		r.setFatalError(err)
		return
	}
	provision.TURNAddresses = r.creds.addresses()
	r.mu.Lock()
	r.provision = provision
	r.mu.Unlock()
	r.readyOnce.Do(func() { close(r.readyCh) })
	log.Printf("csqtt 2.5: ready address=%s mtu=%d workers=%d", provision.Address, provision.MTU, r.workerCount)
	select {
	case <-r.ctx.Done():
	case <-engine.Done():
		err := engine.Err()
		if err == nil {
			err = errors.New("csqtt 2.5: transport stopped")
		}
		r.setFatalError(err)
	}
}

func csqttProvisionFor(conf csqtt25.ConfigResponse) (*csqttProvision, error) {
	address := conf.TunnelIP
	if !strings.Contains(address, "/") {
		address += "/32"
	}
	ip, _, err := net.ParseCIDR(address)
	if err != nil || ip.To4() == nil {
		return nil, errors.New("csqtt 2.5: server returned an invalid IPv4 tunnel address")
	}
	if conf.Stream != "stream-v1" {
		return nil, errors.New("csqtt 2.5: unsupported server stream format")
	}
	port, _ := strconv.Atoi(conf.Port)
	return &csqttProvision{Address: address, DNS: conf.DNS, MTU: csqttDefaultMTU, LocalPort: port}, nil
}

func (r *csqttRuntime) Stop() {
	r.stopOnce.Do(func() {
		r.cancel()
		r.closeTUN()
		r.Start() // also closes doneCh when stopped before Start
	})
	<-r.doneCh
}

func (r *csqttRuntime) closeTUN() {
	r.mu.Lock()
	device := r.tunDevice
	r.mu.Unlock()
	if device != nil {
		_ = device.Close()
	}
}

func (r *csqttRuntime) WaitBootstrap(timeout time.Duration) error {
	timer := time.NewTimer(timeout)
	defer timer.Stop()
	select {
	case <-r.readyCh:
		// A terminal failure may race the published provision.
		if err := r.fatalError(); err != nil {
			return err
		}
		return r.ctx.Err()
	case <-r.ctx.Done():
		if err := r.fatalError(); err != nil {
			return err
		}
		return r.ctx.Err()
	case <-timer.C:
		return fmt.Errorf("csqtt 2.5: bootstrap timeout after %s", timeout)
	}
}

func (r *csqttRuntime) WaitProvision(timeout time.Duration) (*csqttProvision, error) {
	if err := r.WaitBootstrap(timeout); err != nil {
		return nil, err
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	provision := *r.provision
	return &provision, nil
}

func (r *csqttRuntime) setFatalError(err error) {
	r.mu.Lock()
	if r.fatalErr == nil {
		r.fatalErr = err
	}
	r.mu.Unlock()
	r.cancel()
}

func (r *csqttRuntime) fatalError() error {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.fatalErr
}

func (r *csqttRuntime) WakeHealthCheck() {
	if r.dion != nil {
		r.dion.CheckDeadline()
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.ctx.Err() != nil {
		return
	}
	if r.engine != nil {
		r.engine.Wake()
	} else {
		r.pendingWake = true
	}
}

func (r *csqttRuntime) OnPathChange() {
	if r.dion != nil {
		r.dion.CheckDeadline()
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.ctx.Err() != nil {
		return
	}
	if r.engine != nil {
		r.engine.OnPathChange()
	} else if r.setupCancel != nil {
		r.setupCancel()
	}
}

func (r *csqttRuntime) TURNServerIP() string {
	if ip, ok := r.turnServerIP.Load().(string); ok {
		return ip
	}
	return ""
}

func (r *csqttRuntime) Stats() csqttStats {
	r.mu.Lock()
	engine := r.engine
	r.mu.Unlock()
	stats := csqttStats{Generation: "2.5", TargetWorkers: r.workerCount, DroppedDownlink: r.droppedDown.Load()}
	if r.dion != nil {
		stats.CallURL = r.dion.CallURL()
	}
	if engine != nil {
		s := engine.Stats()
		stats.ActiveWorkers = int32(s.Live)
		stats.TargetWorkers = s.Target
		stats.TotalBytesUp, stats.TotalBytesDown = s.TxBytes, s.RxBytes
		stats.Restarts = s.Restarts
	}
	return stats
}

func (r *csqttRuntime) AttachTUN(fd int32) error {
	dup, err := dupFD(int(fd))
	if err != nil {
		return fmt.Errorf("csqtt 2.5: dup tun: %w", err)
	}
	// Let Go's poller wake an idle reader when the tunnel closes. Set this
	// before os.NewFile so it registers the descriptor as non-blocking.
	if err := unix.SetNonblock(dup, true); err != nil {
		_ = unix.Close(dup)
		return fmt.Errorf("csqtt 2.5: nonblocking tun: %w", err)
	}
	file := os.NewFile(uintptr(dup), "/dev/tun")
	// NetworkExtension already applied the provisioned MTU. A positive value
	// asks wireguard-go to set it again via ioctl, which iOS denies (EPERM).
	device, err := r.openTUN(file, 0)
	if err != nil {
		_ = file.Close()
		return err
	}
	if err := r.attachTUNDevice(device); err != nil {
		_ = device.Close()
		return err
	}
	return nil
}

func (r *csqttRuntime) attachTUNDevice(device tun.Device) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.ctx.Err() != nil {
		return r.ctx.Err()
	}
	if r.tunDevice != nil {
		return errors.New("csqtt 2.5: TUN already attached")
	}
	r.tunDevice = device
	go r.runTUNReader(device)
	go r.runTUNWriter(device)
	return nil
}

func (r *csqttRuntime) deliver(packet []byte) {
	select {
	case r.down <- packet:
	default:
		r.droppedDown.Add(1)
	}
}

func (r *csqttRuntime) runTUNReader(device tun.Device) {
	count := max(device.BatchSize(), 1)
	buffers, sizes := make([][]byte, count), make([]int, count)
	for i := range buffers {
		buffers[i] = make([]byte, csqttMaxPacketSize+csqttTunOffset)
	}
	for {
		n, err := device.Read(buffers, sizes, csqttTunOffset)
		if err != nil {
			if r.ctx.Err() == nil {
				r.setFatalError(fmt.Errorf("csqtt 2.5: TUN read: %w", err))
			}
			return
		}
		r.mu.Lock()
		engine := r.engine
		r.mu.Unlock()
		if engine == nil {
			continue
		}
		for i := 0; i < n; i++ {
			if sizes[i] > 0 {
				_ = engine.Send(buffers[i][csqttTunOffset : csqttTunOffset+sizes[i]])
			}
		}
	}
}

func (r *csqttRuntime) runTUNWriter(device tun.Device) {
	for {
		select {
		case <-r.ctx.Done():
			return
		case packet := <-r.down:
			if len(packet) == 0 {
				continue
			}
			buffer := make([]byte, csqttTunOffset+len(packet))
			copy(buffer[csqttTunOffset:], packet)
			if _, err := device.Write([][]byte{buffer}, csqttTunOffset); err != nil && r.ctx.Err() == nil {
				r.setFatalError(fmt.Errorf("csqtt 2.5: TUN write: %w", err))
				return
			}
		}
	}
}

//export VBridgeWGWaitCSQTTProvision
func VBridgeWGWaitCSQTTProvision(tunnelHandle C.int32_t, timeoutMs C.int32_t) *C.char {
	id := int32(tunnelHandle)
	tunnelsMu.Lock()
	entry, ok := tunnels[id]
	tunnelsMu.Unlock()
	if !ok || entry.csqtt == nil {
		log.Printf("VBridgeWGWaitCSQTTProvision: tunnel %d missing csqtt entry", id)
		return C.CString("")
	}
	timeout := time.Duration(int64(timeoutMs)) * time.Millisecond
	startedAt := time.Now()
	log.Printf("VBridgeWGWaitCSQTTProvision: tunnel %d wait start timeout=%s", id, timeout)
	provision, err := entry.csqtt.WaitProvision(timeout)
	if err != nil {
		log.Printf("VBridgeWGWaitCSQTTProvision: tunnel %d failed after %s: %v", id, time.Since(startedAt).Round(10*time.Millisecond), err)
		return C.CString("")
	}
	data, err := json.Marshal(provision)
	if err != nil {
		log.Printf("VBridgeWGWaitCSQTTProvision: tunnel %d marshal: %v", id, err)
		return C.CString("")
	}
	log.Printf("VBridgeWGWaitCSQTTProvision: tunnel %d ready after %s address=%s mtu=%d", id, time.Since(startedAt).Round(10*time.Millisecond), provision.Address, provision.MTU)
	return C.CString(string(data))
}

//export VBridgeWGAttachCSQTT
func VBridgeWGAttachCSQTT(tunnelHandle C.int32_t, tunFd C.int32_t) C.int32_t {
	id := int32(tunnelHandle)
	tunnelsMu.Lock()
	entry, ok := tunnels[id]
	tunnelsMu.Unlock()
	if !ok || entry.csqtt == nil {
		log.Printf("VBridgeWGAttachCSQTT: tunnel %d missing csqtt entry", id)
		return -1
	}
	log.Printf("VBridgeWGAttachCSQTT: tunnel %d attach start tunFd=%d", id, int32(tunFd))
	if err := entry.csqtt.AttachTUN(int32(tunFd)); err != nil {
		log.Printf("VBridgeWGAttachCSQTT: tunnel %d: %v", id, err)
		entry.csqtt.setFatalError(err)
		return -2
	}
	log.Printf("VBridgeWGAttachCSQTT: tunnel %d TUN attached", id)
	return 1
}
