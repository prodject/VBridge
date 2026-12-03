package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/amnezia-vpn/amneziawg-apple/pkg/proxy"
	"testing"
	"time"
)

func TestCSQTTAccountSeedHandoffRetainsOneCallQuota(t *testing.T) {
	proxy.SetVKCookieAuth(true, "remixsid=seed-account", []string{"abcdefghijklmnop"})
	defer proxy.SetVKCookieAuth(false, "", nil)
	const key = "vkcall:2e45e10d-99d8-58ac-b4f8-243bfd36030a"
	var config ProxyConfig
	input := fmt.Sprintf(`{"vk_link":"abcdefghijklmnop","peer_addr":"127.0.0.1:46000","num_conns":20,"csqtt_password":"password","seeded_turn":{"address":"192.0.2.1:3478","addresses":["192.0.2.1:3478","192.0.2.2:3478"],"username":"seed-user","password":"seed-password","quota_key":%q,"refresh_after":%d}}`, key, time.Now().Add(time.Minute).Unix())
	if err := json.Unmarshal([]byte(input), &config); err != nil {
		t.Fatal(err)
	}
	if cred := config.SeededTURN.credentials(); cred.QuotaKey != key || cred.RefreshAfter.IsZero() {
		t.Fatal("Swift/Go handoff lost account metadata")
	}
	r, err := newCSQTTRuntime(config)
	if err != nil {
		t.Fatal(err)
	}
	defer r.Stop()
	fetched := 0
	r.creds.fetch = func(context.Context, string) (*turnCred, error) { fetched++; return nil, errors.New("no other call") }
	var releases []func()
	for id := 1; id <= 10; id++ {
		c, release, err := r.creds.acquire(context.Background(), id, "")
		if err != nil || c == nil || c.quotaKey != key || c.user != "seed-user" {
			t.Fatalf("authenticated seed unavailable: %v", err)
		}
		releases = append(releases, release)
	}
	if fetched != 0 {
		t.Fatal("authenticated preflight repeated login")
	}
	if _, _, err := r.creds.acquire(context.Background(), 11, ""); err == nil {
		t.Fatal("seed endpoints manufactured another call quota")
	}
	for _, release := range releases {
		release()
	}
}
