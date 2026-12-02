package netguard

import (
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

type fakeNetwork struct {
	table      map[string]entry
	commands   []string
	failAdd    string
	failDelete string
	journal    string
	t          *testing.T
}

func (f *fakeNetwork) run(args []string) (string, error) {
	command := strings.Join(args, " ")
	f.commands = append(f.commands, command)
	if len(args) < 5 || args[0] != "route" {
		return "", fmt.Errorf("unexpected command: %s", command)
	}
	action, dest := args[2], strings.TrimSuffix(args[4], "/32")
	if action == "get" {
		e, ok := f.table[dest]
		if !ok {
			half := "0.0.0.0/1"
			if ip := net.ParseIP(dest); ip != nil && ip.To4()[0] >= 128 {
				half = "128.0.0.0/1"
			}
			e, ok = f.table[half]
		}
		if !ok {
			return "destination: default\nmask: default\ngateway: 192.0.2.1\ninterface: en0\nflags: <UP,GATEWAY>\n", nil
		}
		if e.Tunnel != "" {
			return fmt.Sprintf("destination: %s\nmask: 128.0.0.0\ninterface: %s\n", strings.TrimSuffix(e.Destination, "/1"), e.Tunnel), nil
		}
		return fmt.Sprintf("destination: %s\nmask: 255.255.255.255\ngateway: %s\ninterface: %s\nflags: <UP,HOST,GATEWAY>\n", e.Destination, e.Gateway.IP, e.Gateway.Interface), nil
	}
	if action == "add" {
		// The pending undo must be durable BEFORE an OS mutation.
		data, err := os.ReadFile(f.journal)
		if err != nil {
			f.t.Fatal(err)
		}
		var doc document
		if err = json.Unmarshal(data, &doc); err != nil {
			f.t.Fatal(err)
		}
		found := false
		for _, e := range doc.Routes {
			if e.Destination == dest {
				found = true
			}
		}
		if !found {
			f.t.Fatalf("unjournaled mutation: %s", command)
		}
		if dest == f.failAdd {
			return "", errors.New("injected add failure")
		}
		if _, ok := f.table[dest]; ok {
			return "", errors.New("File exists")
		}
		e := entry{Destination: dest}
		if args[5] == "-interface" {
			e.Tunnel = args[6]
		} else {
			e.Gateway = Gateway{IP: args[5], Interface: "en0"}
			if args[5] == "198.18.0.1" {
				e.Gateway.Interface = "en1"
			}
		}
		f.table[dest] = e
		return "", nil
	}
	if action == "delete" {
		if dest == f.failDelete {
			return "", errors.New("injected delete failure")
		}
		delete(f.table, dest)
		return "", nil
	}
	return "", fmt.Errorf("unexpected mutation: %s", command)
}
func setup(t *testing.T) (*Manager, *fakeNetwork) {
	t.Helper()
	f := &fakeNetwork{table: map[string]entry{}, journal: filepath.Join(t.TempDir(), "state.json"), t: t}
	m, err := New(f.journal, f.run)
	if err != nil {
		t.Fatal(err)
	}
	if err = m.SetGateway(Gateway{IP: "192.0.2.1", Interface: "en0"}); err != nil {
		t.Fatal(err)
	}
	return m, f
}
func pin(t *testing.T, m *Manager, ip string) {
	t.Helper()
	if err := m.Pin("tcp4", net.JoinHostPort(ip, "443")); err != nil {
		t.Fatal(err)
	}
}
func TestForeignRoutesSurviveFailedActivationAndCleanup(t *testing.T) {
	m, f := setup(t)
	foreign := entry{Destination: "128.0.0.0/1", Tunnel: "utun8"}
	f.table[foreign.Destination] = foreign
	foreignPin := entry{Destination: "198.51.100.1", Gateway: Gateway{IP: "192.0.2.77", Interface: "en0"}}
	f.table[foreignPin.Destination] = foreignPin
	pin(t, m, "198.51.100.1")
	if err := m.Activate("utun9"); err == nil {
		t.Fatal("accepted foreign half route")
	}
	if _, ok := f.table["0.0.0.0/1"]; ok {
		t.Fatal("failed activation left traffic captured")
	}
	if f.table[foreign.Destination] != foreign {
		t.Fatal("foreign VPN route changed")
	}
	if err := m.Close(); err != nil {
		t.Fatal(err)
	}
	if f.table[foreignPin.Destination] != foreignPin || f.table[foreign.Destination] != foreign {
		t.Fatal("cleanup deleted foreign routes")
	}
}
func TestCloseRemovesCaptureBeforeLatePins(t *testing.T) {
	m, f := setup(t)
	pin(t, m, "198.51.100.1")
	if err := m.Activate("utun9"); err != nil {
		t.Fatal(err)
	}
	pin(t, m, "198.51.100.2")
	f.commands = nil
	if err := m.Close(); err != nil {
		t.Fatal(err)
	}
	var deletes []string
	for _, cmd := range f.commands {
		if strings.Contains(cmd, " delete ") {
			deletes = append(deletes, cmd)
		}
	}
	if len(deletes) != 4 || !strings.Contains(deletes[0], "128.0.0.0/1") || !strings.Contains(deletes[1], "0.0.0.0/1") {
		t.Fatalf("unsafe teardown order: %v", deletes)
	}
	if len(f.table) != 0 {
		t.Fatal("owned routes leaked")
	}
	if err := m.Pin("tcp4", "198.51.100.3:443"); err == nil {
		t.Fatal("late dial recreated a route")
	}
}
func TestCleanupFailureRemainsRecoverable(t *testing.T) {
	m, f := setup(t)
	pin(t, m, "198.51.100.1")
	f.failDelete = "198.51.100.1"
	if err := m.Close(); err == nil {
		t.Fatal("cleanup failure ignored")
	}
	if _, err := os.Stat(f.journal); err != nil {
		t.Fatal("failed undo journal removed")
	}
	f.failDelete = ""
	if err := Recover(f.journal, f.run); err != nil {
		t.Fatal(err)
	}
	if len(f.table) != 0 {
		t.Fatal("recovery leaked pin")
	}
}
func TestCrashRecoveryDoesNotDeleteReusedUtun(t *testing.T) {
	m, f := setup(t)
	pin(t, m, "198.51.100.1")
	if err := m.Activate("utun9"); err != nil {
		t.Fatal(err)
	}
	// The old process's utun vanished; another VPN reused its number.
	delete(f.table, "0.0.0.0/1")
	delete(f.table, "128.0.0.0/1")
	foreign := entry{Destination: "128.0.0.0/1", Tunnel: "utun9"}
	f.table[foreign.Destination] = foreign
	if err := Recover(f.journal, f.run); err != nil {
		t.Fatal(err)
	}
	if f.table[foreign.Destination] != foreign {
		t.Fatal("recovery touched reused utun")
	}
	if _, ok := f.table["198.51.100.1"]; ok {
		t.Fatal("old bypass not recovered")
	}
}
func TestReplacedHostRouteIsNotDeleted(t *testing.T) {
	m, f := setup(t)
	pin(t, m, "198.51.100.1")
	replacement := entry{Destination: "198.51.100.1", Gateway: Gateway{IP: "192.0.2.77", Interface: "en0"}}
	f.table[replacement.Destination] = replacement
	if err := m.Close(); err != nil {
		t.Fatal(err)
	}
	if f.table[replacement.Destination] != replacement {
		t.Fatal("foreign replacement deleted")
	}
}
func TestLostPinIsAddedWithoutChangingCoveringRoute(t *testing.T) {
	m, f := setup(t)
	pin(t, m, "198.51.100.1")
	if err := m.Activate("utun9"); err != nil {
		t.Fatal(err)
	}
	delete(f.table, "198.51.100.1")
	if err := m.SetGateway(Gateway{IP: "192.0.2.1", Interface: "en0"}); err != nil {
		t.Fatal(err)
	}
	if _, ok := f.table["198.51.100.1"]; !ok {
		t.Fatal("lost pin not restored")
	}
	for _, cmd := range f.commands {
		if strings.Contains(cmd, " change ") {
			t.Fatal("route change could modify covering default: " + cmd)
		}
	}
	if f.table["128.0.0.0/1"].Tunnel != "utun9" {
		t.Fatal("covering route changed")
	}
}
func TestJournalFailurePreventsKernelMutation(t *testing.T) {
	m, f := setup(t)
	m.path = filepath.Join(f.journal, "cannot-create.json")
	before := len(f.table)
	if err := m.Pin("tcp4", "198.51.100.1:443"); err == nil {
		t.Fatal("write failure ignored")
	}
	if len(f.table) != before {
		t.Fatal("kernel mutation preceded journal")
	}
}
func TestNoPinsForTunnelOrLocalDestinations(t *testing.T) {
	m, f := setup(t)
	if err := m.SetTunnel("10.66.67.2/24"); err != nil {
		t.Fatal(err)
	}
	for _, ip := range []string{"127.0.0.1", "169.254.1.1", "224.0.0.1", "10.66.67.1", "2001:db8::1", "fe80::1%en0"} {
		pin(t, m, ip)
	}
	if len(f.table) != 0 {
		t.Fatal("local/tunnel/IPv6 paths were pinned")
	}
	_ = m.SetGateway(Gateway{})
	if err := m.Pin("tcp4", "198.51.100.1:443"); err == nil {
		t.Fatal("dial allowed without physical path")
	}
}
func TestDefaultRouteIsReadOnlyAndNeverGuessed(t *testing.T) {
	for _, iface := range []string{"utun7", "tun2", "ipsec0", "ppp0", "tap0", "wg0", "lo0", "en0;bad"} {
		if _, err := ParseGateway("gateway: 192.0.2.1\ninterface: " + iface); err == nil {
			t.Fatal("foreign/invalid path accepted")
		}
	}
	if _, err := ParseGateway("interface: en0"); err == nil {
		t.Fatal("missing gateway reconstructed")
	}
	m, f := setup(t)
	pin(t, m, "198.51.100.1")
	_ = m.Activate("utun9")
	_ = m.Close()
	for _, cmd := range f.commands {
		if strings.Contains(cmd, " default") || strings.Contains(cmd, " change ") {
			t.Fatal("default route was changed: " + cmd)
		}
	}
}

func TestGatewayChangeMovesOnlyOwnedPins(t *testing.T) {
	m, f := setup(t)
	pin(t, m, "198.51.100.1")
	foreign := entry{Destination: "198.51.100.2", Gateway: Gateway{IP: "192.0.2.77", Interface: "en0"}}
	f.table[foreign.Destination] = foreign
	pin(t, m, foreign.Destination)
	next := Gateway{IP: "198.18.0.1", Interface: "en1"}
	if err := m.SetGateway(next); err != nil {
		t.Fatal(err)
	}
	if f.table["198.51.100.1"].Gateway != next {
		t.Fatal("owned bypass did not follow new physical path")
	}
	if f.table[foreign.Destination] != foreign {
		t.Fatal("foreign bypass was moved")
	}
}

func TestZeroOctetAddressStillUsesAnExplicitHostRoute(t *testing.T) {
	m, f := setup(t)
	pin(t, m, "198.51.100.0")
	if err := m.Close(); err != nil {
		t.Fatal(err)
	}
	for _, cmd := range f.commands {
		if (strings.Contains(cmd, " add ") || strings.Contains(cmd, " delete ")) && !strings.Contains(cmd, "198.51.100.0/32") {
			t.Fatal("implicit network route: " + cmd)
		}
	}
}
