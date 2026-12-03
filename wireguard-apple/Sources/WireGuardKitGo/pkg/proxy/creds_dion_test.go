package proxy

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/cookiejar"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func TestDIONLinks(t *testing.T) {
	for _, link := range []string{"Room_123", "dion://Room_123", "dion://event/Room_123", "https://dion.vc/event/Room_123?source=share#metadata"} {
		got, err := NormalizeDIONLink(link)
		if err != nil || got != "dion://Room_123" {
			t.Fatalf("normalization: %q, %v", got, err)
		}
	}
	for _, link := range []string{"", "https://vk.ru/call/join/Room_123", "https://dion.vc.evil.example/event/room", "https://user@dion.vc/event/room", "https://dion.vc:443/event/room", "https://dion.vc/event/a/b", "dion://", "room%2Fextra", "a b", "https://dion.vc/event/a%0Ab"} {
		if _, err := NormalizeDIONLink(link); err == nil {
			t.Fatalf("invalid DION input accepted: %q", link)
		}
	}
}

func TestDIONICE(t *testing.T) {
	cred, err := dionTURNCreds(json.RawMessage(`{"ice_servers":[{"urls":["stun:stun.example:3478"]},{"urls":["turns:tls.example:5349","turn:relay.example:3478?transport=udp","turn:[2001:db8::1]:3478?transport=tcp"],"username":"user","credential":"password"}]}`))
	if err != nil || cred.Address != "relay.example:3478" || len(cred.Addresses) != 1 || cred.Transport != "udp" || cred.Username != "user" || cred.Password != "password" {
		t.Fatalf("ICE extraction: %+v, %v", cred, err)
	}
	for _, raw := range []string{`{}`, `{"ice_servers":[{"urls":["stun:host:3478"]}]}`, `{"ice_servers":[{"urls":["turns:host:5349"],"username":"u","credential":"p"}]}`, `{"ice_servers":[{"urls":["turn:host:99999","turn:user@host:3478"],"username":"u","credential":"p"}]}`} {
		if _, err := dionTURNCreds(json.RawMessage(raw)); err == nil {
			t.Fatal("unsupported ICE configuration accepted")
		}
	}
}

func TestDIONGuestBootstrap(t *testing.T) {
	for _, mode := range []string{"success", "forbidden", "stun", "cancel"} {
		t.Run(mode, func(t *testing.T) {
			ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
			defer cancel()
			var base string
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if r.Header.Get("Authorization") != "" && r.URL.Path != "/conference/v1/connect/wss" {
					t.Error("guest token sent to wrong endpoint")
				}
				switch r.URL.Path {
				case "/event/room":
					http.SetCookie(w, &http.Cookie{Name: "prime", Value: "ok", Path: "/"})
					w.Write([]byte("<html>room</html>"))
				case "/conference/v1/events/slug/room":
					json.NewEncoder(w).Encode(map[string]string{"id": "event-id"})
				case "/platform/v1/users/register/guest":
					if mode == "forbidden" {
						w.WriteHeader(403)
						w.Write([]byte("private-token-must-not-leak"))
						return
					}
					if _, err := r.Cookie("prime"); err != nil {
						t.Error("missing primed cookie")
					}
					var body map[string]string
					json.NewDecoder(r.Body).Decode(&body)
					if r.Method != "POST" || body["event_id"] != "event-id" || body["name"] == "" {
						t.Error("invalid guest registration")
					}
					json.NewEncoder(w).Encode(map[string]string{"access_token": "private-token-must-not-leak"})
				case "/conference/v1/connect/wss":
					if r.Header.Get("Authorization") != "Bearer private-token-must-not-leak" {
						t.Error("guest token missing")
					}
					json.NewEncoder(w).Encode(map[string]string{"url": "ws" + strings.TrimPrefix(base, "http") + "/socket?ticket=private-token-must-not-leak"})
				case "/socket":
					if r.URL.Query().Get("socket_version") != "2.0" {
						t.Error("missing socket version")
					}
					upgrader := websocket.Upgrader{CheckOrigin: func(*http.Request) bool { return true }}
					ws, err := upgrader.Upgrade(w, r, nil)
					if err != nil {
						return
					}
					defer ws.Close()
					ws.WriteJSON(map[string]string{"method": "server:notify:main:connected"})
					var sub struct {
						Method string         `json:"method"`
						Params map[string]any `json:"params"`
					}
					if ws.ReadJSON(&sub) != nil {
						return
					}
					if sub.Method != "client:main:request:subscribe:conference" || sub.Params["event_id"] != "event-id" || sub.Params["conf_user_session_id"] == "" {
						t.Error("invalid subscription")
					}
					if mode == "cancel" {
						cancel()
						ws.ReadMessage()
						return
					}
					servers := []map[string]any{{"urls": []string{"turn:relay.example:3478?transport=udp"}, "username": "user", "credential": "password"}}
					if mode == "stun" {
						servers = []map[string]any{{"urls": []string{"stun:relay.example:3478"}}}
					}
					ws.WriteJSON(map[string]any{"method": "server:you_joined", "params": map[string]any{"ice_servers": servers}})
				default:
					t.Errorf("unexpected endpoint: %s", r.URL.Path)
					http.NotFound(w, r)
				}
			}))
			defer server.Close()
			base = server.URL
			client := server.Client()
			client.Jar, _ = cookiejar.New(nil)
			creds, err := fetchDIONCreds(ctx, "room", client, base, base, websocket.DefaultDialer)
			if mode == "success" {
				if err != nil || creds.Address != "relay.example:3478" {
					t.Fatalf("guest bootstrap: %+v, %v", creds, err)
				}
			} else {
				if err == nil {
					t.Fatal("expected guest bootstrap failure")
				}
				if strings.Contains(err.Error(), "private-token-must-not-leak") {
					t.Fatal("secret in diagnostics")
				}
				if mode == "cancel" && !errors.Is(err, context.Canceled) {
					t.Fatalf("cancellation lost: %v", err)
				}
			}
		})
	}
}

func TestDIONDoesNotUseVKAccount(t *testing.T) {
	SetVKCookieAuth(true, "", []string{"vk-saved-call"})
	defer SetVKCookieAuth(false, "", nil)
	_, err := GetVKCreds("dion://", nil, "", "", 0, 0, "", "")
	if err == nil || !strings.HasPrefix(err.Error(), "DION:") || errors.Is(err, ErrVKCookieRejected) {
		t.Fatalf("DION entered VK auth: %v", err)
	}
}

func TestDIONTransportAndReuseDeadline(t *testing.T) {
	for _, tc := range []struct{ urls, transport, address string }{
		{`["turn:relay.example:3478"]`, "udp", "relay.example:3478"},
		{`["turn:tcp.example:443?transport=tcp","turn:udp.example:3478?transport=udp"]`, "tcp", "tcp.example:443"},
		{`["turn:invalid.example:3478?transport=sctp","turn:udp.example:3478?transport=udp"]`, "udp", "udp.example:3478"},
	} {
		c, err := dionTURNCreds(json.RawMessage(`{"ice_servers":[{"urls":` + tc.urls + `,"username":"opaque-dion-user","credential":"p"}]}`))
		if err != nil {
			t.Fatal(err)
		}
		if c.Transport != tc.transport || c.Address != tc.address || len(c.Addresses) != 1 {
			t.Fatalf("transport metadata mismatch: %+v", c)
		}
		if c.UseUDP(false) != (tc.transport == "udp") || c.UseUDP(true) != (tc.transport == "udp") {
			t.Fatal("profile preference overrode advertised DION transport")
		}
		if c.RefreshAfter.IsZero() || time.Until(c.RefreshAfter) <= 0 || time.Until(c.RefreshAfter) > 5*time.Minute {
			t.Fatal("DION reuse deadline is not bounded")
		}
		if !entryIsFresh(credPoolEntry{creds: c}) {
			t.Fatal("opaque DION username rejected by VK freshness policy")
		}
		cp := &credPool{pool: []credPoolEntry{{creds: c}}}
		if cp.countWithUsableCredsLocked() != 1 {
			t.Fatal("DION pool capacity incorrectly reports zero")
		}
		c.RefreshAfter = time.Now().Add(-time.Second)
		if entryIsFresh(credPoolEntry{creds: c}) || cp.countWithUsableCredsLocked() != 0 {
			t.Fatal("expired DION local deadline reused")
		}
	}
	if (TURNCreds{}).UseUDP(false) || !(TURNCreds{}).UseUDP(true) {
		t.Fatal("VK transport preference changed")
	}
	if entryIsFresh(credPoolEntry{creds: &TURNCreds{Username: "opaque-vk-user"}}) {
		t.Fatal("legacy VK malformed username policy changed")
	}
}
