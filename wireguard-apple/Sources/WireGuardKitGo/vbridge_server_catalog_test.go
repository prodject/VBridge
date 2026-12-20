package main

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"strings"
	"testing"

	"github.com/amnezia-vpn/amneziawg-apple/pkg/csqtt25"
)

func TestServerCatalogSRTP(t *testing.T) {
	rows := []srtpAdminClient{{PublicKey: "public-key", Label: "Phone", Config: "[Interface]\nPrivateKey = test\n"}}
	clients, err := catalogSRTPClients("2001:db8::1", 59999, rows)
	if err != nil {
		t.Fatal(err)
	}
	if len(clients) != 1 || clients[0].ID != "srtp:public-key" || clients[0].Peer != "[2001:db8::1]:59999" {
		t.Fatalf("unexpected metadata: %#v", clients)
	}
	raw, err := base64.StdEncoding.DecodeString(strings.TrimPrefix(clients[0].Link, "vbridge://"))
	if err != nil {
		t.Fatal(err)
	}
	var profile struct {
		UseDION bool
		Turn    string
		Peer    string
		WG      string
		UDP     bool
	}
	if err = json.Unmarshal(raw, &profile); err != nil {
		t.Fatal(err)
	}
	if !profile.UseDION || profile.Turn != "dion:auto" || profile.Peer != clients[0].Peer || profile.WG != rows[0].Config || !profile.UDP {
		t.Fatal("wrong DION profile mapping")
	}
	if _, err = catalogSRTPClients("host", 0, rows); err == nil {
		t.Fatal("missing port accepted")
	}
	if _, err = catalogSRTPClients("host", 59999, append(rows, rows[0])); err == nil {
		t.Fatal("duplicate identities accepted")
	}
	if _, err = catalogSRTPClients("host", 59999, []srtpAdminClient{{PublicKey: "key"}}); err == nil {
		t.Fatal("empty config accepted")
	}
}

func TestServerCatalogCSQTTRoundTrip(t *testing.T) {
	fixture := newCSQTTAPIFixture(t)
	clients, err := fixture.api.catalogClients(context.Background(), catalogProbeProtocol{WebUser: "admin", WebPassword: "пароль+/=", PeerPort: 48123}, "2001:db8::2")
	if err != nil {
		t.Fatal(err)
	}
	if len(clients) != 1 || clients[0].ID != "csqtt:10.66.67.3:Client" || clients[0].Peer != "[2001:db8::2]:48123" || !clients[0].Enabled {
		t.Fatalf("unexpected metadata: %#v", clients)
	}
	link, err := csqtt25.DecodeLink(clients[0].Link)
	if err != nil || link.Host != "2001:db8::2" || link.Port != 48123 || link.Password != "client/pw+%?" {
		t.Fatal("wrong CSQTT mapping")
	}
	fixture.mu.Lock()
	defer fixture.mu.Unlock()
	if fixture.logins != 1 || fixture.logouts != 1 || fixture.mutations != 0 {
		t.Fatal("catalog must log out and never mutate clients")
	}
}

func TestServerCatalogCSQTTFailures(t *testing.T) {
	fixture := newCSQTTAPIFixture(t)
	fixture.mu.Lock()
	fixture.failLogin = true
	fixture.mu.Unlock()
	if _, err := fixture.api.catalogClients(context.Background(), catalogProbeProtocol{WebUser: "admin", WebPassword: "пароль+/=", PeerPort: 48123}, "host"); err == nil {
		t.Fatal("invalid login accepted")
	}
	raw, err := csqtt25.EncodeLink(csqtt25.Link{Host: "old.example", Port: 46000, Password: "password", Hashes: []string{"abcdefghijklmnop"}})
	if err != nil {
		t.Fatal(err)
	}
	rows := []csqttAPIClient{{IP: "10.0.0.3", Name: "client", Link: raw, Password: "password", Active: true, Expires: 1}}
	clients, err := catalogCSQTTClients("new.example", 48123, rows)
	if err != nil || clients[0].Enabled {
		t.Fatal("expired client enabled")
	}
	if _, err = catalogCSQTTClients("host", 48123, append(rows, rows[0])); err == nil {
		t.Fatal("duplicate identities accepted")
	}
	rows[0].Password = "mismatch"
	if _, err = catalogCSQTTClients("host", 48123, rows); err == nil {
		t.Fatal("inconsistent password accepted")
	}
	rows[0].Link = "invalid"
	if _, err = catalogCSQTTClients("host", 48123, rows); err == nil {
		t.Fatal("invalid link accepted")
	}
}

func TestServerCatalogMissingIdentity(t *testing.T) {
	clients, err := catalogSRTPClients("host", 57000, []srtpAdminClient{{Config: "config"}})
	if err != nil {
		t.Fatal(err)
	}
	if clients[0].ID != catalogFallbackID("srtp", clients[0].Link) || len(strings.TrimPrefix(clients[0].ID, "srtp:")) != 12 {
		t.Fatal("wrong fallback identity")
	}
	for _, host := range []string{"https://host", "host/path", "host\nsecret", ""} {
		if validCatalogHost(host) {
			t.Fatalf("invalid host accepted: %q", host)
		}
	}
}
