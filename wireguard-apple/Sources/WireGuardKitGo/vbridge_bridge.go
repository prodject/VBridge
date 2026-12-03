package main

/*
#include <stdint.h>
#include <stdlib.h>
#include <os/log.h>
#include <mach/mach.h>
#include <mach/task_info.h>

// Set Go runtime knobs BEFORE Go runtime initializes. PacketTunnel has a
// hard ~50 MB jetsam budget on iOS; Swift-side setenv can be too late because
// the linked Go archive may initialize before startTunnel reaches the first
// explicit bridge call.
__attribute__((constructor))
static void configure_go_runtime(void) {
	setenv("GODEBUG", "asyncpreemptoff=1,madvdontneed=1", 1);
	setenv("GOMEMLIMIT", "20MiB", 1);
	setenv("GOGC", "10", 1);
}

// Logging callback type matching wireguard-apple convention
typedef void(*logger_fn_t)(int level, const char *msg);
static void vbridgeCallLogger(void *fn, int level, const char *msg) {
	((logger_fn_t)fn)(level, msg);
}

// Write Go log messages to os_log (visible in Console.app)
static void go_os_log(const char *msg) {
	os_log_t log = os_log_create("com.vkturnproxy.tunnel", "go");
	os_log(log, "%{public}s", msg);
}

// Memory breakdown from Mach task_info(TASK_VM_INFO_DATA). Single
// kernel call returns all fields atomically (same snapshot moment) so
// Go side gets a coherent picture rather than separate calls per
// field. Returns all-zero struct on failure (caller treats as
// unavailable / skips logging).
//
// phys_footprint is the SAME number iOS jetsam evaluates against the
// per-process NE memory budget. The internal/external/reusable/
// compressed breakdown distinguishes Go-side from non-Go memory growth
// — added 2026-05-26 (build 138) after observing phys_footprint
// silently grow 22→50 MB in <50s with no log activity (jetsam at
// 16:26:45), which the Go-only memstats couldn't explain.
typedef struct {
	uint64_t phys_footprint;
	uint64_t internal;
	uint64_t external;
	uint64_t reusable;
	uint64_t compressed;
} go_vm_stats_t;

static go_vm_stats_t go_get_vm_stats(void) {
	task_vm_info_data_t info;
	mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
	go_vm_stats_t r = {0, 0, 0, 0, 0};
	kern_return_t kr = task_info(mach_task_self(), TASK_VM_INFO,
	                             (task_info_t)&info, &count);
	if (kr != KERN_SUCCESS) {
		return r;
	}
	r.phys_footprint = (uint64_t)info.phys_footprint;
	r.internal       = (uint64_t)info.internal;
	r.external       = (uint64_t)info.external;
	r.reusable       = (uint64_t)info.reusable;
	r.compressed     = (uint64_t)info.compressed;
	return r;
}
*/
import "C"

import (
	"context"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"runtime/debug"
	"strings"
	"sync"
	"time"
	"unsafe"

	"golang.org/x/sys/unix"

	"github.com/amnezia-vpn/amneziawg-apple/pkg/proxy"
	"github.com/amnezia-vpn/amneziawg-apple/pkg/turnbind"

	"golang.zx2c4.com/wireguard/device"
	"golang.zx2c4.com/wireguard/tun"
)

// tunnelEntry holds a running tunnel's state.
type tunnelEntry struct {
	device *device.Device
	proxy  *proxy.Proxy
	bind   *turnbind.TURNBind
	csqtt  *csqttRuntime
}

var (
	tunnels   = make(map[int32]*tunnelEntry)
	tunnelsMu sync.Mutex
	nextID    int32 = 1
)

// decodeWrapKey parses the hex string the user typed in Settings into
// the 32-byte key proxy.Config.WrapKey expects. Returns (nil, nil) when
// WRAP isn't requested so the typical no-WRAP setup hits no error path
// at all. Any non-empty error from the operator's input is logged and
// disables WRAP for the session — surfacing that in the extension log
// rather than failing silently inside proxy startup.
//
// Strips ALL whitespace from the input before hex decoding. Users
// frequently paste keys with a leading/trailing space (clipboard
// noise) or with internal spaces grouping the hex digits for
// readability. Both used to fail decoding with "encoding/hex: invalid
// byte: U+0020 ' '" — observed 2026-05-07. Any whitespace inside a
// hex key is unambiguously noise (no legitimate hex digit is whitespace),
// so silently stripping it is safe and correct.
func decodeWrapKey(useWrap bool, hexStr string) ([]byte, error) {
	if !useWrap {
		return nil, nil
	}
	hexStr = strings.Map(func(r rune) rune {
		if r == ' ' || r == '\t' || r == '\n' || r == '\r' {
			return -1
		}
		return r
	}, hexStr)
	if hexStr == "" {
		return nil, fmt.Errorf("WRAP enabled but wrap_key_hex is empty")
	}
	key, err := hex.DecodeString(hexStr)
	if err != nil {
		return nil, fmt.Errorf("wrap_key_hex not valid hex: %w", err)
	}
	if len(key) != 32 {
		return nil, fmt.Errorf("wrap_key_hex decodes to %d bytes (need 32)", len(key))
	}
	return key, nil
}

// Carried in NetworkExtension preferences, including on installations without
// an App Group. Keep all relay addresses returned by the pre-bootstrap probe.
type seededTURNConfig struct {
	Address      string   `json:"address"`
	Addresses    []string `json:"addresses,omitempty"`
	Username     string   `json:"username"`
	Password     string   `json:"password"`
	QuotaKey     string   `json:"quota_key,omitempty"`
	RefreshAfter float64  `json:"refresh_after,omitempty"`
}

func (c *seededTURNConfig) credentials() *proxy.TURNCreds {
	if c == nil || c.Address == "" {
		return nil
	}
	creds := &proxy.TURNCreds{Address: c.Address, Addresses: c.Addresses, Username: c.Username, Password: c.Password, QuotaKey: c.QuotaKey}
	if c.RefreshAfter > 0 {
		creds.RefreshAfter = time.UnixMilli(int64(c.RefreshAfter * 1000))
	}
	return creds
}

// ProxyConfig is the JSON config passed from Swift.
type ProxyConfig struct {
	VKLink     string `json:"vk_link"`
	PeerAddr   string `json:"peer_addr"`
	ListenAddr string `json:"listen_addr,omitempty"`
	TurnServer string `json:"turn_server,omitempty"`
	TurnPort   string `json:"turn_port,omitempty"`
	UseDTLS    bool   `json:"use_dtls"`
	UseUDP     bool   `json:"use_udp"`
	// UseWrap enables the WRAP layer between DTLS and TURN ChannelData
	// (see proxy.Config.UseWrap and pkg/proxy/wrap.go). Requires the
	// peer server to be running cacggghp/vk-turn-proxy with matching
	// -wrap and -wrap-key flags (the upstream WRAP-aware build).
	//
	// NOTE 2026-05-20: WRAP no longer escapes VK's content classifier;
	// new code should set UseSrtp instead (see proxy.Config.UseSrtp).
	UseWrap bool `json:"use_wrap"`
	// WrapKeyHex is the 64-character hex encoding of the 32-byte
	// ChaCha20 shared key. Required when UseWrap is true and must
	// match the server's -wrap-key value exactly.
	WrapKeyHex string `json:"wrap_key_hex"`
	// UseSrtp enables the DTLS+SRTP transport (see pkg/proxy/srtpwrap
	// and proxy.Config.UseSrtp). Requires the peer server to be running
	// anton48/vk-turn-proxy add-server-srtp-layer with the -srtp flag.
	UseSrtp                 bool `json:"use_srtp"`
	NumConns                int  `json:"num_conns,omitempty"`
	CredPoolCooldownSeconds int  `json:"cred_pool_cooldown_seconds,omitempty"`
	// VKHostIPs is a hostname→[]IP map pre-resolved by the main app
	// before startVPNTunnel. The extension can't resolve VK hosts on
	// its own (no usable DNS context until setTunnelNetworkSettings,
	// which we deliberately defer until bootstrap completes), so the
	// main app — which has full network context — does the lookup
	// and hands us all A-records. The dialer (utls.go) tries each IP
	// in order until one accepts the connection, mirroring how the
	// system resolver normally walks an A-record set.
	VKHostIPs map[string][]string `json:"vk_host_ips,omitempty"`

	// SeededTURN, if non-zero, is a pre-fetched TURN credential set
	// from the main app's pre-bootstrap probe (see VBridgeWGProbeVKCreds).
	// When present, the proxy seeds credPool slot 0 with it so the
	// first DTLS+TURN session establishes immediately, without any
	// VK API call (no captcha risk in the .connecting window where
	// the main app would be unable to display a WebView).
	SeededTURN *seededTURNConfig `json:"seeded_turn,omitempty"`

	// ForceLegacyCaptcha, when true, makes GetVKCreds skip the captcha-free VK
	// Calls path so the legacy captchaNotRobot.* solver runs — for on-device
	// testing of the captcha fix (the free path is captcha-free, so the solver
	// never runs otherwise). Driven by an undocumented `forceLegacyCaptcha`
	// backup-JSON field. Default false → no production effect.
	ForceLegacyCaptcha bool `json:"force_legacy_captcha,omitempty"`
	// BrowserFingerprint selects the runtime browser presentation used by the
	// WDTT bootstrap path. Supported values: auto, safari, chrome.
	BrowserFingerprint string `json:"browser_fingerprint,omitempty"`
	// ClientIDOnly limits legacy VK credential minting to a single app_id when
	// set. Empty/default preserves the normal rotation.
	ClientIDOnly string `json:"client_id_only,omitempty"`
	// CredentialCacheMode prevents credentials minted by different auth
	// flows from being reused together. Empty remains legacy anonymous mode.
	CredentialCacheMode string `json:"credential_cache_mode,omitempty"`

	// UseWrapA enables the "SRTP-WRAP-A" 4th transport mode — wire-compatible
	// with amurcanov's proxy-turn-vk-android server (see proxy.Config.UseWrapA
	// + pkg/proxy/wrapa.go + getconf.go). The server provisions WireGuard via
	// GETCONF, so the user enters NO WG keys — only the server address +
	// WrapAPassword. Mutually exclusive with use_srtp / use_dtls. After
	// bootstrap, call VBridgeWGWaitWrapAProvision to fetch the minted WG config.
	UseWrapA bool `json:"use_wrap_a,omitempty"`
	// WrapAPassword is the shared secret: HKDF input for the obfuscation key
	// AND GETCONF authentication. Required when use_wrap_a is true.
	WrapAPassword string `json:"wrap_a_password,omitempty"`
	// DeviceID is the stable per-install identifier sent in GETCONF (the
	// server keys the minted WG device on it). The app should persist one in
	// the App Group; if empty, the proxy generates a per-session UUID.
	DeviceID          string `json:"device_id,omitempty"`
	UseCSQTT          bool   `json:"use_csqtt,omitempty"`
	CSQTTPassword     string `json:"csqtt_password,omitempty"`
	CSQTTWebPort      int    `json:"csqtt_web_port,omitempty"`
	CSQTTClientTag    string `json:"csqtt_client_tag,omitempty"`
	CSQTTExtraThreads int    `json:"csqtt_extra_threads,omitempty"`
	CSQTTUseMasking   *bool  `json:"csqtt_use_masking,omitempty"`
}

// Legacy single-call entry point: starts VK bootstrap AND attaches WireGuard
// in one synchronous step. Retained so existing callers keep working while
// PacketTunnelProvider is migrated to the split flow (VBridgeWGStartVKBootstrap +
// VBridgeWGWaitBootstrapReady + VBridgeWGAttachWireGuard), after which this export can be
// deleted.
//
//export VBridgeWGTurnOnWithTURN
func VBridgeWGTurnOnWithTURN(settings *C.char, tunFd C.int32_t, proxyConfigJSON *C.char) C.int32_t {
	goSettings := C.GoString(settings)
	goProxyJSON := C.GoString(proxyConfigJSON)

	var pcfg ProxyConfig
	if err := json.Unmarshal([]byte(goProxyJSON), &pcfg); err != nil {
		log.Printf("VBridgeWGTurnOnWithTURN: invalid proxy config: %s", err)
		return -1
	}
	if pcfg.NumConns <= 0 {
		pcfg.NumConns = 1
	}

	// Apply pre-resolved VK host IPs (set by main app before startVPNTunnel).
	if len(pcfg.VKHostIPs) > 0 {
		log.Printf("VBridgeWGTurnOnWithTURN: using %d pre-resolved VK host IPs from main app", len(pcfg.VKHostIPs))
		proxy.SetVKHostIPs(pcfg.VKHostIPs)
	}
	proxy.SetForceLegacyCaptcha(pcfg.ForceLegacyCaptcha)
	proxy.SetRuntimeFingerprint(pcfg.BrowserFingerprint)
	proxy.SetRuntimeClientIDOnly(pcfg.ClientIDOnly)

	// Create proxy
	wrapKey, wrapErr := decodeWrapKey(pcfg.UseWrap, pcfg.WrapKeyHex)
	if wrapErr != nil {
		log.Printf("VBridgeWGTurnOnWithTURN: WRAP key invalid: %s — disabling WRAP", wrapErr)
		pcfg.UseWrap = false
	}
	p := proxy.NewProxy(proxy.Config{
		PeerAddr:         pcfg.PeerAddr,
		TurnServer:       pcfg.TurnServer,
		TurnPort:         pcfg.TurnPort,
		VKLink:           pcfg.VKLink,
		UseDTLS:          pcfg.UseDTLS,
		UseUDP:           pcfg.UseUDP,
		UseWrap:          pcfg.UseWrap,
		WrapKey:          wrapKey,
		UseSrtp:          pcfg.UseSrtp,
		UseWrapA:         pcfg.UseWrapA,
		WrapAPassword:    pcfg.WrapAPassword,
		DeviceID:         pcfg.DeviceID,
		NumConns:         pcfg.NumConns,
		CredPoolCooldown: time.Duration(pcfg.CredPoolCooldownSeconds) * time.Second,
	})

	// Create TURN bind
	bind := turnbind.NewTURNBind(p)

	// Create TUN device from file descriptor
	dupFd, err := dupFD(int(tunFd))
	if err != nil {
		log.Printf("VBridgeWGTurnOnWithTURN: dup fd failed: %s", err)
		return -2
	}
	tunFile := os.NewFile(uintptr(dupFd), "/dev/tun")
	tunDev, err := tun.CreateTUNFromFile(tunFile, 0)
	if err != nil {
		tunFile.Close()
		log.Printf("VBridgeWGTurnOnWithTURN: CreateTUNFromFile failed: %s", err)
		return -5
	}

	// Create WireGuard device with our custom bind
	logger := device.NewLogger(device.LogLevelVerbose, "(wireguard-turn) ")
	dev := device.NewDevice(tunDev, bind, logger)

	// Apply UAPI configuration
	if err := dev.IpcSet(goSettings); err != nil {
		log.Printf("VBridgeWGTurnOnWithTURN: IpcSet: %s", err)
		dev.Close()
		return -3
	}

	if err := dev.Up(); err != nil {
		log.Printf("VBridgeWGTurnOnWithTURN: Up: %s", err)
		dev.Close()
		return -4
	}

	tunnelsMu.Lock()
	id := nextID
	nextID++
	tunnels[id] = &tunnelEntry{
		device: dev,
		proxy:  p,
		bind:   bind,
	}
	tunnelsMu.Unlock()

	log.Printf("VBridgeWGTurnOnWithTURN: tunnel %d started", id)
	return C.int32_t(id)
}

// --- APNs-through-tunnel refactor: split entry points ---
//
// The three exports below replace the single synchronous VBridgeWGTurnOnWithTURN
// with a phased startup so Swift can defer setTunnelNetworkSettings until
// after VK bootstrap is done:
//
//   1. VBridgeWGStartVKBootstrap   — kicks off VK API + TURN alloc + DTLS in a
//                             goroutine; returns a handle immediately, no
//                             TUN touched yet.
//   2. VBridgeWGWaitBootstrapReady — blocks up to timeoutMs for the first conn
//                             to have a live DTLS+TURN session.
//   3. VBridgeWGAttachWireGuard    — attaches a WireGuard device to the already-
//                             working proxy, taking over the provided tunFd.
//
// VBridgeWGGetTURNServerIP remains unchanged; call it between steps 2 and 3 to get
// the TURN server IP before updating NEVPNProtocol.serverAddress.
// VBridgeWGTurnOff / VBridgeWGPause / VBridgeWGResume / VBridgeWGSetConfig / VBridgeWGGetStats work on handles
// from either the legacy or split flow — they just look up tunnelEntry.

// Starts VK bootstrap (API call, TURN allocation, DTLS handshake) in a
// background goroutine. Does NOT create a TUN device. Returns a tunnel
// handle immediately, or -1 on immediate config-parse failure.
//
// Observable bootstrap progress via VBridgeWGWaitBootstrapReady: ready=1 once the
// first conn reports a live DTLS+TURN session, timeout=0 if the deadline
// expires, error=-1 on fatal failure before any conn came up. Captcha
// flows remain internal to Proxy — the bootstrap stays "not ready" until
// captcha is solved AND the first conn completes.
//
//export VBridgeWGStartVKBootstrap
func VBridgeWGStartVKBootstrap(proxyConfigJSON *C.char) C.int32_t {
	goProxyJSON := C.GoString(proxyConfigJSON)

	var pcfg ProxyConfig
	if err := json.Unmarshal([]byte(goProxyJSON), &pcfg); err != nil {
		log.Printf("VBridgeWGStartVKBootstrap: invalid proxy config: %s", err)
		return -1
	}
	if pcfg.NumConns <= 0 {
		pcfg.NumConns = 1
	}

	if pcfg.UseCSQTT {
		runtime, err := newCSQTTRuntime(pcfg)
		csqttStartError.Lock()
		csqttStartError.err = err
		csqttStartError.Unlock()
		if err != nil {
			log.Printf("VBridgeWGStartVKBootstrap: invalid CSQTT config: %v", err)
			return -1
		}
		runtime.Start()
		tunnelsMu.Lock()
		id := nextID
		nextID++
		tunnels[id] = &tunnelEntry{csqtt: runtime}
		tunnelsMu.Unlock()
		log.Printf("VBridgeWGStartVKBootstrap: CSQTT tunnel %d bootstrap launched", id)
		return C.int32_t(id)
	}

	// Apply pre-resolved VK host IPs (set by main app before startVPNTunnel).
	if len(pcfg.VKHostIPs) > 0 {
		log.Printf("VBridgeWGStartVKBootstrap: using %d pre-resolved VK host IPs from main app", len(pcfg.VKHostIPs))
		proxy.SetVKHostIPs(pcfg.VKHostIPs)
	}
	proxy.SetForceLegacyCaptcha(pcfg.ForceLegacyCaptcha)
	proxy.SetRuntimeFingerprint(pcfg.BrowserFingerprint)
	proxy.SetRuntimeClientIDOnly(pcfg.ClientIDOnly)

	// Seeded TURN creds from main app's pre-bootstrap captcha flow (optional).
	var seededTURN *proxy.TURNCreds
	if pcfg.SeededTURN != nil && pcfg.SeededTURN.Address != "" {
		seededTURN = pcfg.SeededTURN.credentials()
		log.Printf("VBridgeWGStartVKBootstrap: using pre-fetched TURN creds (addr=%s)", seededTURN.Address)
	}

	// Derive cred-cache path from logFilePath (already pointing into the
	// App Group container). Same directory, fixed filename. If logging
	// wasn't configured (logFilePath == ""), persistence is silently
	// disabled — credPool will treat empty path as "no persist".
	var credCachePath string
	if logFilePath != "" {
		credCachePath = filepath.Join(filepath.Dir(logFilePath), "creds-pool.json")
	}

	wrapKey, wrapErr := decodeWrapKey(pcfg.UseWrap, pcfg.WrapKeyHex)
	if wrapErr != nil {
		log.Printf("VBridgeWGStartVKBootstrap: WRAP key invalid: %s — disabling WRAP", wrapErr)
		pcfg.UseWrap = false
	}
	p := proxy.NewProxy(proxy.Config{
		PeerAddr:         pcfg.PeerAddr,
		TurnServer:       pcfg.TurnServer,
		TurnPort:         pcfg.TurnPort,
		VKLink:           pcfg.VKLink,
		UseDTLS:          pcfg.UseDTLS,
		UseUDP:           pcfg.UseUDP,
		UseWrap:          pcfg.UseWrap,
		WrapKey:          wrapKey,
		UseSrtp:          pcfg.UseSrtp,
		UseWrapA:         pcfg.UseWrapA,
		WrapAPassword:    pcfg.WrapAPassword,
		DeviceID:         pcfg.DeviceID,
		NumConns:         pcfg.NumConns,
		CredPoolCooldown: time.Duration(pcfg.CredPoolCooldownSeconds) * time.Second,
		SeededTURN:       seededTURN,
		CredCachePath:    credCachePath,
		CredCacheMode:    pcfg.CredentialCacheMode,
	})

	// Proxy.Start blocks until the first conn is ready or a fatal error
	// occurs; run it in a goroutine so this export returns immediately.
	// Start() already signals bootstrapDoneCh with the outcome.
	go func() {
		// Pre-bootstrap path: with seeded TURN creds the very first
		// conn would otherwise try its DTLS handshake within ~5ms of
		// extension launch, racing with iOS still applying the VPN
		// network policy on .connecting transition. The kernel kills
		// the UDP socket mid-handshake ("use of closed network
		// connection"), DTLS times out 30s later, tunnel fails.
		// Without seeded creds the extension's own VK API fetch takes
		// 1-3s and provides this delay implicitly. Add an explicit
		// 1.5s settle delay when we skipped that fetch.
		if seededTURN != nil {
			log.Printf("VBridgeWGStartVKBootstrap: seeded-TURN path — sleeping 1.5s before first DTLS to let iOS network policy settle")
			time.Sleep(1500 * time.Millisecond)
		}
		if err := p.Start(); err != nil {
			log.Printf("VBridgeWGStartVKBootstrap: proxy.Start failed: %v", err)
			// Proxy.Start already called signalBootstrapDone(err), so
			// VBridgeWGWaitBootstrapReady will wake up with the error.
		}
	}()

	tunnelsMu.Lock()
	id := nextID
	nextID++
	tunnels[id] = &tunnelEntry{
		proxy: p,
		// device and bind stay nil until VBridgeWGAttachWireGuard.
	}
	tunnelsMu.Unlock()

	log.Printf("VBridgeWGStartVKBootstrap: tunnel %d bootstrap goroutine launched", id)
	return C.int32_t(id)
}

// Blocks up to timeoutMs waiting for VK bootstrap to report ready. Returns:
//
//	 1  → first conn established a live DTLS+TURN session
//	 0  → timeout (bootstrap still in progress; try again or give up)
//	-1  → fatal error before any conn came up, or tunnel handle not found
//
// Safe to call multiple times; the internal signal is replayed so later
// callers see the same outcome.
//
//export VBridgeWGWaitBootstrapReady
func VBridgeWGWaitBootstrapReady(tunnelHandle C.int32_t, timeoutMs C.int32_t) C.int32_t {
	id := int32(tunnelHandle)
	tunnelsMu.Lock()
	entry, ok := tunnels[id]
	tunnelsMu.Unlock()

	if !ok {
		log.Printf("VBridgeWGWaitBootstrapReady: tunnel %d not found", id)
		return -1
	}

	timeout := time.Duration(int64(timeoutMs)) * time.Millisecond
	if entry.csqtt != nil {
		startedAt := time.Now()
		log.Printf("VBridgeWGWaitBootstrapReady: tunnel %d csqtt wait start timeout=%s", id, timeout)
		err := entry.csqtt.WaitBootstrap(timeout)
		if err == nil {
			log.Printf("VBridgeWGWaitBootstrapReady: tunnel %d csqtt ready after %s", id, time.Since(startedAt).Round(10*time.Millisecond))
			return 1
		}
		if strings.Contains(err.Error(), "timeout") {
			log.Printf("VBridgeWGWaitBootstrapReady: tunnel %d csqtt timeout after %s (waited %s)", id, timeout, time.Since(startedAt).Round(10*time.Millisecond))
			return 0
		}
		log.Printf("VBridgeWGWaitBootstrapReady: tunnel %d csqtt failed after %s: %v", id, time.Since(startedAt).Round(10*time.Millisecond), err)
		return -1
	}
	err := entry.proxy.WaitBootstrap(timeout)
	if err == nil {
		log.Printf("VBridgeWGWaitBootstrapReady: tunnel %d ready", id)
		return 1
	}

	// Differentiate timeout from fatal error — callers (Swift) may want to
	// retry on timeout but fail-fast on error.
	if strings.Contains(err.Error(), "bootstrap timeout") {
		log.Printf("VBridgeWGWaitBootstrapReady: tunnel %d timeout after %s", id, timeout)
		return 0
	}
	log.Printf("VBridgeWGWaitBootstrapReady: tunnel %d failed: %v", id, err)
	return -1
}

//export VBridgeWGGetBootstrapError
func VBridgeWGGetBootstrapError(tunnelHandle C.int32_t) *C.char {
	return C.CString(bootstrapErrorText(int32(tunnelHandle)))
}

func bootstrapErrorText(handle int32) string {
	tunnelsMu.Lock()
	entry := tunnels[handle]
	tunnelsMu.Unlock()
	if entry != nil && entry.proxy != nil {
		return entry.proxy.BootstrapErrorText()
	}
	return csqttErrorText(handle)
}

// Attaches a WireGuard device to an already-bootstrapped proxy. The caller
// is expected to have observed VBridgeWGWaitBootstrapReady return 1 first (so the
// first TURN conn is live). Creates the TUN from tunFd, wires it to a
// TURNBind over the proxy, applies the UAPI config, and brings the device up.
//
// Returns 1 on success, -1 if tunnel handle not found, -2 if a device is
// already attached, or a negative code in -3..-6 for each setup step.
//
//export VBridgeWGAttachWireGuard
func VBridgeWGAttachWireGuard(tunnelHandle C.int32_t, wgConfigSettings *C.char, tunFd C.int32_t) C.int32_t {
	id := int32(tunnelHandle)
	tunnelsMu.Lock()
	entry, ok := tunnels[id]
	tunnelsMu.Unlock()

	if !ok {
		log.Printf("VBridgeWGAttachWireGuard: tunnel %d not found", id)
		return -1
	}
	if entry.device != nil {
		log.Printf("VBridgeWGAttachWireGuard: tunnel %d already has a WG device attached", id)
		return -2
	}

	goSettings := C.GoString(wgConfigSettings)

	// TURNBind pumps WG packets into/out of the already-started proxy.
	// Proxy.Start() is idempotent, so when WireGuard calls TURNBind.Open()
	// inside dev.Up() below, the second Start() is a no-op.
	bind := turnbind.NewTURNBind(entry.proxy)

	dupFd, err := dupFD(int(tunFd))
	if err != nil {
		log.Printf("VBridgeWGAttachWireGuard: dup fd failed: %s", err)
		return -3
	}
	tunFile := os.NewFile(uintptr(dupFd), "/dev/tun")
	tunDev, err := tun.CreateTUNFromFile(tunFile, 0)
	if err != nil {
		tunFile.Close()
		log.Printf("VBridgeWGAttachWireGuard: CreateTUNFromFile failed: %s", err)
		return -4
	}

	logger := device.NewLogger(device.LogLevelVerbose, "(wireguard-turn) ")
	dev := device.NewDevice(tunDev, bind, logger)

	if err := dev.IpcSet(goSettings); err != nil {
		log.Printf("VBridgeWGAttachWireGuard: IpcSet: %s", err)
		dev.Close()
		return -5
	}
	if err := dev.Up(); err != nil {
		log.Printf("VBridgeWGAttachWireGuard: Up: %s", err)
		dev.Close()
		return -6
	}

	tunnelsMu.Lock()
	// Re-check under lock in case two attaches raced.
	if entry.device != nil {
		tunnelsMu.Unlock()
		log.Printf("VBridgeWGAttachWireGuard: tunnel %d raced — tearing down our device", id)
		dev.Close()
		return -2
	}
	entry.device = dev
	entry.bind = bind
	tunnelsMu.Unlock()

	log.Printf("VBridgeWGAttachWireGuard: tunnel %d WireGuard attached", id)
	return 1
}

//export VBridgeWGTurnOff
func VBridgeWGTurnOff(tunnelHandle C.int32_t) {
	id := int32(tunnelHandle)
	tunnelsMu.Lock()
	entry, ok := tunnels[id]
	delete(tunnels, id)
	tunnelsMu.Unlock()

	if !ok {
		return
	}

	started := time.Now()
	hasDevice := entry.device != nil
	hasProxy := entry.proxy != nil
	hasCSQTT := entry.csqtt != nil
	log.Printf("VBridgeWGTurnOff: tunnel %d stopping (device=%v proxy=%v csqtt=%v)", id, hasDevice, hasProxy, hasCSQTT)

	// Order matters: stop proxy FIRST, device SECOND.
	//
	// Build 56 attempted "device.Close then proxy.StopWithTimeout" —
	// observed in vpn.wifi.3.log 2026-05-08 to never reach the
	// proxy.StopWithTimeout call: device.Close() blocked indefinitely
	// while proxy goroutines kept running ("proxy: session ended" lines
	// continued for the full 20 seconds of iOS' NESMVPNSessionStateStopping
	// timeout). Hypothesis: WG device.Close holds device.state.Lock and
	// waits in device.state.stopping.Wait() / tun.Close() for some
	// goroutine that, in turn, is blocked on proxy I/O — proxy keeps
	// reading/writing TUN until its ctx is cancelled. Classic deadlock:
	// WG waits proxy → proxy waits WG.
	//
	// By cancelling proxy first, its goroutines bail out, release their
	// hold on TUN read/write, and device.Close can complete cleanly.
	// Proxy.StopWithTimeout(2s) is the safety net — if some goroutine
	// won't exit promptly, we still proceed; the Go runtime reaps
	// leftovers when iOS terminates the extension after stopTunnel
	// returns its completionHandler.
	if hasProxy {
		ps := time.Now()
		entry.proxy.StopWithTimeout(2 * time.Second)
		log.Printf("VBridgeWGTurnOff: tunnel %d proxy.Stop took %s", id, time.Since(ps).Round(time.Millisecond))
	}
	if hasCSQTT {
		cs := time.Now()
		entry.csqtt.Stop()
		log.Printf("VBridgeWGTurnOff: tunnel %d csqtt.Stop took %s", id, time.Since(cs).Round(time.Millisecond))
	}
	if hasDevice {
		ds := time.Now()
		entry.device.Close()
		log.Printf("VBridgeWGTurnOff: tunnel %d device.Close took %s", id, time.Since(ds).Round(time.Millisecond))
	}
	log.Printf("VBridgeWGTurnOff: tunnel %d stopped (total %s)", id, time.Since(started).Round(time.Millisecond))
}

//export VBridgeWGSetConfig
func VBridgeWGSetConfig(tunnelHandle C.int32_t, settings *C.char) C.int64_t {
	id := int32(tunnelHandle)
	tunnelsMu.Lock()
	entry, ok := tunnels[id]
	tunnelsMu.Unlock()

	if !ok {
		return -1
	}
	if entry.device == nil {
		log.Printf("VBridgeWGSetConfig: tunnel %d has no WG device yet (call VBridgeWGAttachWireGuard first)", id)
		return -3
	}

	goSettings := C.GoString(settings)
	if err := entry.device.IpcSet(goSettings); err != nil {
		log.Printf("VBridgeWGSetConfig: %s", err)
		return -2
	}
	return 0
}

//export VBridgeWGGetConfig
func VBridgeWGGetConfig(tunnelHandle C.int32_t) *C.char {
	id := int32(tunnelHandle)
	tunnelsMu.Lock()
	entry, ok := tunnels[id]
	tunnelsMu.Unlock()

	if !ok {
		return C.CString("")
	}
	if entry.device == nil {
		return C.CString("")
	}

	settings, err := entry.device.IpcGet()
	if err != nil {
		return C.CString("")
	}
	return C.CString(settings)
}

//export VBridgeWGGetTURNServerIP
func VBridgeWGGetTURNServerIP(tunnelHandle C.int32_t) *C.char {
	id := int32(tunnelHandle)
	tunnelsMu.Lock()
	entry, ok := tunnels[id]
	tunnelsMu.Unlock()

	if !ok {
		return C.CString("")
	}
	if entry.csqtt != nil {
		return C.CString(entry.csqtt.TURNServerIP())
	}
	return C.CString(entry.proxy.TURNServerIP())
}

// For the SRTP-WRAP-A mode (use_wrap_a=true): blocks up to timeoutMs for the
// server to mint our WireGuard config via GETCONF over the WRAP-A transport,
// then returns it as JSON:
//
//	{"private_key_hex","peer_public_key_hex","address","dns","mtu",
//	 "keepalive_sec","uapi"}
//
// where "uapi" is the ready-to-IpcSet WireGuard config (server-minted keys +
// a fake loopback endpoint our turnbind ignores). The Swift side uses
// address/dns/mtu to build the NEPacketTunnelNetworkSettings and passes "uapi"
// to VBridgeWGAttachWireGuard. Returns "" on timeout / error / when the tunnel is not
// in WRAP-A mode. Call this AFTER VBridgeWGWaitBootstrapReady returns 1.
//
//export VBridgeWGWaitWrapAProvision
func VBridgeWGWaitWrapAProvision(tunnelHandle C.int32_t, timeoutMs C.int32_t) *C.char {
	id := int32(tunnelHandle)
	tunnelsMu.Lock()
	entry, ok := tunnels[id]
	tunnelsMu.Unlock()
	if !ok {
		log.Printf("VBridgeWGWaitWrapAProvision: tunnel %d not found", id)
		return C.CString("")
	}

	timeout := time.Duration(int64(timeoutMs)) * time.Millisecond
	prov, err := entry.proxy.WaitWrapAProvision(timeout)
	if err != nil {
		log.Printf("VBridgeWGWaitWrapAProvision: tunnel %d: %v", id, err)
		return C.CString("")
	}

	out := struct {
		PrivateKeyHex    string `json:"private_key_hex"`
		PeerPublicKeyHex string `json:"peer_public_key_hex"`
		Address          string `json:"address"`
		DNS              string `json:"dns"`
		MTU              int    `json:"mtu"`
		KeepaliveSec     int    `json:"keepalive_sec"`
		UAPI             string `json:"uapi"`
	}{
		PrivateKeyHex:    prov.PrivateKeyHex,
		PeerPublicKeyHex: prov.PeerPublicKeyHex,
		Address:          prov.Address,
		DNS:              prov.DNS,
		MTU:              prov.MTU,
		KeepaliveSec:     prov.KeepaliveSec,
		UAPI:             prov.UAPIConfig(),
	}
	data, err := json.Marshal(out)
	if err != nil {
		log.Printf("VBridgeWGWaitWrapAProvision: tunnel %d marshal: %v", id, err)
		return C.CString("")
	}
	return C.CString(string(data))
}

//export VBridgeWGGetStats
func VBridgeWGGetStats(tunnelHandle C.int32_t) *C.char {
	id := int32(tunnelHandle)
	tunnelsMu.Lock()
	entry, ok := tunnels[id]
	tunnelsMu.Unlock()

	if !ok {
		return C.CString("{}")
	}
	if entry.csqtt != nil {
		data, err := json.Marshal(entry.csqtt.Stats())
		if err != nil {
			return C.CString("{}")
		}
		return C.CString(string(data))
	}

	stats := entry.proxy.GetStats()
	data, err := json.Marshal(stats)
	if err != nil {
		return C.CString("{}")
	}
	return C.CString(string(data))
}

//export VBridgeWGPause
func VBridgeWGPause(tunnelHandle C.int32_t) {
	id := int32(tunnelHandle)
	tunnelsMu.Lock()
	entry, ok := tunnels[id]
	tunnelsMu.Unlock()

	if !ok || entry.proxy == nil {
		return
	}

	log.Printf("VBridgeWGPause: pausing tunnel %d", id)
	entry.proxy.Pause()
}

//export VBridgeWGResume
func VBridgeWGResume(tunnelHandle C.int32_t) {
	id := int32(tunnelHandle)
	tunnelsMu.Lock()
	entry, ok := tunnels[id]
	tunnelsMu.Unlock()

	if !ok || entry.proxy == nil {
		return
	}

	log.Printf("VBridgeWGResume: resuming tunnel %d", id)
	entry.proxy.Resume()
}

//export VBridgeWGWakeHealthCheck
func VBridgeWGWakeHealthCheck(tunnelHandle C.int32_t) {
	id := int32(tunnelHandle)
	tunnelsMu.Lock()
	entry, ok := tunnels[id]
	tunnelsMu.Unlock()

	if !ok {
		return
	}

	if entry.csqtt != nil {
		entry.csqtt.WakeHealthCheck()
	} else if entry.proxy != nil {
		entry.proxy.WakeHealthCheck()
	}
}

// Pre-emptive saturation marking on iOS network-path change. Called
// from Swift's NWPathMonitor pathUpdateHandler after dedup. For each
// pool slot with active>0 OR lastUsedAt within ~10 min, marks the slot
// VK-saturated immediately instead of waiting for the next allocate
// attempt to hit 486 (which fires ~0.4-1s later anyway per build 69
// empirical test). Saves the 486 retry burst, routes fresh conns
// straight to the reserve slots.
//
// History: this was originally proposed alongside pre-emptive
// Refresh(0) ("Fix B"). Refresh(0) was empirically disproved 2026-05-10
// (VK ignores it — quota release is timer-bound to server-side 600s
// lifetime). This pre-emptive marking is what remains — it doesn't try
// to make VK release quota, it just stops US from wasting attempts on
// slots we already know are quota-locked.
//
// See evaluated_alternatives_pre_emptive_refresh.md for the empirical
// disproof of the Refresh(0) approach.
//
//export VBridgeWGPathChanged
func VBridgeWGPathChanged(tunnelHandle C.int32_t) {
	id := int32(tunnelHandle)
	tunnelsMu.Lock()
	entry, ok := tunnels[id]
	tunnelsMu.Unlock()

	if !ok {
		return
	}

	if entry.csqtt != nil {
		entry.csqtt.OnPathChange()
	} else if entry.proxy != nil {
		entry.proxy.OnPathChange()
	}
}

// Pause-only path event handler. Called from Swift's NWPathMonitor on
// satisfied events with iface=other (which empirically means our own TUN
// device becoming os-default during the brief recursive-routing window
// between physical interface changes). Unlike VBridgeWGPathChanged, this does
// NOT trigger smart-pause re-marking — there's no new active state to
// mark, the previous physical-iface unsatisfied event already handled
// that. Instead this extends the pause-acquire window (currently 5s) so
// conns don't acquire fresh slots during the misleading "recovery"
// state.
//
// Without this, the 500ms pause from the previous unsatisfied event
// expires before the real new physical iface arrives (~3s gap observed
// in vpn.over24h.log 2026-05-13 15:26 outage), allowing conns to acquire
// slots that will then host dead allocations + 486 cascade.
//
// See Proxy.OnPathTransition + credPool.ExtendPauseAcquireForTransition
// for full rationale.
//
//export VBridgeWGPathInTransition
func VBridgeWGPathInTransition(tunnelHandle C.int32_t) {
	id := int32(tunnelHandle)
	tunnelsMu.Lock()
	entry, ok := tunnels[id]
	tunnelsMu.Unlock()

	if !ok || entry.proxy == nil {
		return
	}

	entry.proxy.OnPathTransition()
}

// Triggers a one-shot pathstats log line. Called by Swift's NWPathMonitor
// handler on every path transition so transient interfaces (e.g. cellular
// briefly visited during a wifi-cellular-wifi handover) appear in the
// pathstats log stream — the periodic 60s ticker can sample at most one
// state per minute and misses sub-minute transitions. The label argument
// is appended to "pathstats <label>" so the caller can mark each snapshot
// (e.g. "wifi-satisfied", "cellular-satisfied").
//
//export VBridgeWGLogPathSnapshot
func VBridgeWGLogPathSnapshot(tunnelHandle C.int32_t, label *C.char) {
	id := int32(tunnelHandle)
	tunnelsMu.Lock()
	entry, ok := tunnels[id]
	tunnelsMu.Unlock()

	if !ok || entry.proxy == nil {
		return
	}

	entry.proxy.LogPathSnapshot(C.GoString(label))
}

//export VBridgeWGSolveCaptcha
func VBridgeWGSolveCaptcha(tunnelHandle C.int32_t, answer *C.char) {
	id := int32(tunnelHandle)
	tunnelsMu.Lock()
	entry, ok := tunnels[id]
	tunnelsMu.Unlock()

	if !ok {
		return
	}

	goAnswer := C.GoString(answer)
	log.Printf("VBridgeWGSolveCaptcha: tunnel %d, answer length=%d", id, len(goAnswer))
	entry.proxy.SolveCaptcha(goAnswer)
}

//export VBridgeWGRefreshCaptchaURL
func VBridgeWGRefreshCaptchaURL(tunnelHandle C.int32_t) *C.char {
	id := int32(tunnelHandle)
	tunnelsMu.Lock()
	entry, ok := tunnels[id]
	tunnelsMu.Unlock()

	if !ok {
		return C.CString("")
	}

	freshURL := entry.proxy.RefreshCaptchaURL()
	return C.CString(freshURL)
}

// VBridgeWGProbeVKCreds runs one round of GetVKCreds from the main app's process,
// outside any tunnel session. Used by the pre-bootstrap captcha flow to
// pre-solve VK captcha before startVPNTunnel — Step 4's deferred-tunnel-
// settings architecture means the main app loses kernel-level network
// access the moment startVPNTunnel is called, so any captcha encountered
// after that has nowhere to go (extension can't show UI; main app can't
// reach VK to render the WebView). Solving captcha here, while the main
// app still has full network, avoids the deadlock.
//
// Inputs (all C strings; "" / 0 mean "not provided"):
//
//	linkID, vkHostIPsJSON         — required
//	savedSID, savedKey, savedTs,
//	savedAttempt, savedToken1,
//	savedClientID                 — set on retry after the user solved
//	                                the captcha in a WebView; the entire
//	                                tuple is reused as-is to retry step2.
//
// Returns a malloc'd C string with one of these JSON shapes; caller frees:
//
//	{"status":"ok","success_token":"...","saved_token1":"...","client_id":"...",
//	 "turn_address":"host:port","turn_username":"...","turn_password":"..."}
//	{"status":"captcha","captcha_url":"...","sid":"...","ts":...,
//	 "attempt":...,"token1":"...","client_id":"...","is_rate_limit":false}
//	{"status":"error","message":"..."}
//
//export VBridgeWGValidateVKSession
func VBridgeWGValidateVKSession(header *C.char) C.int32_t {
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	err := proxy.ValidateVKCookieSession(ctx, C.GoString(header))
	if err == nil {
		return 1
	}
	if errors.Is(err, proxy.ErrVKCookieRejected) {
		return 0
	}
	return -1
}

//export VBridgeWGGetVKAuthError
func VBridgeWGGetVKAuthError() *C.char { return C.CString(proxy.VKCookieAuthError()) }

//export VBridgeWGSetVKCookieAuth
func VBridgeWGSetVKCookieAuth(enabled C.int32_t, header, linksJSON *C.char) {
	var links []string
	if linksJSON != nil {
		_ = json.Unmarshal([]byte(C.GoString(linksJSON)), &links)
	}
	proxy.SetVKCookieAuth(enabled != 0, C.GoString(header), links)
}

//export VBridgeWGProbeVKCreds
func VBridgeWGProbeVKCreds(linkID, vkHostIPsJSON, savedSID, savedKey, savedToken1, savedClientID *C.char, savedTs, savedAttempt C.double) *C.char {
	gLinkID := C.GoString(linkID)
	gHostIPsJSON := C.GoString(vkHostIPsJSON)
	gSavedSID := C.GoString(savedSID)
	gSavedKey := C.GoString(savedKey)
	gSavedToken1 := C.GoString(savedToken1)
	gSavedClientID := C.GoString(savedClientID)

	// Apply pre-resolved VK host IPs — same as we do in VBridgeWGStartVKBootstrap,
	// since the probe happens in the same extension process and the dialer
	// (utls.go) reads from package-level state.
	if gHostIPsJSON != "" {
		var hostIPs map[string][]string
		if err := json.Unmarshal([]byte(gHostIPsJSON), &hostIPs); err == nil {
			proxy.SetVKHostIPs(hostIPs)
			log.Printf("VBridgeWGProbeVKCreds: applied %d pre-resolved VK host IPs", len(hostIPs))
		}
	}

	resp := map[string]interface{}{}
	creds, err := proxy.GetVKCreds(gLinkID, nil, gSavedSID, gSavedKey, float64(savedTs), float64(savedAttempt), gSavedToken1, gSavedClientID)
	if err != nil {
		if errors.Is(err, proxy.ErrVKCookieRejected) {
			resp["status"] = "error"
			resp["auth_required"] = true
			resp["message"] = "Saved VK session rejected. Sign in to VK again."
		} else if cerr, ok := err.(*proxy.CaptchaRequiredError); ok {
			resp["status"] = "captcha"
			resp["captcha_url"] = cerr.ImageURL
			resp["sid"] = cerr.SID
			resp["ts"] = cerr.CaptchaTs
			resp["attempt"] = cerr.CaptchaAttempt
			resp["token1"] = cerr.Token1
			resp["client_id"] = cerr.ClientID
			resp["is_rate_limit"] = cerr.IsRateLimit
		} else if unavailable, ok := err.(*proxy.CallUnavailableError); ok {
			resp["status"] = "error"
			resp["message"] = unavailable.Message
			resp["call_unavailable"] = true
			resp["code"] = unavailable.Code
		} else {
			resp["status"] = "error"
			resp["message"] = err.Error()
		}
	} else {
		resp["status"] = "ok"
		resp["turn_address"] = creds.Address
		resp["turn_addresses"] = creds.Addresses
		resp["turn_username"] = creds.Username
		resp["turn_password"] = creds.Password
		if creds.QuotaKey != "" {
			resp["quota_key"] = creds.QuotaKey
		}
		if !creds.RefreshAfter.IsZero() {
			resp["refresh_after"] = float64(creds.RefreshAfter.UnixMilli()) / 1000
		}
	}

	out, mErr := json.Marshal(resp)
	if mErr != nil {
		out = []byte(fmt.Sprintf(`{"status":"error","message":"marshal failed: %s"}`, mErr.Error()))
	}
	return C.CString(string(out))
}

//export VBridgeWGVersion
func VBridgeWGVersion() *C.char {
	return C.CString("0.1.0-turn")
}

//export VBridgeWGSetLogger
func VBridgeWGSetLogger(loggerFn unsafe.Pointer) {
	if loggerFn == nil {
		return
	}
	log.SetOutput(&clogWriter{fn: loggerFn})
}

type clogWriter struct {
	fn unsafe.Pointer
}

func (w *clogWriter) Write(p []byte) (int, error) {
	msg := C.CString(string(p))
	defer C.free(unsafe.Pointer(msg))
	C.vbridgeCallLogger(w.fn, 0, msg)
	return len(p), nil
}

func dupFD(fd int) (int, error) {
	return unix.Dup(fd)
}

// --- Shared log file support (fully async, zero impact on caller timing) ---

var (
	logFileMu   sync.Mutex
	logFilePath string
	logChan     chan string
	logDropMu   sync.Mutex
	logDrops    int
)

func writeLogLineDirect(line string) {
	logFileMu.Lock()
	p := logFilePath
	logFileMu.Unlock()
	if p == "" {
		return
	}
	f, err := os.OpenFile(p, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o644)
	if err != nil {
		return
	}
	_, _ = f.WriteString(line)
	_ = f.Close()
}

func queueLogLine(line string) {
	select {
	case logChan <- line:
		return
	default:
	}

	// Under bursty runtime logging the old non-blocking send silently dropped
	// the exact proxy/runtime lines we need for post-mortem diagnosis. Preserve
	// the overflowing line via a direct append and keep a lightweight counter so
	// the export shows that async logging was saturated.
	writeLogLineDirect(line)

	logDropMu.Lock()
	logDrops++
	drops := logDrops
	logDropMu.Unlock()

	if drops == 1 || drops%100 == 0 {
		now := time.Now()
		if goTZ != nil {
			now = now.In(goTZ)
		}
		ts := now.Format("15:04:05.000000")
		writeLogLineDirect(fmt.Sprintf("[Go] %s log-writer overflow: %d lines fell back to direct append\n", ts, drops))
	}
}

func startLogWriter() {
	logChan = make(chan string, 4096)
	go func() {
		// Buffer messages locally until logFilePath is set by Swift via
		// VBridgeWGSetLogFilePath. Without this, init()-time log calls (the
		// GOMEMLIMIT line, the FreeOSMemory scheduled-periodic line,
		// etc.) hit a race: if this writer goroutine is scheduled
		// BEFORE VBridgeWGSetLogFilePath's body runs, p == "" and the
		// messages are silently dropped. Empirically this race fired
		// inconsistently — build 130 captured the GOMEMLIMIT line, build
		// 131 did not, with no code changes affecting the writer.
		//
		// Buffer cap at 1000 lines prevents unbounded growth in case
		// VBridgeWGSetLogFilePath is never called (e.g., in tests or some
		// failure mode). Init() typically emits a handful of lines so
		// 1000 is generous.
		var pending []string
		const pendingCap = 1000
		for line := range logChan {
			logFileMu.Lock()
			p := logFilePath
			logFileMu.Unlock()
			if p == "" {
				if len(pending) < pendingCap {
					pending = append(pending, line)
				}
				continue
			}
			f, err := os.OpenFile(p, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0644)
			if err != nil {
				continue
			}
			// Flush any buffered init()-time messages first, in order.
			for _, prev := range pending {
				f.WriteString(prev)
			}
			pending = nil
			f.WriteString(line)
			// Batch-drain (build 154): write any further already-queued lines
			// within this SAME open, so a bootstrap burst (hundreds of
			// lines/sec) doesn't pay an open+close syscall per line. The
			// previous per-line open/close couldn't drain logChan fast enough,
			// the buffer (512) filled, and the NON-blocking osLogWriter sender
			// silently dropped the overflow — losing most file logs under load
			// while os_log (USB) still got everything. Reopening per BATCH (not
			// holding the handle across iterations) stays correct across the
			// Swift-side rotation rename (vpn.log → vpn.log.1).
		drain:
			for {
				select {
				case more := <-logChan:
					f.WriteString(more)
				default:
					break drain
				}
			}
			f.Close()
		}
	}()
}

//export VBridgeWGSetLogFilePath
func VBridgeWGSetLogFilePath(path *C.char) {
	p := C.GoString(path)
	logFileMu.Lock()
	logFilePath = p
	logFileMu.Unlock()
	log.Printf("VBridgeWGSetLogFilePath: %s", p)

	// Side-effect: derive companion paths in the same App Group container.
	// Both main app (VBridgeWGProbeVKCreds path) and extension (VBridgeWGStartVKBootstrap
	// path) call VBridgeWGSetLogFilePath at startup with the same App Group dir,
	// so each process sees the captured browser profile cache the main
	// app's CaptchaWKWebView writes into vk_profile.json. Empty path
	// disables — solveCaptchaPoW silently falls back to generated fp.
	if p != "" {
		profilePath := filepath.Join(filepath.Dir(p), "vk_profile.json")
		proxy.SetVKProfilePath(profilePath)
		log.Printf("VBridgeWGSetLogFilePath: vk_profile.json path = %s", profilePath)

		// Redirect this process's stderr to the SAME vpn.log file that
		// SharedLogger writes to. Rationale: our normal log.Printf path
		// uses osLogWriter (doesn't touch stderr), so the only writers
		// to stderr are the Go runtime itself (panic messages,
		// runtime.throw, "fatal error: ...", full goroutine dumps on
		// crash) and any C library that aborts. iOS Network Extensions
		// get killed before any stderr line lands in os_log on a
		// fatal-runtime path, so without this redirect we never see
		// what Go was complaining about — the .ips file just shows
		// runtime.raise_trampoline.abi0 at the top of the panicking
		// thread with no message.
		//
		// Using vpn.log (rather than a separate panic.log) means the
		// existing in-app "share logs" flow surfaces the panic without
		// any UI changes — the panic dump just lands at the end of the
		// log the user already knows how to fetch. There's a minor
		// risk of byte-level interleaving with SharedLogger's writes
		// since both fds write to the same file, but for diagnostic
		// purposes it's acceptable: O_APPEND on both fds makes each
		// write atomic up to PIPE_BUF (typically 4KB on iOS), and the
		// per-line panic text plus goroutine-dump prefixes ("fatal
		// error:", "goroutine N [...]") are unmistakable when grep'd
		// out of the otherwise timestamp-prefixed log.
		if f, err := os.OpenFile(p, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o644); err == nil {
			if dupErr := unix.Dup2(int(f.Fd()), int(os.Stderr.Fd())); dupErr != nil {
				log.Printf("VBridgeWGSetLogFilePath: stderr redirect to %s failed: %v", p, dupErr)
				_ = f.Close()
			} else {
				log.Printf("VBridgeWGSetLogFilePath: stderr redirected to %s (pid=%d) — Go runtime panics will land in this log", p, os.Getpid())
				// Keep f alive; the underlying fd is now duplicated
				// onto stderr. Closing f would only close the original
				// handle, not the dup'd stderr, so leaking f is fine.
				_ = f
			}
		} else {
			log.Printf("VBridgeWGSetLogFilePath: failed to open stderr redirect target %s: %v", p, err)
		}
	}
}

// osLogWriter writes Go log output to os_log (visible in Console.app)
// AND queues it to the async file writer (zero blocking on caller).
type osLogWriter struct{}

func (osLogWriter) Write(p []byte) (int, error) {
	s := strings.TrimRight(string(p), "\n")
	msg := C.CString(s)
	defer C.free(unsafe.Pointer(msg))
	C.go_os_log(msg)
	// Build timestamped line using local timezone (set via VBridgeWGSetTimezoneOffset)
	now := time.Now()
	if goTZ != nil {
		now = now.In(goTZ)
	}
	ts := now.Format("15:04:05.000000")
	line := fmt.Sprintf("[Go] %s %s\n", ts, s)
	queueLogLine(line)
	return len(p), nil
}

// goTZ holds the local timezone offset set from Swift (iOS Go runtime lacks tzdata).
var goTZ *time.Location

//export VBridgeWGSetTimezoneOffset
func VBridgeWGSetTimezoneOffset(offsetSeconds C.int) {
	off := int(offsetSeconds)
	goTZ = time.FixedZone(fmt.Sprintf("UTC%+d", off/3600), off)
	log.Printf("timezone set to %s (offset %ds)", goTZ, off)
}

func init() {
	// Belt-and-suspenders: also set via Go in case C constructor didn't run first
	os.Setenv("GODEBUG", "asyncpreemptoff=1")
	// Start async log file writer
	startLogWriter()
	// Route all Go logs to os_log so they show in Console.app
	log.SetOutput(osLogWriter{})
	// Use no flags — we add our own timestamp with local timezone in osLogWriter
	log.SetFlags(0)

	// Soft cap on Go runtime memory footprint to defend against the iOS
	// NetworkExtension ~50 MB jetsam limit (Type E in
	// failure_patterns_taxonomy.md).
	//
	// The limit covers everything Go has mapped from the OS except
	// goroutine stacks: heap + MSpan/MCache/BuckHash + GC bookkeeping +
	// the runtime's own scratch. As the live footprint approaches the
	// limit, Go's GC runs more aggressively AND returns idle pages to
	// the OS more eagerly — directly addressing the "sys gets stuck at
	// the high-water mark" pattern observed in vpn.wifi.3 (after a
	// transient allocation burst at 14:48 took sys from 37 → 46 MB,
	// heap-alloc fell back to baseline within one GC cycle but sys
	// stayed at 46 MB for the rest of the session — Go's lazy default
	// release behaviour was leaving us 4 MB from jetsam after a single
	// spike).
	//
	// 40 MB was the original choice for DTLS+WG path. Lowered to 35 MB
	// in build 130 after sysdiagnose PowerLog (2026-05-24) confirmed that
	// SRTP path was being killed by JETSAM_REASON_MEMORY_PERPROCESSLIMIT
	// (ReasonCode=7, Namespace=1) — see open_problem_srtp_silent_extension_
	// restarts.md. SRTP uses ~5 MB more than DTLS+WG (probe sender + NAT
	// keepalive per conn, pion DTLS-SRTP state, scratch buffers), so the
	// previous 40 MB limit + Go runtime overhead + spikes during heap
	// pressure routinely pushed phys_footprint past iOS NE's ~50 MB
	// ceiling. 35 MB = 70% of ceiling (Go community standard); below 60%
	// (30 MB) risks GC death spiral on SRTP path where steady-state heap-
	// inuse is already 11-14 MB + stacks ~4 MB + runtime ~5 MB = ~23 MB
	// minimum floor.
	//
	// Empirical baseline at 35 MB cap is TBD — needs soak after build 130.
	// Trade-offs vs 40 MB: ~2-3× more GC cycles, possibly +5-10% CPU
	// during heavy traffic, possible throughput regression of a few % in
	// speedtest. If those regress noticeably, bump back to 38 MB. If
	// Current GBox-signed builds can cross the 50 MB ActiveHard limit during
	// Go runtime startup before bootstrap logs are emitted. Keep the cap lower
	// so initial GC pressure starts before the extension reaches jetsam.
	debug.SetMemoryLimit(20 << 20)
	log.Printf("bridge: GOMEMLIMIT set to 20 MB (soft cap for NetworkExtension jetsam defence)")

	// Periodic debug.FreeOSMemory() — added in build 131 after build 130
	// soak confirmed Fix A reduced but did not eliminate JETSAM_REASON_
	// MEMORY_PERPROCESSLIMIT events. Root cause: SetMemoryLimit makes Go
	// MARK idle pages as returnable (heap-released grows), but Go's default
	// scavenger is lazy about actually unmapping them from the address
	// space — pages stay mapped until kernel pressure forces release. iOS
	// jetsam PERPROCESSLIMIT can count mapped pages (not just resident),
	// so even with heap-released=22 MB the extension can be killed for
	// "too much memory mapped" during a sleep cycle.
	//
	// Empirical episode (vpn.wifi.0.log 2026-05-24 16:39:54): rss=24.4 MB
	// sys=45.8 MB heap-released=22.2 MB immediately before sleep → JETSAM
	// fired during the ~6-minute deep-sleep window with no further
	// allocations from our side. sys peak from a 16:18-16:19 speedtest
	// burst stuck at 45.8 MB for 20+ minutes because Go's scavenger hadn't
	// yet unmapped the released pages. FreeOSMemory() forces the unmap
	// immediately.
	//
	// 60s interval = balance between responsiveness (catches high-water-
	// mark spikes within a minute of the spike subsiding) and overhead
	// (FreeOSMemory is heavier than a normal GC — ~10-50ms on phone-class
	// CPU when there's a lot to scavenge, microseconds when there isn't).
	// Net cost in idle: negligible. Net cost during traffic burst: small
	// jitter once per minute, well below user-perceptible threshold.
	go func() {
		ticker := time.NewTicker(60 * time.Second)
		defer ticker.Stop()
		for range ticker.C {
			debug.FreeOSMemory()
		}
	}()
	log.Printf("bridge: scheduled periodic debug.FreeOSMemory() every 60s (build 131)")

	// Wire the proxy's memstats logger to read this process's
	// task_vm_info breakdown via the Mach task_info bridge (see
	// go_get_vm_stats in the cgo preamble). Single kernel call per
	// memstats tick returns phys_footprint + internal/external/
	// reusable/compressed pages atomically. phys_footprint is what
	// iOS jetsam evaluates; the breakdown distinguishes Go-side from
	// non-Go memory growth so we can attribute spikes when
	// runtime.MemStats alone gives an incomplete picture.
	//
	// Replaces the old proxy.PhysFootprintFn (which returned only
	// phys_footprint as a single uint64) — see proxy.TaskVMInfo doc
	// for field semantics.
	proxy.TaskVMInfoFn = func() proxy.TaskVMInfo {
		r := C.go_get_vm_stats()
		return proxy.TaskVMInfo{
			PhysFootprint: uint64(r.phys_footprint),
			Internal:      uint64(r.internal),
			External:      uint64(r.external),
			Reusable:      uint64(r.reusable),
			Compressed:    uint64(r.compressed),
		}
	}
}
