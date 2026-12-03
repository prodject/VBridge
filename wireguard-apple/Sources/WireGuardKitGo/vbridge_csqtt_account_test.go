package main

import (
	"context"
	"testing"
	"time"
)

func TestCSQTTAccountRefreshPreservesCallQuota(t *testing.T) {
	seed := &turnCred{quotaKey: "call-a", user: "old", pass: "p", addr: "192.0.2.1:3478", turnURLs: []string{"192.0.2.1:3478", "192.0.2.2:3478"}, refreshAfter: time.Now().Add(time.Hour)}
	refreshed := cloneTurnCred(seed)
	refreshed.user, refreshed.addr = "new", "192.0.2.3:3478"
	pool := newCSQTTCredentialPool(seed, func(context.Context, string) (*turnCred, error) { return refreshed, nil })
	var releases []func()
	for id := 1; id <= 9; id++ {
		_, release, err := pool.acquire(context.Background(), id, "")
		if err != nil {
			t.Fatal(err)
		}
		releases = append(releases, release)
	}
	// Force a refresh while nine allocations from the old token remain live.
	pool.mu.Lock()
	pool.slots[0].cred.refreshAfter = time.Now().Add(-time.Second)
	pool.mu.Unlock()
	cred, release, err := pool.acquire(context.Background(), 10, "")
	if err != nil || cred.user != "new" {
		t.Fatalf("refresh failed: %v", err)
	}
	releases = append(releases, release)
	if _, _, err := pool.acquire(context.Background(), 11, ""); err == nil {
		t.Fatal("refresh or address aliases multiplied one call's quota")
	}
	if held := pool.activeAddresses(); len(held) != 1 || held[0] != "call-a" {
		t.Fatalf("held identity is not the call: %v", held)
	}
	for _, release := range releases {
		release()
		release()
	}
	if len(pool.slots) != 1 || pool.slots[0].active != 0 {
		t.Fatal("refresh orphaned old allocation leases")
	}
	// Another call on the same relay has an independent budget.
	other := cloneTurnCred(refreshed)
	other.quotaKey = "call-b"
	pool.add(other)
	for id := 1; id <= 20; id++ {
		_, release, err := pool.acquire(context.Background(), id, "")
		if err != nil {
			t.Fatal("distinct calls on the same relay merged", err)
		}
		defer release()
	}
}
