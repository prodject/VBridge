package subscription

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func validPayload() []byte {
	return []byte(`{"version":1,"name":"Devices","updatedAt":1734300000000,"servers":[{"provider":"srtp","peer":"host:57000","link":"vbridge://YQ==","useDION":false},{"id":"csqtt:10.0.0.3:phone","provider":"csqtt","peer":"[2001:db8::1]:46000","link":"csqtt://example","turn":"vk"},{"provider":"unknown","enabled":false}]}`)
}

func TestParseFormatsIdentityAndDION(t *testing.T) {
	for _, raw := range [][]byte{validPayload(), []byte(base64.StdEncoding.EncodeToString(validPayload())), []byte(base64.RawURLEncoding.EncodeToString(validPayload()))} {
		result, err := Parse(raw)
		if err != nil {
			t.Fatal(err)
		}
		if len(result.Servers) != 2 || len(result.Servers[0].ID) != 17 || result.Servers[0].ID[:5] != "srtp:" {
			t.Fatal("wrong fallback identity or disabled filtering")
		}
		for _, entry := range result.Servers {
			if !entry.UseDION || entry.Turn != "dion:auto" {
				t.Fatal("VK metadata leaked into subscription provider")
			}
		}
	}
	for _, raw := range []string{`{"version":1,"servers":[]}`, `{"version":1,"expiresAt":0,"servers":[]}`} {
		if _, err := Parse([]byte(raw)); err != nil {
			t.Fatal(err)
		}
	}
}

func TestParseRejectsAmbiguousOrPartialPayloads(t *testing.T) {
	invalid := []string{`{"error":"not found"}`, `{"version":2,"servers":[]}`, `{"version":1,"servers":null}`, `{"version":1}`, `{"version":1,"servers":[{"provider":"unknown","link":"x"}]}`, `{"version":1,"servers":[{"provider":"srtp","link":"vbridge://a","id":"same"},{"provider":"srtp","link":"vbridge://b","id":"same"}]}`, `{"version":1,"servers":[{"provider":"srtp","peer":"host:0","link":"vbridge://a"}]}`, `not json`, strings.Repeat("a", MaxBytes+1)}
	for _, raw := range invalid {
		if _, err := Parse([]byte(raw)); err == nil {
			t.Fatal("invalid response accepted")
		}
	}
}

func TestFetchCacheFailuresAndRedaction(t *testing.T) {
	status := 200
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Cache-Control") != "no-cache" {
			t.Error("manual refresh can receive a stale cache")
		}
		w.Header().Set("ETag", `"one"`)
		if status == 304 && r.Header.Get("If-None-Match") != `"one"` {
			t.Error("missing conditional request")
		}
		w.WriteHeader(status)
		if status == 200 {
			_, _ = w.Write(validPayload())
		}
	}))
	defer server.Close()
	result, err := Fetch(context.Background(), server.URL+"/sub/secret-capability", "")
	if err != nil || result.Payload == nil || len(result.ID) != 16 {
		t.Fatal("valid fetch failed")
	}
	status = 304
	cached, err := Fetch(context.Background(), server.URL, `"one"`)
	if err != nil || !cached.NotModified || cached.Payload != nil {
		t.Fatal("invalid cache mapping")
	}
	for _, code := range []int{404, 410, 500} {
		status = code
		if _, err = Fetch(context.Background(), server.URL+"/sub/secret-capability", ""); err == nil || strings.Contains(err.Error(), "secret-capability") || strings.Contains(err.Error(), server.URL) {
			t.Fatal("missing error or leaked URL")
		}
	}
	expired := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"version":1,"expiresAt":1,"servers":[]}`))
	}))
	defer expired.Close()
	if _, err = Fetch(context.Background(), expired.URL, ""); err == nil || err.(*Error).Code != "expired" {
		t.Fatal("static expired subscription accepted")
	}
}

func TestRedirectsCarryNoCapabilityReferrer(t *testing.T) {
	destination := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Referer") != "" {
			t.Error("redirect leaked capability URL")
		}
		_, _ = w.Write(validPayload())
	}))
	defer destination.Close()
	source := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { http.Redirect(w, r, destination.URL, http.StatusFound) }))
	defer source.Close()
	if _, err := Fetch(context.Background(), source.URL+"/private-capability", ""); err != nil {
		t.Fatal(err)
	}
	tls := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {}))
	defer tls.Close()
	if _, err := Fetch(context.Background(), tls.URL+"/secret", ""); err == nil || strings.Contains(err.Error(), "secret") {
		t.Fatal("untrusted TLS was accepted or URL leaked")
	}
}

func TestExplicitHTTPAuthenticationDoesNotLeakAcrossOrigins(t *testing.T) {
	destination := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "" {
			t.Error("redirect leaked authentication")
		}
		_, _ = w.Write(validPayload())
	}))
	defer destination.Close()
	source := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		user, password, ok := r.BasicAuth()
		if !ok || user != "user" || password != "pass" {
			t.Error("explicit HTTP authentication was lost")
		}
		http.Redirect(w, r, destination.URL, http.StatusFound)
	}))
	defer source.Close()
	raw := strings.Replace(source.URL, "http://", "http://user:pass@", 1)
	if _, err := Fetch(context.Background(), raw, ""); err != nil {
		t.Fatal(err)
	}
}

func TestNormalizeURLAndContractRoundTrip(t *testing.T) {
	normalized, err := NormalizeURL(" HTTP://host:18080/sub/token#label ")
	if err != nil || normalized != "http://host:18080/sub/token" {
		t.Fatal("wrong URL normalization")
	}
	for _, url := range []string{"file:///secret", "ftp://host/sub/token", "http://host:70000/sub/token", "not-a-url"} {
		if _, err := NormalizeURL(url); err == nil {
			t.Fatal("invalid URL accepted")
		}
	}
	result, err := Parse(validPayload())
	if err != nil {
		t.Fatal(err)
	}
	data, _ := json.Marshal(result)
	if _, err = Parse(data); err != nil {
		t.Fatal("normalized contract did not round-trip")
	}
}
