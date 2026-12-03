package mobile

import (
	"context"
	"github.com/amnezia-vpn/amneziawg-apple/pkg/proxy"
	"testing"
	"time"
)

func TestVKAccountRefreshPreservesCallQuota(t *testing.T) {
	cred := proxy.TURNCreds{QuotaKey: "call-a", Username: "old", Password: "p", Address: "192.0.2.1:3478", Addresses: []string{"192.0.2.1:3478", "192.0.2.2:3478"}, RefreshAfter: time.Now().Add(time.Hour)}
	pool := &credentialPool{fetch: func(context.Context, int) (*proxy.TURNCreds, error) { copy := cred; return &copy, nil }}
	var releases []func()
	for id := 1; id <= 9; id++ {
		_, release, err := pool.acquire(context.Background(), id)
		if err != nil {
			t.Fatal(err)
		}
		releases = append(releases, release)
	}
	pool.mu.Lock()
	pool.slots[0].cred.RefreshAfter = time.Now().Add(-time.Second)
	pool.mu.Unlock()
	cred.Username, cred.Address = "new", "192.0.2.3:3478"
	got, release, err := pool.acquire(context.Background(), 10)
	if err != nil || got.Username != "new" {
		t.Fatalf("refresh failed: %v", err)
	}
	releases = append(releases, release)
	if _, _, err := pool.acquire(context.Background(), 11); err == nil {
		t.Fatal("refresh or address aliases multiplied one call's quota")
	}
	if held := pool.held(); len(held) != 1 || held[0] != "call-a" {
		t.Fatalf("held identity is not the call: %v", held)
	}
	for _, release := range releases {
		release()
		release()
	}
	if len(pool.slots) != 1 || pool.slots[0].active != 0 {
		t.Fatal("refresh orphaned old allocation leases")
	}
	other := cred
	other.QuotaKey = "call-b"
	pool.slots = append(pool.slots, &credentialSlot{cred: other})
	for id := 1; id <= 20; id++ {
		_, release, err := pool.acquire(context.Background(), id)
		if err != nil {
			t.Fatal("distinct calls on the same relay merged", err)
		}
		defer release()
	}
}
