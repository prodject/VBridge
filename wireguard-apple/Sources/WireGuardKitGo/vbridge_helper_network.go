//go:build vbridge_helper

package main

import (
	"context"
	"encoding/hex"
	"errors"
	"fmt"
	"log"
	"net"
	"os"
	"os/exec"
	"sort"
	"strconv"
	"strings"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/amnezia-vpn/amneziawg-apple/pkg/netguard"
	"github.com/amnezia-vpn/amneziawg-apple/pkg/proxy"
	"golang.zx2c4.com/wireguard/device"
)

type helperPathTarget struct {
	p *proxy.Proxy
	r *csqttRuntime
}

var helperPath atomic.Pointer[helperPathTarget]
var helperMonitorCancel context.CancelFunc
var helperMonitorDone chan struct{}

func lockHelperProcess() (func(), error) {
	if err := os.MkdirAll(stateDir, 0700); err != nil {
		return nil, err
	}
	f, err := os.OpenFile(stateDir+"/network.lock", os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return nil, err
	}
	if err = syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		f.Close()
		return nil, errors.New("another VBridge helper owns the network session")
	}
	return func() { _ = syscall.Flock(int(f.Fd()), syscall.LOCK_UN); _ = f.Close() }, nil
}
func runNetworkCommand(argv []string) (string, error) {
	if len(argv) == 0 {
		return "", errors.New("empty network command")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	output, err := exec.CommandContext(ctx, argv[0], argv[1:]...).CombinedOutput()
	if err != nil {
		return string(output), fmt.Errorf("%s: %w: %s", strings.Join(argv, " "), err, strings.TrimSpace(string(output)))
	}
	return string(output), nil
}
func readHelperGateway() (netguard.Gateway, error) {
	output, err := runNetworkCommand([]string{"route", "-n", "get", "-inet", "default"})
	if err != nil {
		return netguard.Gateway{}, err
	}
	return netguard.ParseGateway(output)
}
func helperPathIdentity(g netguard.Gateway) string {
	var addresses []string
	if iface, err := net.InterfaceByName(g.Interface); err == nil {
		if list, err := iface.Addrs(); err == nil {
			for _, a := range list {
				addresses = append(addresses, a.String())
			}
		}
	}
	sort.Strings(addresses)
	return g.IP + "|" + g.Interface + "|" + strings.Join(addresses, ",")
}

var helperDNS atomic.Pointer[[]string]
var helperDNSIndex atomic.Uint64

// This changes only the helper's Go resolver, never the system resolver.
// Install it once, before HTTP handlers or proxy goroutines exist.
func configureHelperResolver() {
	net.DefaultResolver = &net.Resolver{PreferGo: true, Dial: func(ctx context.Context, network, address string) (net.Conn, error) {
		if list := helperDNS.Load(); list != nil && len(*list) > 0 {
			index := helperDNSIndex.Add(1) - 1
			address = net.JoinHostPort((*list)[index%uint64(len(*list))], "53")
		}
		return (&net.Dialer{Timeout: 5 * time.Second, Control: proxy.DialControl}).DialContext(ctx, network, address)
	}}
}
func pinHelperDNS(m *netguard.Manager) error {
	data, err := os.ReadFile("/etc/resolv.conf")
	if err != nil {
		return err
	}
	gateway, err := readHelperGateway()
	if err != nil {
		return err
	}
	servers := netguard.PhysicalDNS(string(data), "")
	if len(servers) == 0 {
		// DHCP is consulted only for a local DNS forwarder, just as in console.
		dhcp, err := runNetworkCommand([]string{"ipconfig", "getoption", gateway.Interface, "domain_name_server"})
		if err != nil {
			return err
		}
		servers = netguard.PhysicalDNS(string(data), dhcp)
	}
	if len(servers) == 0 {
		return errors.New("no reachable physical DNS server for helper bootstrap")
	}
	for _, server := range servers {
		if err = m.Pin("udp", net.JoinHostPort(server, "53")); err != nil {
			return err
		}
	}
	helperDNS.Store(&servers)
	return nil
}
func pinHelperSSH(m *netguard.Manager) error {
	output, err := runNetworkCommand([]string{"netstat", "-W", "-anp", "tcp"})
	if err != nil {
		return err
	}
	for _, ip := range netguard.SSHPeers(output) {
		if err := m.Pin("tcp", net.JoinHostPort(ip, "22")); err != nil {
			return err
		}
	}
	return nil
}
func beginHelperNetwork() (*netguard.Manager, error) {
	gateway, err := readHelperGateway()
	if err != nil {
		return nil, err
	}
	m, err := netguard.New(networkStatePath, runNetworkCommand)
	if err != nil {
		return nil, err
	}
	if err = m.SetGateway(gateway); err == nil {
		err = pinHelperDNS(m)
	}
	if err == nil {
		err = pinHelperSSH(m)
	}
	if err != nil {
		_ = m.Close()
		return nil, err
	}
	helperNetwork.Store(m)
	helperPath.Store(nil)
	proxy.SetDialHook(m.Pin)
	ctx, cancel := context.WithCancel(context.Background())
	helperMonitorCancel = cancel
	helperMonitorDone = make(chan struct{})
	done := helperMonitorDone
	go func() {
		defer close(done)
		lastID := helperPathIdentity(gateway)
		wasUp := true
		lastTick := time.Now().Round(0)
		ticker := time.NewTicker(2 * time.Second)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
			}
			if ctx.Err() != nil {
				return
			}
			now := time.Now().Round(0)
			slept := now.Sub(lastTick) > 12*time.Second
			lastTick = now
			target := helperPath.Load()
			if slept && target != nil {
				if target.r != nil {
					target.r.WakeHealthCheck()
				}
				if target.p != nil {
					target.p.WakeHealthCheck()
				}
			}
			next, err := readHelperGateway()
			if err != nil {
				_ = m.SetGateway(netguard.Gateway{})
				if wasUp && target != nil && target.p != nil {
					target.p.OnPathChange()
				}
				if target != nil && target.p != nil {
					target.p.OnPathTransition()
				}
				wasUp = false
				continue
			}
			id := helperPathIdentity(next)
			// Re-check pins even when the gateway's address is unchanged: a route
			// can disappear with its interface, or the same router can be on new Wi-Fi.
			if err = m.SetGateway(next); err != nil {
				log.Printf("network recovery: %v", err)
				continue
			}
			if err = pinHelperDNS(m); err != nil {
				log.Printf("network DNS bypass: %v", err)
				continue
			}
			if id != lastID || !wasUp {
				if target != nil {
					if target.r != nil {
						target.r.OnPathChange()
					}
					if target.p != nil {
						if wasUp {
							target.p.OnPathChange()
						} else {
							proxy.RotateVKSessionClient()
						}
						target.p.WakeHealthCheck()
					}
				}
				lastID = id
			}
			wasUp = true
		}
	}()
	return m, nil
}
func finishHelperNetwork(m *netguard.Manager) {
	if helperMonitorCancel != nil {
		helperMonitorCancel()
		<-helperMonitorDone
		helperMonitorCancel = nil
	}
	helperPath.Store(nil)
	// The hook keeps rejecting late dials until /1 capture and owned pins are
	// removed. An unsuccessful undo stays journaled and blocks the next start.
	if err := m.Close(); err != nil {
		log.Printf("network cleanup (journal retained): %v", err)
	}
	helperNetwork.CompareAndSwap(m, nil)
	proxy.SetDialHook(nil)
	proxy.SetVKCookieAuth(false, "", nil)
}
func waitHelperHandshake(ctx context.Context, dev *device.Device, timeout time.Duration) error {
	timer := time.NewTimer(timeout)
	defer timer.Stop()
	ticker := time.NewTicker(200 * time.Millisecond)
	defer ticker.Stop()
	// UAPI may omit PersistentKeepalive: explicitly initiate the first
	// handshake instead of waiting for user traffic before routes exist.
	if state, err := dev.IpcGet(); err == nil {
		for _, line := range strings.Split(state, "\n") {
			if value, ok := strings.CutPrefix(line, "public_key="); ok {
				if data, err := hex.DecodeString(value); err == nil && len(data) == 32 {
					var key device.NoisePublicKey
					copy(key[:], data)
					if peer := dev.LookupPeer(key); peer != nil {
						_ = peer.SendHandshakeInitiation(false)
					}
				}
			}
		}
	}
	for {
		state, err := dev.IpcGet()
		if err != nil {
			return err
		}
		for _, line := range strings.Split(state, "\n") {
			if value, ok := strings.CutPrefix(line, "last_handshake_time_sec="); ok {
				if seconds, err := strconv.ParseInt(value, 10, 64); err == nil && seconds > 0 {
					return nil
				}
			}
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-timer.C:
			return errors.New("WireGuard handshake timed out; system routes were not captured")
		case <-ticker.C:
		}
	}
}
