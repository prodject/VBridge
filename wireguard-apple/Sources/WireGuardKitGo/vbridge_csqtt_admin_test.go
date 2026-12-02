package main

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"net/http"
	"net/http/cookiejar"
	"net/http/httptest"
	"net/url"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/amnezia-vpn/amneziawg-apple/pkg/csqtt25"
)

type csqttAPIFixture struct {
	mu                         sync.Mutex
	api                        *csqttAdminAPI
	rows                       []csqttAPIClient
	logins, logouts, mutations int
	lastMethod, lastPath       string
	lastBody                   map[string]any
	warning                    string
	failLogin, omitCookie      bool
	failStatus                 int
}

func newCSQTTAPIFixture(t *testing.T) *csqttAPIFixture {
	t.Helper()
	password := "client/pw+%?"
	link, err := csqtt25.EncodeLink(csqtt25.Link{Host: "127.0.0.1", Port: 46100, Password: password, Hashes: []string{"abcdefghijklmnop", "qrstuvwxyzABCDEF"}})
	if err != nil {
		t.Fatal(err)
	}
	n := 12
	f := &csqttAPIFixture{rows: []csqttAPIClient{{Password: password, Name: "Client", PeerPort: 46100, LocalPort: 9000, Workers: &n, Hashes: "abcdefghijklmnop,qrstuvwxyzABCDEF", Active: true, Expires: time.Now().Unix() + 86400*30, IP: "10.66.67.3", Link: link, Sessions: 5, Up: 100, Down: 200}}}
	decodeLogin := func(value string) string {
		data, err := base64.StdEncoding.DecodeString(strings.TrimPrefix(value, "c1:"))
		if err != nil {
			return ""
		}
		for i := range data {
			data[i] -= 47
		}
		return string(data)
	}
	server := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		f.mu.Lock()
		defer f.mu.Unlock()
		if r.Host != "vpn.example:46002" {
			t.Errorf("API Host = %q", r.Host)
		}
		if r.URL.Path == "/api/login" {
			f.logins++
			var credentials map[string]string
			if err := json.NewDecoder(r.Body).Decode(&credentials); err != nil {
				t.Error(err)
			}
			if decodeLogin(credentials["user"]) != "admin" || decodeLogin(credentials["pass"]) != "пароль+/=" {
				t.Error("login encoding mismatch")
			}
			if f.failLogin {
				http.Error(w, "invalid credentials", 401)
				return
			}
			if !f.omitCookie {
				http.SetCookie(w, &http.Cookie{Name: "csqtt_session", Value: "session", Path: "/", Secure: true, HttpOnly: true})
			}
			_, _ = w.Write([]byte("ok"))
			return
		}
		cookie, err := r.Cookie("csqtt_session")
		if err != nil || cookie.Value != "session" {
			t.Error("request has no session")
			http.Error(w, "unauthorized", 401)
			return
		}
		if r.URL.Path == "/api/logout" {
			f.logouts++
			http.SetCookie(w, &http.Cookie{Name: "csqtt_session", Value: "", Path: "/", MaxAge: -1})
			return
		}
		if r.Method == http.MethodGet && r.URL.Path == "/api/clients" {
			_ = json.NewEncoder(w).Encode(f.rows)
			return
		}
		f.mutations++
		f.lastPath = r.URL.EscapedPath()
		f.lastMethod = r.Method
		f.lastBody = nil
		if r.Body != nil && r.ContentLength > 0 {
			_ = json.NewDecoder(r.Body).Decode(&f.lastBody)
		}
		if f.failStatus != 0 {
			http.Error(w, "request refused", f.failStatus)
			return
		}
		if r.URL.Path == "/api/clients/batch-toggle" {
			f.rows[0].Active = f.lastBody["active"].(bool)
			_ = json.NewEncoder(w).Encode(map[string]any{"ok": true, "updated": 1})
			return
		}
		if f.warning != "" {
			w.Header().Set("x-csqtt-reload-error", f.warning)
		}
		_ = json.NewEncoder(w).Encode(map[string]any{"reload_error": nil, "ok": true})
	}))
	t.Cleanup(server.Close)
	client := server.Client()
	client.Jar, _ = cookiejar.New(nil)
	client.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
	f.api = &csqttAdminAPI{client: client, baseURL: server.URL, host: "vpn.example:46002"}
	return f
}

func (f *csqttAPIFixture) request(action string) csqttAdminRequest {
	return csqttAdminRequest{Action: action, Host: "vpn.example", WebUser: "admin", WebPassword: "пароль+/=", ClientPassword: "client/pw+%?", Days: 30, Workers: 12, PeerPort: 46100, LocalPort: 9000, VKHash: "abcdefghijklmnop,qrstuvwxyzABCDEF", Label: "Client"}
}

func TestCSQTTAdminListAndEncryptedShareLink(t *testing.T) {
	f := newCSQTTAPIFixture(t)
	response := f.api.execute(context.Background(), f.request("list"))
	if !response.OK || response.State == nil || len(response.State.Passwords) != 1 {
		t.Fatalf("list: %+v", response)
	}
	row := response.State.Passwords[0]
	if row.Status != "active" || row.ActiveSessions != 5 || row.Workers == nil || *row.Workers != 12 || row.DownBytes != 200 || row.Ports != "46100,0,9000" || row.VKHash != "abcdefghijklmnop,qrstuvwxyzABCDEF" {
		t.Fatalf("mapped client: %+v", row)
	}
	link, err := csqtt25.DecodeLink(row.QuickLink)
	if err != nil || link.Host != "vpn.example" || link.Password != row.Password || len(link.Hashes) != 2 {
		t.Fatalf("share link: %+v, %v", link, err)
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.logins != 1 || f.logouts != 1 {
		t.Fatalf("session lifecycle %d/%d", f.logins, f.logouts)
	}
}

func TestCSQTTAdminCreateSendsVersion25Fields(t *testing.T) {
	f := newCSQTTAPIFixture(t)
	r := f.request("create")
	r.NewPassword = "custom+/="
	r.Days = 0
	response := f.api.execute(context.Background(), r)
	if !response.OK {
		t.Fatal(response.Message)
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.lastPath != "/api/clients" || f.lastMethod != "POST" {
		t.Fatalf("create endpoint %s %s", f.lastMethod, f.lastPath)
	}
	for key, want := range map[string]any{"name": "Client", "password": "custom+/=", "workers": float64(12), "peer_port": float64(46100), "local_port": float64(9000), "days": float64(0), "hash": "abcdefghijklmnop,qrstuvwxyzABCDEF", "vk_token": false} {
		if f.lastBody[key] != want {
			t.Errorf("%s = %#v; want %#v", key, f.lastBody[key], want)
		}
	}
	if _, ok := f.lastBody["wg_port"]; ok {
		t.Fatal("sent obsolete WG port")
	}
}

func TestCSQTTAdminMutationEndpointsAndPasswordEscaping(t *testing.T) {
	for action, suffix := range map[string]string{"update": "", "delete": "", "unbind": "/unbind", "reset-traffic": "/reset-traffic", "extend": "/extend"} {
		t.Run(action, func(t *testing.T) {
			f := newCSQTTAPIFixture(t)
			result := f.api.execute(context.Background(), f.request(action))
			if !result.OK {
				t.Fatal(result.Message)
			}
			f.mu.Lock()
			defer f.mu.Unlock()
			if f.lastPath != "/api/clients/"+url.PathEscape("client/pw+%?")+suffix {
				t.Fatalf("wrong escaped path: %s", f.lastPath)
			}
			if action == "delete" && f.lastMethod != "DELETE" {
				t.Fatal("delete was not DELETE")
			}
			if action == "update" && f.lastBody["hash"] != "abcdefghijklmnop,qrstuvwxyzABCDEF" {
				t.Fatal("edit lost VK calls")
			}
			if action == "extend" && f.lastBody["days"] != float64(30) {
				t.Fatal("extension lost its duration")
			}
			if f.logouts != 1 {
				t.Fatal("admin session leaked")
			}
		})
	}
}

func TestCSQTTAdminActivationIsIdempotent(t *testing.T) {
	f := newCSQTTAPIFixture(t)
	for _, action := range []string{"activate", "deactivate", "deactivate"} {
		if response := f.api.execute(context.Background(), f.request(action)); !response.OK {
			t.Fatal(response.Message)
		}
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.mutations != 3 || f.rows[0].Active || f.lastPath != "/api/clients/batch-toggle" {
		t.Fatal("repeated access setter did not keep the requested state")
	}
}

func TestCSQTTAdminProtectsOwnerAndExpiredAccess(t *testing.T) {
	for _, action := range []string{"delete", "activate", "deactivate", "extend"} {
		t.Run("owner-"+action, func(t *testing.T) {
			f := newCSQTTAPIFixture(t)
			f.mu.Lock()
			f.rows[0].IP = "10.66.67.2"
			f.mu.Unlock()
			if response := f.api.execute(context.Background(), f.request(action)); response.OK {
				t.Fatal("owner action accepted")
			}
			f.mu.Lock()
			defer f.mu.Unlock()
			if f.mutations != 0 {
				t.Fatal("owner was modified")
			}
		})
	}
	f := newCSQTTAPIFixture(t)
	f.mu.Lock()
	f.rows[0].Expires = time.Now().Unix() - 10
	f.rows[0].Active = false
	f.mu.Unlock()
	if f.api.execute(context.Background(), f.request("activate")).OK {
		t.Fatal("expired access toggled")
	}
}

func TestCSQTTAdminAuthenticationFailuresDoNotMutate(t *testing.T) {
	for _, missingCookie := range []bool{false, true} {
		f := newCSQTTAPIFixture(t)
		f.mu.Lock()
		f.omitCookie = missingCookie
		f.failLogin = !missingCookie
		f.mu.Unlock()
		if f.api.execute(context.Background(), f.request("delete")).OK {
			t.Fatal("failed auth accepted")
		}
		f.mu.Lock()
		if f.mutations != 0 {
			t.Error("auth failure mutated clients")
		}
		f.mu.Unlock()
	}
}

func TestCSQTTAdminSavedWarningIsNotRetried(t *testing.T) {
	f := newCSQTTAPIFixture(t)
	f.mu.Lock()
	f.warning = "saved but reload failed"
	f.mu.Unlock()
	result := f.api.execute(context.Background(), f.request("create"))
	if !result.OK || result.Warning == "" {
		t.Fatalf("saved warning: %+v", result)
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.mutations != 1 {
		t.Fatal("create was retried")
	}
}

func TestCSQTTAdminRequestValidation(t *testing.T) {
	valid := csqttAdminRequest{Action: "create", Host: "vpn.example", Password: "ssh", WebPassword: "web", Days: 0, Workers: 0}
	valid.normalize()
	if err := valid.validate(); err != nil {
		t.Fatal(err)
	}
	for _, workers := range []int{-1, 1, 2, 101} {
		r := valid
		r.Workers = workers
		if r.validate() == nil {
			t.Fatalf("invalid workers %d accepted", workers)
		}
	}
	r := valid
	r.UseVKToken = true
	r.VKHash = "hash"
	if r.validate() == nil {
		t.Fatal("token and hashes accepted together")
	}
	r = valid
	r.Action = "delete"
	if r.validate() == nil {
		t.Fatal("empty client password accepted")
	}
	r = valid
	r.Action = "extend"
	r.ClientPassword = "pw"
	if r.validate() == nil {
		t.Fatal("zero-day extension accepted")
	}
}

func TestCSQTTAdminRejectsLegacyLinkAndPreservesToken(t *testing.T) {
	if _, err := csqttClientInfo(csqttAPIClient{Password: "pw", Link: "csqtt://pw@host:46000"}, "public.example"); err == nil {
		t.Fatal("legacy link accepted")
	}
	link, err := csqtt25.EncodeLink(csqtt25.Link{Host: "127.0.0.1", Port: 46000, Password: "pw", Token: "token+/="})
	if err != nil {
		t.Fatal(err)
	}
	row, err := csqttClientInfo(csqttAPIClient{Password: "pw", Link: link, UseToken: true, PeerPort: 46000}, "2001:db8::1")
	if err != nil {
		t.Fatal(err)
	}
	decoded, err := csqtt25.DecodeLink(row.QuickLink)
	if err != nil || decoded.Host != "2001:db8::1" || decoded.Token != "token+/=" {
		t.Fatalf("token link corrupted: %+v, %v", decoded, err)
	}
}

func TestCSQTTAdminNormalizesVKCallURLs(t *testing.T) {
	got, err := normalizeCSQTTHashes(" https://vk.com/call/join/abcdefghijklmnop?from=link , https://vk.ru/call/join/qrstuvwxyzABCDEF ")
	if err != nil || got != "abcdefghijklmnop,qrstuvwxyzABCDEF" {
		t.Fatalf("normalized calls: %q, %v", got, err)
	}
	for _, bad := range []string{"short", "https://other.example/call/join/abcdefghijklmnop", "abcdefghijklmnop,", strings.Repeat("abcdefghijklmnop,", 6) + "abcdefghijklmnop"} {
		if _, err := normalizeCSQTTHashes(bad); err == nil {
			t.Fatalf("accepted invalid calls %q", bad)
		}
	}
}

func TestCSQTTAdminDoesNotCreateOnLegacyServer(t *testing.T) {
	f := newCSQTTAPIFixture(t)
	f.mu.Lock()
	f.rows[0].Link = "csqtt://password@server:46000"
	f.mu.Unlock()
	if f.api.execute(context.Background(), f.request("create")).OK {
		t.Fatal("created on unsupported server")
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.mutations != 0 {
		t.Fatal("unsupported server mutated")
	}
}

func TestCSQTTAdminFailedMutationIsNotRetried(t *testing.T) {
	for _, status := range []int{400, 500} {
		f := newCSQTTAPIFixture(t)
		f.mu.Lock()
		f.failStatus = status
		f.mu.Unlock()
		if f.api.execute(context.Background(), f.request("create")).OK {
			t.Fatal("failed mutation reported success")
		}
		f.mu.Lock()
		if f.mutations != 1 || f.logouts != 1 {
			t.Errorf("failure retried or session leaked: %d / %d", f.mutations, f.logouts)
		}
		f.mu.Unlock()
	}
}
