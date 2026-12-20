package serverprobe

import (
	"context"
	"sync"
	"testing"
	"time"
)

func TestDeduplicationValidationAndOrdering(t *testing.T) {
	var mu sync.Mutex
	calls := map[string]int{}
	r := measure(context.Background(), []Target{{"a", "Example.COM"}, {"b", "example.com"}, {"c", "[::1]"}, {"bad", "https://secret/path"}}, func(_ context.Context, host string) (int64, string) {
		mu.Lock()
		calls[host]++
		mu.Unlock()
		return 42, "ok"
	})
	if len(calls) != 2 || calls["example.com"] != 1 || calls["::1"] != 1 {
		t.Fatalf("unexpected calls: %v", calls)
	}
	for i, id := range []string{"a", "b", "c", "bad"} {
		if r.Samples[i].ID != id {
			t.Fatal("input order lost")
		}
	}
	for _, s := range r.Samples[:3] {
		if s.Status != "ok" || s.LatencyMS == nil || *s.LatencyMS != 42 {
			t.Fatal(s)
		}
	}
	if r.Samples[3].Status != "unavailable" || r.Samples[3].LatencyMS != nil {
		t.Fatal("invalid target was probed")
	}
}

func TestCancellationBoundAndNoInventedLatency(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Millisecond)
	defer cancel()
	var targets []Target
	for i := range 40 {
		targets = append(targets, Target{ID: string(rune('a' + i)), Host: string(rune('a'+i%26)) + ".example"})
	}
	start := time.Now()
	r := measure(ctx, targets, func(ctx context.Context, _ string) (int64, string) { <-ctx.Done(); return 0, "no_reply" })
	if time.Since(start) > time.Second {
		t.Fatal("probe exceeded deadline")
	}
	for _, s := range r.Samples {
		if s.LatencyMS != nil {
			t.Fatal("unanswered host received a latency")
		}
	}
}

func TestMeasureJSONRejectsInvalidInput(t *testing.T) {
	for _, raw := range []string{`bad`, `{}`, `[{"host":42}]`} {
		if _, err := MeasureJSON(raw); err == nil {
			t.Fatalf("accepted %s", raw)
		}
	}
}

func TestLoopbackEcho(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	ms, status := echoHost(ctx, "127.0.0.1")
	if status == "unavailable" {
		t.Skip("unprivileged ICMP is unavailable on this host")
	}
	if status != "ok" || ms < 1 {
		t.Fatalf("loopback echo: %d %s", ms, status)
	}
}
