// Package nearby implements VBridge Share's bounded, foreground-only transport.
// Discovery is handled by Bonjour/Android NSD, not by opening multicast sockets.
package nearby

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math/big"
	"net"
	"strings"
	"sync"
	"time"
	"unicode"
)

const maxFrame = 65536

// Profile deliberately has no account/cookie/token fields. DION authorization
// always remains device-local, even when the profile selects DION Call.
type Profile struct {
	Mode    string   `json:"mode"`
	Name    string   `json:"name"`
	Host    string   `json:"host"`
	Port    int      `json:"port"`
	Workers int      `json:"workers"`
	WG      string   `json:"wgQuickConfig"`
	UDP     bool     `json:"useUDP"`
	DION    bool     `json:"useDION"`
	Hashes  []string `json:"hashes"`
}

func ValidateProfile(raw string) (string, error) {
	if len(raw) > maxFrame {
		return "", errors.New("profile too large")
	}
	var p Profile
	d := json.NewDecoder(strings.NewReader(raw))
	d.DisallowUnknownFields()
	if d.Decode(&p) != nil || d.Decode(new(any)) != io.EOF {
		return "", errors.New("invalid profile")
	}
	if p.Mode != "srtp" || len(p.Name) > 160 || p.Name == "" || len(p.Host) > 253 || p.Host == "" ||
		p.Port < 1 || p.Port > 65535 || p.Workers < 1 || p.Workers > 100 || len(p.WG) > 32768 ||
		!strings.Contains(p.WG, "[Interface]") || !strings.Contains(p.WG, "[Peer]") || len(p.Hashes) > 6 {
		return "", errors.New("invalid SRTP profile")
	}
	if strings.ContainsAny(p.Host, "/@\r\n\t ") {
		return "", errors.New("invalid server address")
	}
	for _, h := range p.Hashes {
		if len(h) > 4096 {
			return "", errors.New("invalid call link")
		}
	}
	data, err := json.Marshal(p)
	if len(data) > maxFrame {
		return "", errors.New("profile too large")
	}
	return string(data), err
}

type Status struct {
	ID          string `json:"id"`
	State       string `json:"state"`
	Direction   string `json:"direction"`
	Peer        string `json:"peer"`
	Code        string `json:"code"`
	ProfileName string `json:"profile_name"`
	Payload     string `json:"payload,omitempty"`
}

type transfer struct {
	status   Status
	conn     net.Conn
	confirm  chan bool
	complete chan bool
	ctx      context.Context
	cancel   context.CancelFunc
}

type manager struct {
	mu         sync.Mutex
	listener   net.Listener
	config     *tls.Config
	name, id   string
	current    *transfer
	stopped    bool
	handshakes chan struct{}
}

var singleton struct {
	sync.Mutex
	manager *manager
}

func cleanName(name string) string {
	name = strings.Map(func(r rune) rune {
		if unicode.IsControl(r) {
			return -1
		}
		return r
	}, name)
	for len(name) > 36 {
		r := []rune(name)
		name = string(r[:len(r)-1])
	}
	if name == "" {
		return "VBridge"
	}
	return name
}

func randomID() string {
	var b [16]byte
	if _, err := rand.Read(b[:]); err != nil {
		panic(err)
	}
	return hex.EncodeToString(b[:])
}

// Start is independent of the VPN session and never installs transport hooks.
func Start(name string) (string, error) {
	singleton.Lock()
	defer singleton.Unlock()
	if singleton.manager != nil {
		return singleton.manager.description(), nil
	}
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return "", err
	}
	serial, err := rand.Int(rand.Reader, new(big.Int).Lsh(big.NewInt(1), 128))
	if err != nil {
		return "", err
	}
	template := x509.Certificate{SerialNumber: serial, Subject: pkix.Name{CommonName: "VBridge Share"},
		NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(24 * time.Hour),
		KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth}}
	der, err := x509.CreateCertificate(rand.Reader, &template, &template, &key.PublicKey, key)
	if err != nil {
		return "", err
	}
	listener, err := net.Listen("tcp", ":0")
	if err != nil {
		return "", errors.New("local listener unavailable")
	}
	m := &manager{listener: listener, name: cleanName(name), id: randomID(), handshakes: make(chan struct{}, 2),
		config: &tls.Config{MinVersion: tls.VersionTLS13, NextProtos: []string{"vbridge-share/1"}, Certificates: []tls.Certificate{{Certificate: [][]byte{der}, PrivateKey: key}}}}
	singleton.manager = m
	go m.accept()
	return m.description(), nil
}

func (m *manager) description() string {
	data, _ := json.Marshal(map[string]any{"id": m.id, "port": m.listener.Addr().(*net.TCPAddr).Port,
		"service_name": "VBridge-" + m.id[:8] + " " + m.name})
	return string(data)
}

func currentManager() *manager { singleton.Lock(); defer singleton.Unlock(); return singleton.manager }

func Stop() {
	singleton.Lock()
	m := singleton.manager
	singleton.manager = nil
	singleton.Unlock()
	if m == nil {
		return
	}
	m.mu.Lock()
	m.stopped = true
	if m.current != nil {
		m.current.cancel()
		if m.current.conn != nil {
			_ = m.current.conn.Close()
		}
		m.current.status.Payload = ""
	}
	m.mu.Unlock()
	_ = m.listener.Close()
}

func Snapshot() string {
	m := currentManager()
	if m == nil {
		return `{"state":"off"}`
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	s := Status{State: "idle"}
	if m.current != nil {
		s = m.current.status
	}
	data, _ := json.Marshal(s)
	return string(data)
}

func (m *manager) claim(direction, name string) (*transfer, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.stopped || m.current != nil {
		return nil, errors.New("share is busy")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	t := &transfer{status: Status{ID: randomID(), State: "connecting", Direction: direction, Peer: cleanName(name)},
		confirm: make(chan bool, 1), complete: make(chan bool, 1), ctx: ctx, cancel: cancel}
	m.current = t
	go func() {
		<-ctx.Done()
		m.mu.Lock()
		defer m.mu.Unlock()
		if t.conn != nil {
			_ = t.conn.Close()
		}
		if t.status.State != "done" {
			t.status.State = "error"
			t.status.Payload = ""
		}
	}()
	return t, nil
}

func localAddress(address string) bool {
	h, _, err := net.SplitHostPort(address)
	if err != nil {
		return false
	}
	ip := net.ParseIP(strings.Split(h, "%")[0])
	return ip != nil && (ip.IsPrivate() || ip.IsLinkLocalUnicast() || ip.IsLoopback())
}

func Send(address, raw string) (string, error) {
	if !localAddress(address) {
		return "", errors.New("a local network address is required")
	}
	payload, err := ValidateProfile(raw)
	if err != nil {
		return "", err
	}
	m := currentManager()
	if m == nil {
		return "", errors.New("share is not started")
	}
	t, err := m.claim("send", "VBridge")
	if err != nil {
		return "", err
	}
	go func() {
		defer t.cancel()
		// Self-signed TLS is authenticated by the mandatory exporter-derived
		// comparison code on BOTH devices, before any profile bytes are sent.
		conn, err := (&tls.Dialer{Config: &tls.Config{MinVersion: tls.VersionTLS13, NextProtos: []string{"vbridge-share/1"},
			InsecureSkipVerify: true}}).DialContext(t.ctx, "tcp", address) // SAS-authenticated, not PKI.
		if err != nil {
			return
		}
		defer conn.Close()
		m.mu.Lock()
		t.conn = conn.(*tls.Conn).NetConn()
		m.mu.Unlock()
		_ = conn.SetDeadline(time.Now().Add(2 * time.Minute))
		var profile Profile
		_ = json.Unmarshal([]byte(payload), &profile)
		if writeFrame(conn, []byte(m.name)) != nil {
			return
		}
		peer, err := readFrame(conn, 256)
		if err != nil {
			return
		}
		if writeFrame(conn, []byte(profile.Name)) != nil {
			return
		}
		if !m.pair(t, conn.(*tls.Conn), string(peer), profile.Name) {
			return
		}
		m.setState(t, "sending", "")
		if writeFrame(conn, []byte(payload)) != nil {
			return
		}
		ack, err := readFrame(conn, 16)
		if err == nil && string(ack) == "saved" {
			m.setState(t, "done", "")
		}
	}()
	return t.status.ID, nil
}

func (m *manager) accept() {
	for {
		raw, err := m.listener.Accept()
		if err != nil {
			return
		}
		if !localAddress(raw.RemoteAddr().String()) {
			_ = raw.Close()
			continue
		}
		select {
		case m.handshakes <- struct{}{}:
			go m.receive(raw)
		default:
			_ = raw.Close()
		}
	}
}

func (m *manager) receive(raw net.Conn) {
	defer func() { <-m.handshakes; _ = raw.Close() }()
	_ = raw.SetDeadline(time.Now().Add(10 * time.Second))
	conn := tls.Server(raw, m.config)
	if conn.Handshake() != nil {
		return
	}
	peer, err := readFrame(conn, 256)
	if err != nil {
		return
	}
	t, err := m.claim("receive", string(peer))
	if err != nil {
		return
	}
	defer t.cancel()
	m.mu.Lock()
	t.conn = raw
	m.mu.Unlock()
	_ = conn.SetDeadline(time.Now().Add(2 * time.Minute))
	if writeFrame(conn, []byte(m.name)) != nil {
		return
	}
	name, err := readFrame(conn, 256)
	if err != nil {
		return
	}
	if !m.pair(t, conn, string(peer), cleanName(string(name))) {
		return
	}
	m.setState(t, "receiving", "")
	data, err := readFrame(conn, maxFrame)
	if err != nil {
		return
	}
	payload, err := ValidateProfile(string(data))
	if err != nil {
		return
	}
	m.setState(t, "received", payload)
	select {
	case ok := <-t.complete:
		if ok && writeFrame(conn, []byte("saved")) == nil {
			m.setState(t, "done", "")
		}
	case <-t.ctx.Done():
	}
}

func (m *manager) pair(t *transfer, conn *tls.Conn, peer, profile string) bool {
	state := conn.ConnectionState()
	if state.NegotiatedProtocol != "vbridge-share/1" {
		return false
	}
	key, err := state.ExportKeyingMaterial("vbridge-share-v1-confirm", nil, 32)
	if err != nil {
		return false
	}
	code := fmt.Sprintf("%06d", binary.BigEndian.Uint32(key[:4])%1000000)
	m.mu.Lock()
	t.status.Peer, t.status.ProfileName, t.status.Code, t.status.State = cleanName(peer), profile, code, "confirm"
	m.mu.Unlock()
	select {
	case accepted := <-t.confirm:
		if !accepted {
			return false
		}
	case <-t.ctx.Done():
		return false
	}
	if writeFrame(conn, []byte("approved")) != nil {
		return false
	}
	ack, err := readFrame(conn, 16)
	return err == nil && string(ack) == "approved"
}

func (m *manager) setState(t *transfer, state, payload string) {
	m.mu.Lock()
	defer m.mu.Unlock()
	t.status.State, t.status.Payload = state, payload
}

func Confirm(id, code string, accept bool) {
	m := currentManager()
	if m == nil {
		return
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	t := m.current
	if t == nil || t.status.ID != id || t.status.Code != code || t.status.State != "confirm" {
		return
	}
	if !accept {
		t.cancel()
		return
	}
	select {
	case t.confirm <- true:
		t.status.State = "waiting"
	default:
	}
}

// Complete acknowledges durable local import; TLS delivery alone is not success.
func Complete(id string, saved bool) {
	m := currentManager()
	if m == nil {
		return
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	if t := m.current; t != nil && t.status.ID == id && t.status.State == "received" {
		select {
		case t.complete <- saved:
			t.status.State = "saving"
			t.status.Payload = ""
		default:
		}
	}
}

func Clear(id string) {
	m := currentManager()
	if m == nil {
		return
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	if t := m.current; t != nil && t.status.ID == id {
		t.status.Payload = ""
		t.cancel()
		if t.conn != nil {
			_ = t.conn.Close()
		}
		m.current = nil
	}
}

func writeFrame(w io.Writer, body []byte) error {
	if len(body) > maxFrame {
		return errors.New("frame too large")
	}
	var header [4]byte
	binary.BigEndian.PutUint32(header[:], uint32(len(body)))
	if _, err := w.Write(header[:]); err != nil {
		return err
	}
	_, err := io.Copy(w, strings.NewReader(string(body)))
	return err
}

func readFrame(r io.Reader, limit uint32) ([]byte, error) {
	var header [4]byte
	if _, err := io.ReadFull(r, header[:]); err != nil {
		return nil, err
	}
	n := binary.BigEndian.Uint32(header[:])
	if n > limit {
		return nil, errors.New("frame too large")
	}
	body := make([]byte, n)
	_, err := io.ReadFull(r, body)
	return body, err
}

// Control is the same JSON API for Apple's C bridge and Android's gomobile bridge.
// No request, response, profile or peer address is written to application logs.
func Control(raw string) string {
	var q struct {
		Command  string `json:"command"`
		Name     string `json:"name"`
		Address  string `json:"address"`
		Profile  string `json:"profile"`
		ID       string `json:"id"`
		Code     string `json:"code"`
		Accepted bool   `json:"accepted"`
	}
	bad := `{"error":"VBridge Share request failed"}`
	if len(raw) > 196608 || json.Unmarshal([]byte(raw), &q) != nil {
		return bad
	}
	switch q.Command {
	case "start":
		value, err := Start(q.Name)
		if err == nil {
			return value
		}
	case "stop":
		Stop()
		return `{}`
	case "status":
		return Snapshot()
	case "send":
		id, err := Send(q.Address, q.Profile)
		if err == nil {
			data, _ := json.Marshal(map[string]string{"id": id})
			return string(data)
		}
	case "confirm":
		Confirm(q.ID, q.Code, q.Accepted)
		return `{}`
	case "complete":
		Complete(q.ID, q.Accepted)
		return `{}`
	case "clear":
		Clear(q.ID)
		return `{}`
	}
	return bad
}
