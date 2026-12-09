//go:build vbridge_helper

package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/amnezia-vpn/amneziawg-apple/pkg/netguard"
	"github.com/amnezia-vpn/amneziawg-apple/pkg/proxy"
	"github.com/amnezia-vpn/amneziawg-apple/pkg/turnbind"
	"golang.zx2c4.com/wireguard/device"
	"golang.zx2c4.com/wireguard/tun"
)

const (
	listenAddress  = "127.0.0.1:41737"
	stateDir       = "/Library/Application Support/VBridge"
	routeStatePath = stateDir + "/active-route.json"
	logPath        = "/Users/Shared/VBridge/vpn_tunnel.log"
)

type tunnelStartConfiguration struct {
	DIONAuthorizationJSON   string      `json:"dionAuthorizationJSON"`
	UseVKCookieAuth         bool        `json:"useVKCookieAuth"`
	VKCookieHeader          string      `json:"vkCookieHeader"`
	VKCookieExpiry          float64     `json:"vkCookieExpiry"`
	VKLink                  string      `json:"vkLink"`
	PeerAddr                string      `json:"peerAddr"`
	ListenAddr              string      `json:"listenAddr"`
	NValue                  int         `json:"nValue"`
	CredsGroupSize          int         `json:"credsGroupSize"`
	WgQuickConfig           string      `json:"wgQuickConfig"`
	TurnHost                string      `json:"turnHost"`
	TurnPort                string      `json:"turnPort"`
	UseUDP                  bool        `json:"useUdp"`
	TransportMode           string      `json:"transportMode"`
	WrapKeyHex              string      `json:"wrapKeyHex"`
	WDTTPassword            string      `json:"wdttPassword"`
	WDTTClientKey           string      `json:"wdttClientKey"`
	WDTTServerKey           string      `json:"wdttServerKey"`
	WDTTFingerprint         string      `json:"wdttFingerprint"`
	WDTTClientIDMode        string      `json:"wdttClientIDMode"`
	WDTTUseVKCallsPreflight bool        `json:"wdttUseVKCallsPreflight"`
	CSQTTPassword           string      `json:"csqttPassword"`
	CSQTTWebPort            int         `json:"csqttWebPort"`
	CSQTTClientTag          string      `json:"csqttClientTag"`
	CSQTTDeviceID           string      `json:"csqttDeviceID"`
	CSQTTExtraThreads       int         `json:"csqttExtraThreads"`
	CSQTTUseMasking         bool        `json:"csqttUseMasking"`
	SeededTURN              *seededTURN `json:"seededTURN"`
	WGUAPI                  string      `json:"wgUAPI"`
	WGAddress               string      `json:"wgAddress"`
	WGDNS                   string      `json:"wgDNS"`
	WGMTU                   int         `json:"wgMTU"`
}

type seededTURN = seededTURNConfig

type activeTunnel struct {
	device         *device.Device
	proxy          *proxy.Proxy
	csqtt          *csqttRuntime
	interfaceName  string
	turnServerIP   string
	defaultGateway string
	stopMonitor    func()
}

const networkStatePath = stateDir + "/network-state.json"

var helperNetwork atomic.Pointer[netguard.Manager]

type helperSetup struct{ cancel context.CancelFunc }
type helperServer struct {
	mu      sync.Mutex
	active  *activeTunnel
	setupMu sync.Mutex
	setup   *helperSetup
}

func (s *helperServer) cancelSetup() {
	s.setupMu.Lock()
	defer s.setupMu.Unlock()
	if s.setup != nil {
		s.setup.cancel()
	}
}
func (s *helperServer) beginSetup(parent context.Context) (context.Context, func()) {
	s.setupMu.Lock()
	defer s.setupMu.Unlock()
	if s.setup != nil {
		s.setup.cancel()
	}
	ctx, cancel := context.WithCancel(parent)
	attempt := &helperSetup{cancel: cancel}
	s.setup = attempt
	return ctx, func() {
		cancel()
		s.setupMu.Lock()
		defer s.setupMu.Unlock()
		if s.setup == attempt {
			s.setup = nil
		}
	}
}

func main() {
	setupLogging()
	log.Printf("vbridge-helper starting on %s", listenAddress)
	unlock, err := lockHelperProcess()
	if err != nil {
		log.Fatal(err)
	}
	defer unlock()
	if err := netguard.Recover(networkStatePath, runNetworkCommand); err != nil {
		log.Fatal(err)
	}
	if err := netguard.RecoverLegacy(routeStatePath, runNetworkCommand); err != nil {
		log.Fatal(err)
	}
	if len(os.Args) == 2 && os.Args[1] == "--cleanup" {
		return
	}

	configureHelperResolver()
	server := &helperServer{}
	mux := http.NewServeMux()
	mux.HandleFunc("/v1/tunnel/start", server.handleStart)
	mux.HandleFunc("/v1/tunnel/stop", server.handleStop)
	mux.HandleFunc("/v1/tunnel/status", server.handleStatus)
	mux.HandleFunc("/v1/dion/logout", server.handleDIONLogout)

	httpServer := &http.Server{
		Addr:              listenAddress,
		Handler:           mux,
		ReadHeaderTimeout: 5 * time.Second,
	}
	ctx, cancel := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer cancel()
	go func() {
		<-ctx.Done()
		server.cancelSetup()
		server.mu.Lock()
		server.stopLocked()
		server.mu.Unlock()
		closeCtx, end := context.WithTimeout(context.Background(), 5*time.Second)
		defer end()
		_ = httpServer.Shutdown(closeCtx)
	}()
	if err := httpServer.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
		log.Fatalf("vbridge-helper stopped: %v", err)
	}
}

func setupLogging() {
	_ = os.MkdirAll(filepath.Dir(logPath), 0o755)
	file, err := os.OpenFile(logPath, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o644)
	if err != nil {
		log.Printf("open helper log failed: %v", err)
		return
	}
	log.SetOutput(io.MultiWriter(os.Stderr, file))
	log.SetFlags(log.LstdFlags | log.Lmicroseconds)
}

func (s *helperServer) handleStart(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	if !isLoopbackRemote(r) {
		http.Error(w, "forbidden", http.StatusForbidden)
		return
	}

	var cfg tunnelStartConfiguration
	if err := json.NewDecoder(r.Body).Decode(&cfg); err != nil {
		http.Error(w, "invalid JSON: "+err.Error(), http.StatusBadRequest)
		return
	}

	setupCtx, endSetup := s.beginSetup(r.Context())
	defer endSetup()
	s.mu.Lock()
	defer s.mu.Unlock()

	if s.active != nil {
		s.stopLocked()
	}

	routes, err := beginHelperNetwork()
	if err != nil {
		http.Error(w, err.Error(), http.StatusConflict)
		return
	}
	tunnel, err := startTunnel(setupCtx, cfg)
	if err != nil {
		finishHelperNetwork(routes)
		log.Printf("start failed: %v", err)
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	// Monitoring applies to every transport, not just CSQTT, and starts
	// before bootstrap in beginHelperNetwork. Finish owns its stop/undo.
	tunnel.stopMonitor = func() { finishHelperNetwork(routes) }
	s.active = tunnel
	if cfg.UseVKCookieAuth {
		go func() {
			ticker := time.NewTicker(2 * time.Second)
			defer ticker.Stop()
			for range ticker.C {
				s.mu.Lock()
				if s.active != tunnel {
					s.mu.Unlock()
					return
				}
				if proxy.VKCookieAuthError() != "" {
					s.stopLocked()
					s.mu.Unlock()
					return
				}
				s.mu.Unlock()
			}
		}()
	}
	if tunnel.csqtt != nil {
		go func() {
			<-tunnel.csqtt.doneCh
			s.mu.Lock()
			defer s.mu.Unlock()
			if s.active == tunnel {
				s.stopLocked()
			}
		}()
	}

	writeJSON(w, map[string]string{
		"status":       "started",
		"interface":    tunnel.interfaceName,
		"turnServerIP": tunnel.turnServerIP,
	})
}

func (s *helperServer) handleStop(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	if !isLoopbackRemote(r) {
		http.Error(w, "forbidden", http.StatusForbidden)
		return
	}

	s.cancelSetup()
	s.mu.Lock()
	defer s.mu.Unlock()
	s.stopLocked()
	writeJSON(w, map[string]string{"status": "stopped"})
}

func (s *helperServer) handleStatus(w http.ResponseWriter, r *http.Request) {
	if !isLoopbackRemote(r) {
		http.Error(w, "forbidden", http.StatusForbidden)
		return
	}

	// Startup holds mu while TURN/DTLS/WireGuard bootstrap runs. A health
	// probe must remain responsive or the app mistakes a busy helper for
	// a missing installation.
	if !s.mu.TryLock() {
		writeJSON(w, map[string]string{"status": "busy"})
		return
	}
	defer s.mu.Unlock()
	if s.active == nil {
		writeJSON(w, map[string]string{"status": "stopped"})
		return
	}
	status := map[string]any{
		"status": "started", "interface": s.active.interfaceName,
		"turnServerIP": s.active.turnServerIP,
	}
	if s.active.proxy != nil {
		status["stats"] = s.active.proxy.GetStats()
	} else if s.active.csqtt != nil {
		stats := s.active.csqtt.Stats()
		status["stats"] = map[string]any{
			"tx_bytes": stats.TotalBytesUp, "rx_bytes": stats.TotalBytesDown,
			"active_conns": stats.ActiveWorkers, "total_conns": stats.TargetWorkers,
			"call_url": stats.CallURL,
		}
	}
	writeJSON(w, status)
}

func (s *helperServer) stopLocked() {
	if s.active == nil {
		return
	}
	t := s.active
	s.active = nil

	log.Printf("stopping tunnel interface=%s turn=%s", t.interfaceName, t.turnServerIP)
	if t.proxy != nil {
		t.proxy.StopWithTimeout(2 * time.Second)
	}
	if t.csqtt != nil {
		t.csqtt.Stop()
	}
	if t.device != nil {
		t.device.Close()
	}
	if t.stopMonitor != nil {
		t.stopMonitor()
	}
}

func startTunnel(ctx context.Context, cfg tunnelStartConfiguration) (*activeTunnel, error) {
	if proxy.IsDIONLink(cfg.VKLink) {
		cfg.UseVKCookieAuth = false
		cfg.VKCookieHeader = ""
		cfg.VKCookieExpiry = 0
	}
	if cfg.UseVKCookieAuth && (strings.TrimSpace(cfg.VKCookieHeader) == "" || cfg.VKCookieExpiry <= float64(time.Now().Unix())) {
		return nil, proxy.ErrVKCookieRejected
	}
	proxy.SetVKCookieAuth(cfg.UseVKCookieAuth, cfg.VKCookieHeader, []string{cfg.VKLink})
	if cfg.VKLink == proxy.DIONAutoLink {
		if err := configureHelperDION(cfg.DIONAuthorizationJSON); err != nil {
			return nil, err
		}
	} else {
		proxy.ClearDIONAuthorization()
	}

	switch cfg.TransportMode {
	case "csqtt":
		return startCSQTTTunnel(ctx, cfg)
	case "wdtt":
		return startWDTTTunnel(ctx, cfg)
	case "srtp", "srtpCommunity":
		return startSRTPTunnel(ctx, cfg)
	default:
		return nil, fmt.Errorf("macOS helper does not support transport mode %q", cfg.TransportMode)
	}
}

func startSRTPTunnel(ctx context.Context, cfg tunnelStartConfiguration) (*activeTunnel, error) {
	if strings.TrimSpace(cfg.PeerAddr) == "" {
		return nil, errors.New("peerAddr is empty")
	}
	if strings.TrimSpace(cfg.WGUAPI) == "" {
		return nil, errors.New("WireGuard UAPI config is empty")
	}
	if strings.TrimSpace(cfg.WGAddress) == "" {
		return nil, errors.New("WireGuard interface address is empty")
	}

	defaultGateway, err := currentDefaultGateway()
	if err != nil {
		return nil, fmt.Errorf("read default gateway: %w", err)
	}
	p, err := newSRTPProxy(cfg)
	if err != nil {
		return nil, err
	}

	var tunDevice tun.Device
	var dev *device.Device
	var interfaceName string
	var turnServerIP string
	startSucceeded := false
	defer func() {
		if startSucceeded {
			return
		}
		if dev != nil {
			dev.Close()
		} else if tunDevice != nil {
			tunDevice.Close()
		}
		p.StopWithTimeout(2 * time.Second)
	}()

	helperPath.Store(&helperPathTarget{p: p})
	errCh := make(chan error, 1)
	go func() { errCh <- p.Start() }()
	if err := waitBootstrap(ctx, p, errCh, 120*time.Second); err != nil {
		return nil, fmt.Errorf("SRTP bootstrap: %w", err)
	}
	turnServerIP = p.TURNServerIP()
	if turnServerIP == "" {
		return nil, errors.New("TURN server IP is empty after SRTP bootstrap")
	}

	mtu := cfg.WGMTU
	if mtu <= 0 {
		mtu = 1280
	}
	tunDevice, err = tun.CreateTUN("utun", mtu)
	if err != nil {
		return nil, fmt.Errorf("create SRTP utun: %w", err)
	}
	interfaceName, err = tunDevice.Name()
	if err != nil {
		return nil, fmt.Errorf("read SRTP utun name: %w", err)
	}
	if routes := helperNetwork.Load(); routes != nil {
		if err := routes.SetTunnel(cfg.WGAddress); err != nil {
			return nil, err
		}
	}
	if err := configureInterface(interfaceName, cfg.WGAddress, mtu); err != nil {
		return nil, err
	}

	bind := turnbind.NewTURNBind(p)
	logger := device.NewLogger(device.LogLevelVerbose, "(vbridge-helper/srtp-wireguard) ")
	dev = device.NewDevice(tunDevice, bind, logger)
	tunDevice = nil
	if err := dev.IpcSet(cfg.WGUAPI); err != nil {
		return nil, fmt.Errorf("SRTP wireguard ipc set: %w", err)
	}
	if err := dev.Up(); err != nil {
		return nil, fmt.Errorf("SRTP wireguard up: %w", err)
	}
	if err := waitHelperHandshake(ctx, dev, 30*time.Second); err != nil {
		return nil, err
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	if err := applyRoutes(interfaceName, turnServerIP, defaultGateway); err != nil {
		return nil, err
	}

	if cfg.WGDNS != "" {
		log.Printf("SRTP DNS requested by profile: %s (not applied globally by helper yet)", cfg.WGDNS)
	}
	log.Printf("SRTP tunnel started mode=%s interface=%s address=%s dns=%s mtu=%d turn=%s gateway=%s", cfg.TransportMode, interfaceName, cfg.WGAddress, cfg.WGDNS, mtu, turnServerIP, defaultGateway)
	startSucceeded = true
	return &activeTunnel{
		device:         dev,
		proxy:          p,
		interfaceName:  interfaceName,
		turnServerIP:   turnServerIP,
		defaultGateway: defaultGateway,
	}, nil
}

func startWDTTTunnel(ctx context.Context, cfg tunnelStartConfiguration) (*activeTunnel, error) {
	if cfg.PeerAddr == "" {
		return nil, errors.New("peerAddr is empty")
	}
	if cfg.WDTTPassword == "" {
		return nil, errors.New("wdttPassword is empty")
	}

	proxy.SetForceLegacyCaptcha(!cfg.WDTTUseVKCallsPreflight)
	proxy.SetRuntimeFingerprint(cfg.WDTTFingerprint)
	proxy.SetRuntimeClientIDOnly(cfg.WDTTClientIDMode)

	defaultGateway, err := currentDefaultGateway()
	if err != nil {
		return nil, fmt.Errorf("read default gateway: %w", err)
	}

	p, err := newProxy(cfg)
	if err != nil {
		return nil, err
	}
	var tunDevice tun.Device
	var dev *device.Device
	var interfaceName string
	var turnServerIP string
	startSucceeded := false
	defer func() {
		if startSucceeded {
			return
		}
		if dev != nil {
			dev.Close()
		} else if tunDevice != nil {
			tunDevice.Close()
		}
		p.StopWithTimeout(2 * time.Second)
	}()

	helperPath.Store(&helperPathTarget{p: p})
	errCh := make(chan error, 1)
	go func() {
		errCh <- p.Start()
	}()

	if err := waitBootstrap(ctx, p, errCh, 120*time.Second); err != nil {
		return nil, err
	}

	provision, err := p.WaitWrapAProvision(30 * time.Second)
	if err != nil {
		return nil, fmt.Errorf("wait WDTT provision: %w", err)
	}

	turnServerIP = p.TURNServerIP()
	if turnServerIP == "" {
		return nil, errors.New("TURN server IP is empty after WRAP-A provision")
	}

	mtu := provision.MTU
	if mtu <= 0 {
		mtu = 1280
	}
	tunDevice, err = tun.CreateTUN("utun", mtu)
	if err != nil {
		return nil, fmt.Errorf("create utun: %w", err)
	}

	interfaceName, err = tunDevice.Name()
	if err != nil {
		return nil, fmt.Errorf("read utun name: %w", err)
	}

	if routes := helperNetwork.Load(); routes != nil {
		if err := routes.SetTunnel(provision.Address); err != nil {
			return nil, err
		}
	}
	if err := configureInterface(interfaceName, provision.Address, mtu); err != nil {
		return nil, err
	}

	bind := turnbind.NewTURNBind(p)
	logger := device.NewLogger(device.LogLevelVerbose, "(vbridge-helper/wireguard) ")
	dev = device.NewDevice(tunDevice, bind, logger)
	tunDevice = nil
	if err := dev.IpcSet(provision.UAPIConfig()); err != nil {
		return nil, fmt.Errorf("wireguard ipc set: %w", err)
	}
	if err := dev.Up(); err != nil {
		return nil, fmt.Errorf("wireguard up: %w", err)
	}
	if err := waitHelperHandshake(ctx, dev, 30*time.Second); err != nil {
		return nil, err
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	if err := applyRoutes(interfaceName, turnServerIP, defaultGateway); err != nil {
		return nil, err
	}

	if provision.DNS != "" {
		log.Printf("DNS requested by server: %s (not applied globally by helper yet)", provision.DNS)
	}

	log.Printf("tunnel started interface=%s address=%s dns=%s mtu=%d turn=%s gateway=%s", interfaceName, provision.Address, provision.DNS, mtu, turnServerIP, defaultGateway)
	startSucceeded = true
	return &activeTunnel{
		device:         dev,
		proxy:          p,
		interfaceName:  interfaceName,
		turnServerIP:   turnServerIP,
		defaultGateway: defaultGateway,
	}, nil
}

func startCSQTTTunnel(ctx context.Context, cfg tunnelStartConfiguration) (*activeTunnel, error) {
	if cfg.PeerAddr == "" {
		return nil, errors.New("peerAddr is empty")
	}
	if strings.TrimSpace(cfg.CSQTTPassword) == "" {
		return nil, errors.New("csqttPassword is empty")
	}

	defaultGateway, err := currentDefaultGateway()
	if err != nil {
		return nil, fmt.Errorf("read default gateway: %w", err)
	}

	useMasking := cfg.CSQTTUseMasking
	pcfg := ProxyConfig{
		VKLink:            cfg.VKLink,
		PeerAddr:          cfg.PeerAddr,
		ListenAddr:        cfg.ListenAddr,
		TurnServer:        cfg.TurnHost,
		TurnPort:          cfg.TurnPort,
		UseUDP:            cfg.UseUDP,
		NumConns:          cfg.NValue,
		UseCSQTT:          true,
		CSQTTPassword:     cfg.CSQTTPassword,
		CSQTTWebPort:      cfg.CSQTTWebPort,
		CSQTTClientTag:    cfg.CSQTTClientTag,
		CSQTTExtraThreads: cfg.CSQTTExtraThreads,
		CSQTTUseMasking:   &useMasking,
		DeviceID:          cfg.CSQTTDeviceID,
	}
	if cfg.SeededTURN != nil && strings.TrimSpace(cfg.SeededTURN.Address) != "" {
		pcfg.SeededTURN = cfg.SeededTURN
	}

	runtime, err := newCSQTTRuntime(pcfg)
	if err != nil {
		return nil, err
	}
	helperPath.Store(&helperPathTarget{r: runtime})
	runtime.Start()
	stopSetup := context.AfterFunc(ctx, runtime.cancel)
	defer stopSetup()

	var tunDevice tun.Device
	var interfaceName string
	var turnServerIP string
	startSucceeded := false
	defer func() {
		if startSucceeded {
			return
		}
		if tunDevice != nil {
			_ = tunDevice.Close()
		}
		runtime.Stop()
	}()

	if err := runtime.WaitBootstrap(120 * time.Second); err != nil {
		return nil, fmt.Errorf("CSQTT bootstrap: %w", err)
	}
	provision, err := runtime.WaitProvision(30 * time.Second)
	if err != nil {
		return nil, fmt.Errorf("wait CSQTT provision: %w", err)
	}
	turnServerIP = runtime.TURNServerIP()
	if turnServerIP == "" {
		return nil, errors.New("TURN server IP is empty after CSQTT provision")
	}

	mtu := provision.MTU
	if mtu <= 0 {
		mtu = csqttDefaultMTU
	}
	tunDevice, err = tun.CreateTUN("utun", mtu)
	if err != nil {
		return nil, fmt.Errorf("create CSQTT utun: %w", err)
	}
	interfaceName, err = tunDevice.Name()
	if err != nil {
		return nil, fmt.Errorf("read CSQTT utun name: %w", err)
	}
	if routes := helperNetwork.Load(); routes != nil {
		if err := routes.SetTunnel(provision.Address); err != nil {
			return nil, err
		}
	}
	if err := configureInterface(interfaceName, provision.Address, mtu); err != nil {
		return nil, err
	}

	if err := runtime.attachTUNDevice(tunDevice); err != nil {
		_ = tunDevice.Close()
		return nil, err
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	if err := applyRoutes(interfaceName, turnServerIP, defaultGateway); err != nil {
		return nil, err
	}

	if provision.DNS != "" {
		log.Printf("CSQTT DNS requested by server: %s (not applied globally by helper yet)", provision.DNS)
	}
	log.Printf("CSQTT tunnel started interface=%s address=%s dns=%s mtu=%d turn=%s gateway=%s", interfaceName, provision.Address, provision.DNS, mtu, turnServerIP, defaultGateway)
	startSucceeded = true
	return &activeTunnel{
		csqtt:          runtime,
		interfaceName:  interfaceName,
		turnServerIP:   turnServerIP,
		defaultGateway: defaultGateway,
	}, nil
}

func newProxy(cfg tunnelStartConfiguration) (*proxy.Proxy, error) {
	deviceID, err := persistedDeviceID()
	if err != nil {
		return nil, err
	}

	var seeded *proxy.TURNCreds
	if cfg.SeededTURN != nil && cfg.SeededTURN.Address != "" {
		seeded = cfg.SeededTURN.credentials()
	}

	numConns := cfg.NValue
	if numConns <= 0 {
		numConns = 1
	}

	return proxy.NewProxy(proxy.Config{
		PeerAddr:         cfg.PeerAddr,
		TurnServer:       cfg.TurnHost,
		TurnPort:         cfg.TurnPort,
		VKLink:           cfg.VKLink,
		UseDTLS:          false,
		UseUDP:           cfg.UseUDP,
		UseWrap:          false,
		UseSrtp:          false,
		UseWrapA:         true,
		WrapAPassword:    cfg.WDTTPassword,
		DeviceID:         deviceID,
		NumConns:         numConns,
		CredPoolCooldown: 120 * time.Second,
		SeededTURN:       seeded,
		CredCachePath:    filepath.Join(stateDir, "creds-pool.json"),
	}), nil
}

func newSRTPProxy(cfg tunnelStartConfiguration) (*proxy.Proxy, error) {
	var seeded *proxy.TURNCreds
	if cfg.SeededTURN != nil && strings.TrimSpace(cfg.SeededTURN.Address) != "" {
		seeded = cfg.SeededTURN.credentials()
	}
	wrapKey, err := decodeWrapKey(cfg.TransportMode == "srtpCommunity", cfg.WrapKeyHex)
	if err != nil {
		return nil, fmt.Errorf("SRTP WRAP key: %w", err)
	}
	numConns := cfg.NValue
	if numConns <= 0 {
		numConns = 1
	}
	return proxy.NewProxy(proxy.Config{
		PeerAddr:         cfg.PeerAddr,
		TurnServer:       cfg.TurnHost,
		TurnPort:         cfg.TurnPort,
		VKLink:           cfg.VKLink,
		UseDTLS:          true,
		UseUDP:           cfg.UseUDP,
		UseWrap:          cfg.TransportMode == "srtpCommunity",
		WrapKey:          wrapKey,
		UseSrtp:          cfg.TransportMode == "srtp",
		NumConns:         numConns,
		CredPoolCooldown: 120 * time.Second,
		SeededTURN:       seeded,
		CredCachePath:    filepath.Join(stateDir, "creds-pool.json"),
	}), nil
}

func waitBootstrap(ctx context.Context, p *proxy.Proxy, errCh <-chan error, timeout time.Duration) error {
	done := make(chan error, 1)
	go func() {
		done <- p.WaitBootstrap(timeout)
	}()

	select {
	case err := <-done:
		if err != nil {
			return fmt.Errorf("bootstrap: %w", err)
		}
		return nil
	case err := <-errCh:
		if err != nil {
			return fmt.Errorf("proxy start: %w", err)
		}
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}

func configureInterface(interfaceName, address string, mtu int) error {
	ip, prefix, err := splitCIDR(address)
	if err != nil {
		return err
	}
	netmask := prefixToNetmask(prefix)

	if err := runCommand("ifconfig", interfaceName, "inet", ip, ip, "netmask", netmask, "mtu", strconv.Itoa(mtu), "up"); err != nil {
		return fmt.Errorf("configure %s: %w", interfaceName, err)
	}
	return nil
}

func applyRoutes(interfaceName, turnServerIP, defaultGateway string) error {
	routes := helperNetwork.Load()
	if routes == nil {
		return errors.New("no owned network session")
	}
	// TURNServerIP may contain a relay hostname (notably for DION).
	// Resolve through the existing pre-dial hook before route activation;
	// keep Manager.Pin strict about accepting numeric addresses only.
	if err := proxy.BeforeDialUDP(net.JoinHostPort(turnServerIP, "3478")); err != nil {
		return err
	}
	return routes.Activate(interfaceName)
}

func currentDefaultGateway() (string, error) {
	gateway, err := readHelperGateway()
	return gateway.IP, err
}

func splitCIDR(address string) (string, int, error) {
	ip, ipNet, err := net.ParseCIDR(address)
	if err != nil {
		parsed := net.ParseIP(address)
		if parsed == nil {
			return "", 0, fmt.Errorf("invalid tunnel address %q", address)
		}
		return parsed.String(), 32, nil
	}
	ones, _ := ipNet.Mask.Size()
	return ip.String(), ones, nil
}

func prefixToNetmask(prefix int) string {
	if prefix < 0 {
		prefix = 0
	}
	if prefix > 32 {
		prefix = 32
	}
	var mask uint32
	for i := 0; i < prefix; i++ {
		mask |= 1 << (31 - i)
	}
	return fmt.Sprintf("%d.%d.%d.%d", byte(mask>>24), byte(mask>>16), byte(mask>>8), byte(mask))
}

func persistedDeviceID() (string, error) {
	if err := os.MkdirAll(stateDir, 0o755); err != nil {
		return "", fmt.Errorf("create state dir: %w", err)
	}
	path := filepath.Join(stateDir, "wdtt-device-id")
	if data, err := os.ReadFile(path); err == nil {
		value := strings.TrimSpace(string(data))
		if value != "" {
			return value, nil
		}
	}

	var random [16]byte
	if _, err := rand.Read(random[:]); err != nil {
		return "", fmt.Errorf("generate device id: %w", err)
	}
	value := hex.EncodeToString(random[:])
	if err := os.WriteFile(path, []byte(value+"\n"), 0o644); err != nil {
		return "", fmt.Errorf("write device id: %w", err)
	}
	return value, nil
}

func runCommand(name string, args ...string) error {
	_, err := runNetworkCommand(append([]string{name}, args...))
	return err
}

func isLoopbackRemote(r *http.Request) bool {
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		return false
	}
	ip := net.ParseIP(host)
	return ip != nil && ip.IsLoopback()
}

func writeJSON(w http.ResponseWriter, value any) {
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(value)
}
