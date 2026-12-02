// Package netguard owns only the macOS routes created by one helper session.
// Inspired by vk-turn-proxy-console's write-ahead journal and dial-time pins.
// It never changes default routes, persistent DNS settings, or another VPN.
package netguard

import (
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strings"
	"sync"
)

type Runner func([]string) (string, error)
type Gateway struct {
	IP        string `json:"ip"`
	Interface string `json:"interface"`
}
type entry struct {
	Destination string  `json:"destination"`
	Gateway     Gateway `json:"gateway"`
	Tunnel      string  `json:"tunnel,omitempty"`
}
type document struct {
	Version int     `json:"version"`
	Routes  []entry `json:"routes"`
}
type Manager struct {
	mu      sync.Mutex
	path    string
	run     Runner
	routes  []entry
	gateway Gateway
	tunnel  *net.IPNet
	closed  bool
}

func ParseGateway(output string) (Gateway, error) {
	var gateway Gateway
	for _, line := range strings.Split(output, "\n") {
		key, value, ok := strings.Cut(strings.TrimSpace(line), ":")
		if !ok {
			continue
		}
		value = strings.TrimSpace(value)
		switch key {
		case "gateway":
			gateway.IP = value
		case "interface":
			gateway.Interface = value
		}
	}
	if !validInterface(gateway.Interface) || strings.HasPrefix(gateway.Interface, "utun") || strings.HasPrefix(gateway.Interface, "tun") || strings.HasPrefix(gateway.Interface, "ipsec") || strings.HasPrefix(gateway.Interface, "ppp") || strings.HasPrefix(gateway.Interface, "tap") || strings.HasPrefix(gateway.Interface, "wg") || gateway.Interface == "lo0" {
		return Gateway{}, errors.New("default route is not a physical path; leave the other VPN unchanged")
	}
	if ip := net.ParseIP(gateway.IP); ip == nil || ip.To4() == nil {
		return Gateway{}, errors.New("no IPv4 physical default gateway")
	}
	return gateway, nil
}
func validInterface(value string) bool {
	if value == "" {
		return false
	}
	for _, c := range value {
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9') {
			return false
		}
	}
	return true
}
func valid(e entry) bool {
	if e.Tunnel != "" {
		return validInterface(e.Tunnel) && strings.HasPrefix(e.Tunnel, "utun") && (e.Destination == "0.0.0.0/1" || e.Destination == "128.0.0.0/1")
	}
	ip := net.ParseIP(e.Destination)
	gw := net.ParseIP(e.Gateway.IP)
	return ip != nil && ip.To4() != nil && gw != nil && gw.To4() != nil && validInterface(e.Gateway.Interface)
}
func New(path string, run Runner) (*Manager, error) {
	m := &Manager{path: path, run: run}
	if err := m.recover(); err != nil {
		return nil, err
	}
	if err := m.save(); err != nil {
		return nil, err
	}
	return m, nil
}
func (m *Manager) save() error {
	if err := os.MkdirAll(filepath.Dir(m.path), 0700); err != nil {
		return err
	}
	data, err := json.Marshal(document{Version: 1, Routes: m.routes})
	if err != nil {
		return err
	}
	f, err := os.CreateTemp(filepath.Dir(m.path), ".network-state-*")
	if err != nil {
		return err
	}
	temp := f.Name()
	defer os.Remove(temp)
	if err = f.Chmod(0600); err == nil {
		_, err = f.Write(data)
	}
	if err == nil {
		err = f.Sync()
	}
	closeErr := f.Close()
	if err == nil {
		err = closeErr
	}
	if err != nil {
		return err
	}
	return os.Rename(temp, m.path)
}
func (m *Manager) recover() error {
	data, err := os.ReadFile(m.path)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	var doc document
	if err = json.Unmarshal(data, &doc); err != nil {
		return fmt.Errorf("invalid route journal (kept): %w", err)
	}
	if doc.Version != 1 {
		return errors.New("unsupported route journal (kept)")
	}
	for _, e := range doc.Routes {
		if !valid(e) {
			return errors.New("invalid route journal entry (kept)")
		}
	}
	m.routes = doc.Routes
	// utun and its interface routes disappear when their owning process dies.
	// Its number may now belong to another VPN: never replay old utun deletes.
	for i := len(m.routes) - 1; i >= 0; i-- {
		e := m.routes[i]
		if e.Tunnel == "" {
			if err := m.remove(e); err != nil {
				return fmt.Errorf("recover %s (journal kept): %w", e.Destination, err)
			}
		}
		m.routes = append(m.routes[:i], m.routes[i+1:]...)
		if err := m.save(); err != nil {
			return err
		}
	}
	return nil
}
func (m *Manager) query(e entry) (string, error) {
	host := e.Destination
	if host == "0.0.0.0/1" {
		host = "0.0.0.1"
	}
	if host == "128.0.0.0/1" {
		host = "128.0.0.1"
	}
	return m.run([]string{"route", "-n", "get", "-inet", host})
}
func field(output, key string) string {
	for _, line := range strings.Split(output, "\n") {
		k, v, ok := strings.Cut(strings.TrimSpace(line), ":")
		if ok && k == key {
			return strings.TrimSpace(v)
		}
	}
	return ""
}
func exact(output string, e entry) bool {
	dest := field(output, "destination")
	mask := field(output, "mask")
	flags := field(output, "flags")
	if e.Tunnel != "" {
		expected := strings.TrimSuffix(e.Destination, "/1")
		return dest == expected && mask == "128.0.0.0" && field(output, "interface") == e.Tunnel
	}
	return dest == e.Destination && (mask == "255.255.255.255" || strings.Contains(","+strings.Trim(flags, "<>")+",", ",HOST,"))
}
func owns(output string, e entry) bool {
	if !exact(output, e) {
		return false
	}
	if e.Tunnel != "" {
		return true
	}
	return field(output, "gateway") == e.Gateway.IP && field(output, "interface") == e.Gateway.Interface
}
func gone(err error) bool {
	if err == nil {
		return false
	}
	s := err.Error()
	return strings.Contains(s, "not in table") || strings.Contains(s, "route has not been found") || strings.Contains(s, "No such process") || strings.Contains(s, "bad address: utun")
}
func (m *Manager) remove(e entry) error {
	output, err := m.query(e)
	if gone(err) {
		return nil
	}
	if err != nil {
		return err
	}
	if !owns(output, e) {
		return nil
	} // gone, or replaced by another owner: leave it alone
	argv := []string{"route", "-n", "delete", "-inet", e.Destination}
	if e.Tunnel != "" {
		argv = append(argv, "-interface", e.Tunnel)
	} else {
		argv[4] += "/32"
		argv = append(argv, e.Gateway.IP)
	}
	_, err = m.run(argv)
	if gone(err) {
		return nil
	}
	return err
}

// add writes the undo before the change. A refused add is never acquired as
// ours (in particular EEXIST); rollback can only remove successful changes.
func (m *Manager) add(e entry) error {
	if !valid(e) {
		return errors.New("invalid route")
	}
	m.routes = append(m.routes, e)
	if err := m.save(); err != nil {
		m.routes = m.routes[:len(m.routes)-1]
		return err
	}
	argv := []string{"route", "-n", "add", "-inet", e.Destination}
	if e.Tunnel != "" {
		argv = append(argv, "-interface", e.Tunnel)
	} else {
		argv[4] += "/32"
		argv = append(argv, e.Gateway.IP)
	}
	if _, err := m.run(argv); err != nil {
		m.routes = m.routes[:len(m.routes)-1]
		if saveErr := m.save(); saveErr != nil {
			return fmt.Errorf("route: %v; journal: %w", err, saveErr)
		}
		return err
	}
	return nil
}
func (m *Manager) SetGateway(g Gateway) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.closed {
		return errors.New("network session closed")
	}
	if g.IP == "" || g.Interface == "" {
		m.gateway = Gateway{}
		return errors.New("physical network unavailable")
	}
	if _, err := ParseGateway("gateway: " + g.IP + "\ninterface: " + g.Interface); err != nil {
		return err
	}
	m.gateway = g
	for i := 0; i < len(m.routes); i++ {
		e := m.routes[i]
		if e.Tunnel != "" {
			continue
		}
		out, err := m.query(e)
		if err != nil && !gone(err) {
			return err
		}
		if err == nil && owns(out, e) && e.Gateway == g {
			continue
		}
		if err == nil && exact(out, e) && !owns(out, e) {
			continue
		} // a foreign /32 must not be changed
		if err = m.remove(e); err != nil {
			return err
		}
		m.routes = append(m.routes[:i], m.routes[i+1:]...)
		if err = m.save(); err != nil {
			return err
		}
		if err = m.add(entry{Destination: e.Destination, Gateway: g}); err != nil {
			return err
		}
		i-- // the replacement is at the end; handled on the next pass
	}
	return nil
}
func (m *Manager) SetTunnel(address string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	_, network, err := net.ParseCIDR(address)
	if err == nil {
		m.tunnel = network
	}
	return err
}
func (m *Manager) Pin(network, address string) error {
	host, _, err := net.SplitHostPort(address)
	if err != nil {
		return err
	}
	if strings.Contains(host, ":") {
		host, _, _ = strings.Cut(host, "%")
	}
	ip := net.ParseIP(host)
	if ip == nil {
		return errors.New("pin requires resolved address")
	}
	if ip.IsLoopback() || ip.IsLinkLocalUnicast() || ip.IsMulticast() || ip.IsUnspecified() {
		return nil
	}
	if ip.To4() == nil {
		return nil
	} // only IPv4 /1 routes are installed; IPv6 stays physical
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.closed {
		return errors.New("network session closed")
	}
	if m.gateway.IP == "" {
		return errors.New("physical network unavailable")
	}
	if m.tunnel != nil && m.tunnel.Contains(ip) {
		return nil
	}
	e := entry{Destination: ip.String(), Gateway: m.gateway}
	for _, existing := range m.routes {
		if existing.Destination == e.Destination {
			out, err := m.query(existing)
			if err != nil {
				return err
			}
			if owns(out, existing) && existing.Gateway == m.gateway {
				return nil
			}
			return errors.New("owned bypass route needs network recovery")
		}
	}
	out, err := m.query(e)
	if err != nil {
		return err
	}
	if exact(out, e) {
		return nil
	} // pre-existing host route belongs to somebody else
	// Connected LAN routes are already more specific than the /1 routes.
	if field(out, "interface") == m.gateway.Interface && (strings.Contains(field(out, "flags"), "DIRECT") || strings.HasPrefix(field(out, "gateway"), "link#")) {
		return nil
	}
	return m.add(e)
}
func (m *Manager) Activate(tunnel string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.closed || m.gateway.IP == "" {
		return errors.New("physical network unavailable")
	}
	start := len(m.routes)
	for _, dest := range []string{"0.0.0.0/1", "128.0.0.0/1"} {
		e := entry{Destination: dest, Tunnel: tunnel}
		if err := m.add(e); err != nil {
			for len(m.routes) > start {
				i := len(m.routes) - 1
				if undoErr := m.remove(m.routes[i]); undoErr != nil {
					return fmt.Errorf("activate: %v; rollback: %w", err, undoErr)
				}
				m.routes = m.routes[:i]
				if undoErr := m.save(); undoErr != nil {
					return undoErr
				}
			}
			return err
		}
	}
	return nil
}
func (m *Manager) Close() error {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.closed = true
	var failed error
	// Remove traffic capture first, then bypasses, even if a late dial added
	// a pin after activation. Keep failed undos for the next cleanup.
	for _, tunnelPass := range []bool{true, false} {
		for i := len(m.routes) - 1; i >= 0; i-- {
			if (m.routes[i].Tunnel != "") != tunnelPass {
				continue
			}
			if err := m.remove(m.routes[i]); err != nil {
				failed = errors.Join(failed, err)
				continue
			}
			m.routes = append(m.routes[:i], m.routes[i+1:]...)
			if err := m.save(); err != nil {
				failed = errors.Join(failed, err)
			}
		}
	}
	if failed != nil {
		return failed
	}
	return os.Remove(m.path)
}

// Recover is called only under the helper's exclusive process lock.
func Recover(path string, run Runner) error { return (&Manager{path: path, run: run}).recover() }

// RecoverLegacy accepts only the old helper's recorded TURN /32. It never
// guesses which utun belongs to us, nor reconstructs a missing default route.
func RecoverLegacy(path string, run Runner) error {
	data, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	var old struct {
		InterfaceName  string
		TurnServerIP   string
		DefaultGateway string
	}
	if err = json.Unmarshal(data, &old); err != nil {
		return err
	}
	if !validInterface(old.InterfaceName) || !strings.HasPrefix(old.InterfaceName, "utun") {
		return errors.New("invalid legacy route state (kept)")
	}
	m := &Manager{run: run}
	e := entry{Destination: old.TurnServerIP, Gateway: Gateway{IP: old.DefaultGateway}}
	if net.ParseIP(e.Destination) == nil || net.ParseIP(e.Gateway.IP) == nil {
		return errors.New("invalid legacy route addresses (kept)")
	}
	out, err := m.query(e)
	if err != nil && !gone(err) {
		return err
	}
	if err == nil && exact(out, e) && field(out, "gateway") == old.DefaultGateway {
		e.Gateway.Interface = field(out, "interface")
		if !valid(e) || strings.HasPrefix(e.Gateway.Interface, "utun") {
			return errors.New("legacy route ownership is ambiguous (kept)")
		}
		if err = m.remove(e); err != nil {
			return err
		}
	}
	return os.Rename(path, path+".retired")
}
