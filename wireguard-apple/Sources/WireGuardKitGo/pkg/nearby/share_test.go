package nearby

import (
	"crypto/tls"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"net"
	"strings"
	"testing"
	"time"
)

const testProfile = `{"mode":"srtp","name":"Shared SRTP","host":"vpn.example.com","port":57000,"workers":1,"wgQuickConfig":"[Interface]\nPrivateKey = test\n[Peer]\nPublicKey = test","useUDP":true,"useDION":true,"hashes":[]}`

func TestProfileNeverCarriesAuthorization(t *testing.T) {
	if _, err := ValidateProfile(testProfile); err != nil {
		t.Fatal(err)
	}
	for _, field := range []string{"cookie", "token", "dionAuthorization", "refresh_token"} {
		withSecret := strings.TrimSuffix(testProfile, "}") + fmt.Sprintf(",%q:%q}", field, "must-not-transfer")
		if _, err := ValidateProfile(withSecret); err == nil {
			t.Fatalf("accepted forbidden field %s", field)
		}
	}
	for _, address := range []string{"example.com:9000", "8.8.8.8:9000", "[2001:4860:4860::8888]:9000"} {
		if localAddress(address) {
			t.Fatalf("accepted non-local destination %s", address)
		}
	}
}

func shareState(t *testing.T, want string) Status {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		var state Status
		if err := json.Unmarshal([]byte(Snapshot()), &state); err != nil {
			t.Fatal(err)
		}
		if state.State == want {
			return state
		}
		time.Sleep(5 * time.Millisecond)
	}
	t.Fatalf("waiting for %s: %s", want, Snapshot())
	return Status{}
}

func TestTLSRequiresComparisonAndDurableImport(t *testing.T) {
	description, err := Start("receiver")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(Stop)
	var endpoint struct {
		Port int `json:"port"`
	}
	if err := json.Unmarshal([]byte(description), &endpoint); err != nil {
		t.Fatal(err)
	}
	conn, err := tls.Dial("tcp", net.JoinHostPort("127.0.0.1", fmt.Sprint(endpoint.Port)), &tls.Config{
		MinVersion: tls.VersionTLS13, InsecureSkipVerify: true, NextProtos: []string{"vbridge-share/1"},
	})
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(10 * time.Second))
	if err := writeFrame(conn, []byte("sender")); err != nil {
		t.Fatal(err)
	}
	if _, err := readFrame(conn, 256); err != nil {
		t.Fatal(err)
	}
	if err := writeFrame(conn, []byte("Shared SRTP")); err != nil {
		t.Fatal(err)
	}
	state := shareState(t, "confirm")
	if state.Payload != "" {
		t.Fatal("profile exposed before comparison")
	}
	connectionState := conn.ConnectionState()
	key, err := connectionState.ExportKeyingMaterial("vbridge-share-v1-confirm", nil, 32)
	if err != nil {
		t.Fatal(err)
	}
	code := fmt.Sprintf("%06d", binary.BigEndian.Uint32(key[:4])%1000000)
	if code != state.Code {
		t.Fatal("comparison codes differ across TLS endpoints")
	}
	Confirm(state.ID, "invalid-code", true)
	if shareState(t, "confirm").Payload != "" {
		t.Fatal("invalid comparison accepted")
	}
	Confirm(state.ID, code, true)
	if ack, err := readFrame(conn, 16); err != nil || string(ack) != "approved" {
		t.Fatalf("approval: %q, %v", ack, err)
	}
	if err := writeFrame(conn, []byte("approved")); err != nil {
		t.Fatal(err)
	}
	if err := writeFrame(conn, []byte(testProfile)); err != nil {
		t.Fatal(err)
	}
	received := shareState(t, "received")
	if received.Payload == "" {
		t.Fatal("confirmed profile missing")
	}
	ack := make(chan string, 1)
	go func() { body, _ := readFrame(conn, 16); ack <- string(body) }()
	select {
	case <-ack:
		t.Fatal("success acknowledged before durable import")
	case <-time.After(30 * time.Millisecond):
	}
	Complete(state.ID, true)
	select {
	case response := <-ack:
		if response != "saved" {
			t.Fatalf("unexpected result %q", response)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("saved acknowledgement missing")
	}
	if shareState(t, "done").Payload != "" {
		t.Fatal("profile retained after completion")
	}
	Clear(state.ID)
	shareState(t, "idle")
}
