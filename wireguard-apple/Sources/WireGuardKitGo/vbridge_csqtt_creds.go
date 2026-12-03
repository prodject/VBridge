package main

import (
	"context"
	"errors"
	"net"
	"strconv"
	"strings"
	"sync"
	"time"
)

const csqttConnectionsPerRelay = 10

type csqttCredentialSlot struct {
	cred   *turnCred
	active int
}

// Session-local leases work without shared files or App Group preferences.
// Account quotas are shared by all credentials and endpoints for a call.
// Anonymous credentials retain the existing per-relay allocation quotas.
type csqttCredentialPool struct {
	mu       sync.Mutex
	slots    []*csqttCredentialSlot
	fetch    getCredsFunc
	fetching chan struct{}
}

func newCSQTTCredentialPool(seed *turnCred, fetch getCredsFunc) *csqttCredentialPool {
	p := &csqttCredentialPool{fetch: fetch}
	p.add(seed)
	return p
}

func (p *csqttCredentialPool) add(cred *turnCred) {
	if cred == nil {
		return
	}
	if cred.quotaKey != "" {
		for _, slot := range p.slots {
			if slot.cred.quotaKey == cred.quotaKey {
				slot.cred = cloneTurnCred(cred)
				return
			}
		}
		p.slots = append(p.slots, &csqttCredentialSlot{cred: cloneTurnCred(cred)})
		return
	}
	addresses := append([]string{cred.addr}, cred.turnURLs...)
	for _, address := range addresses {
		if address == "" {
			continue
		}
		duplicate := false
		for _, slot := range p.slots {
			if slot.cred.addr == address && slot.cred.user == cred.user && slot.cred.pass == cred.pass {
				duplicate = true
				break
			}
		}
		if duplicate {
			continue
		}
		copy := cloneTurnCred(cred)
		copy.addr, copy.turnURLs = address, []string{address}
		p.slots = append(p.slots, &csqttCredentialSlot{cred: copy})
	}
}

func (p *csqttCredentialPool) addresses() []string {
	return p.relayAddresses(false)
}

func (p *csqttCredentialPool) activeAddresses() []string {
	p.mu.Lock()
	defer p.mu.Unlock()
	var held []string
	for _, slot := range p.slots {
		if slot.cred.quotaKey != "" {
			if slot.active >= csqttConnectionsPerRelay {
				held = append(held, slot.cred.quotaKey)
			}
		} else if slot.active > 0 {
			held = append(held, slot.cred.addr)
		}
	}
	return held
}

func (p *csqttCredentialPool) relayAddresses(activeOnly bool) []string {
	p.mu.Lock()
	defer p.mu.Unlock()
	var result []string
	seen := make(map[string]bool)
	for _, slot := range p.slots {
		if activeOnly && slot.active == 0 {
			continue
		}
		if !seen[slot.cred.addr] {
			result = append(result, slot.cred.addr)
			seen[slot.cred.addr] = true
		}
	}
	return result
}

func csqttCredFresh(cred *turnCred) bool {
	if cred == nil || cred.isInvalidated() {
		return false
	}
	if !cred.refreshAfter.IsZero() {
		return time.Now().Before(cred.refreshAfter)
	}
	// VK encodes the credential's Unix expiry in its username. Legacy/fake
	// credentials without that field use the lifetime returned by the source.
	if head, _, ok := strings.Cut(cred.user, ":"); ok {
		if expiry, err := strconv.ParseInt(head, 10, 64); err == nil {
			return time.Until(time.Unix(expiry, 0)) > 30*time.Second
		}
	}
	return cred.lifetime <= 0 || time.Since(cred.fetchedAt) < credentialRotateAfter(cred)
}

func (p *csqttCredentialPool) acquire(ctx context.Context, workerID int, hash string) (*turnCred, func(), error) {
	fetched := false
	for {
		if err := ctx.Err(); err != nil {
			return nil, nil, err
		}
		p.mu.Lock()
		var slot *csqttCredentialSlot
		if len(p.slots) > 0 {
			start := max(0, (workerID-1)/csqttConnectionsPerRelay) % len(p.slots)
			for i := 0; i < len(p.slots); i++ {
				candidate := p.slots[(start+i)%len(p.slots)]
				if candidate.active < csqttConnectionsPerRelay && csqttCredFresh(candidate.cred) {
					slot = candidate
					break
				}
			}
		}
		if slot != nil {
			if _, _, err := net.SplitHostPort(slot.cred.addr); err != nil {
				p.mu.Unlock()
				return nil, nil, err
			}
			slot.active++
			cred := cloneTurnCred(slot.cred)
			p.mu.Unlock()
			var once sync.Once
			release := func() { once.Do(func() { p.mu.Lock(); slot.active--; p.mu.Unlock() }) }
			return cred, release, nil
		}
		if fetched || p.fetch == nil {
			p.mu.Unlock()
			return nil, nil, errors.New("csqtt 2.5: no TURN allocation quota available")
		}
		if pending := p.fetching; pending != nil {
			p.mu.Unlock()
			select {
			case <-ctx.Done():
				return nil, nil, ctx.Err()
			case <-pending:
			}
			continue
		}
		pending := make(chan struct{})
		p.fetching = pending
		p.mu.Unlock()
		// Network requests must not block releases, provisioning snapshots or
		// cancellation of another worker waiting for credentials.
		cred, err := p.fetch(ctx, hash)
		if err == nil {
			err = ctx.Err()
		}
		p.mu.Lock()
		if err == nil {
			live := p.slots[:0]
			for _, s := range p.slots {
				if s.active > 0 || csqttCredFresh(s.cred) {
					live = append(live, s)
				}
			}
			p.slots = live
			p.add(cred)
		}
		p.fetching = nil
		close(pending)
		p.mu.Unlock()
		if err != nil {
			return nil, nil, err
		}
		fetched = true
	}
}

func (p *csqttCredentialPool) invalidate() {
	p.mu.Lock()
	p.slots = nil
	p.mu.Unlock()
}
