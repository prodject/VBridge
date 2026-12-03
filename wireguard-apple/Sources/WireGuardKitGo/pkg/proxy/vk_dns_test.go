package proxy

import (
	"context"
	"errors"
	"net"
	"testing"
	"time"
)

func TestVKDNSFallsBackWhenSystemResolverStalls(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	called := false
	ips, err := lookupVKWithFallback(ctx, "calls.okcdn.ru", 10*time.Millisecond,
		func(c context.Context, _ string) ([]net.IPAddr, error) { <-c.Done(); return nil, c.Err() },
		func(c context.Context, host string) ([]net.IPAddr, error) {
			called = true
			if c.Err() != nil || host != "calls.okcdn.ru" {
				t.Error("fallback received expired system-DNS context")
			}
			return []net.IPAddr{{IP: net.IPv4(192, 0, 2, 1)}}, nil
		})
	if err != nil || !called || len(ips) != 1 {
		t.Fatalf("bounded fallback failed: %v", err)
	}
}

func TestVKDNSUsesSystemResultAndHonorsCancellation(t *testing.T) {
	fallback := func(context.Context, string) ([]net.IPAddr, error) { t.Error("unexpected fallback"); return nil, nil }
	lookup := func(context.Context, string) ([]net.IPAddr, error) {
		return []net.IPAddr{{IP: net.IPv4(192, 0, 2, 1)}}, nil
	}
	if _, err := lookupVKWithFallback(context.Background(), "vk.ru", time.Second, lookup, fallback); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	_, err := lookupVKWithFallback(ctx, "vk.ru", time.Second, func(c context.Context, _ string) ([]net.IPAddr, error) { return nil, c.Err() }, fallback)
	if !errors.Is(err, context.Canceled) {
		t.Fatal("cancelled DNS request continued")
	}
}
