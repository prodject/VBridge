package proxy

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"strings"
	"testing"
	"time"
)

func TestCookieRecipeUsesAuthenticatedJoin(t *testing.T) {
	calls := 0
	post := func(endpoint string, form url.Values, bearer string) (map[string]interface{}, error) {
		calls++
		switch (calls-1)%5 + 1 {
		case 1:
			if endpoint != "https://login.vk.ru/?act=web_token" || form.Get("app_id") != "6287487" {
				t.Fatal("wrong session exchange")
			}
			return map[string]interface{}{"data": map[string]interface{}{"access_token": "web-secret"}}, nil
		case 2:
			if !strings.HasSuffix(endpoint, "/calls.getSettings") || bearer != "web-secret" {
				t.Fatal("settings not authenticated")
			}
			return map[string]interface{}{"response": map[string]interface{}{"settings": map[string]interface{}{"public_key": "application-key"}}}, nil
		case 3:
			if !strings.HasSuffix(endpoint, "/messages.getCallToken") || bearer != "web-secret" {
				t.Fatal("call token not authenticated")
			}
			return map[string]interface{}{"response": map[string]interface{}{"token": "call-secret", "api_base_url": "https://calls.okcdn.ru/"}}, nil
		case 4:
			if endpoint != "https://calls.okcdn.ru/fb.do" || form.Get("method") != "auth.anonymLogin" || !strings.Contains(form.Get("session_data"), `"auth_token":"call-secret"`) {
				t.Fatal("account token missing from SDK session")
			}
			var session struct {
				DeviceID string `json:"device_id"`
			}
			if err := json.Unmarshal([]byte(form.Get("session_data")), &session); err != nil || session.DeviceID != cookieCallDeviceID("remixsid=session-secret", "abcdefghijklmnop") {
				t.Fatal("SDK login did not use the stable call device identity")
			}
			return map[string]interface{}{"session_key": "session-secret"}, nil
		case 5:
			if form.Get("method") != "vchat.joinConversationByLink" || form.Get("session_key") != "session-secret" || form.Get("joinLink") != "abcdefghijklmnop" || form.Has("anonymToken") {
				t.Fatal("join fell back to anonymous")
			}
			return map[string]interface{}{"turn_server": map[string]interface{}{"username": "account-user", "credential": "turn-secret", "urls": []interface{}{"turn:192.0.2.1:3478?transport=udp", "turn:192.0.2.2:3478?transport=tcp"}}}, nil
		}
		t.Fatal("unexpected extra request")
		return nil, nil
	}
	c, err := fetchVKCookieCreds(context.Background(), "abcdefghijklmnop", "remixsid=session-secret", post)
	if err != nil {
		t.Fatal(err)
	}
	if calls != 5 || c.Username != "account-user" || c.Password != "turn-secret" || len(c.Addresses) != 2 || c.Address != "192.0.2.1:3478" {
		t.Fatal("authenticated TURN response lost fields")
	}
	if _, err := fetchVKCookieCreds(context.Background(), "abcdefghijklmnop", "remixsid=session-secret", post); err != nil || calls != 10 {
		t.Fatal("credential refresh did not repeat the stable-device login", err)
	}
}
func TestCookieRejectionNeverReachesAnonymousJoin(t *testing.T) {
	calls := 0
	_, err := fetchVKCookieCreds(context.Background(), "abcdefghijklmnop", "remixsid=secret", func(string, url.Values, string) (map[string]interface{}, error) {
		calls++
		return map[string]interface{}{"data": map[string]interface{}{"access_token": ""}}, nil
	})
	if !errors.Is(err, ErrVKCookieRejected) || calls != 1 {
		t.Fatal("invalid session was not rejected before join")
	}
	SetVKCookieAuth(true, "", []string{"abcdefghijklmnop"})
	defer SetVKCookieAuth(false, "", nil)
	_, err = GetVKCreds("abcdefghijklmnop", nil, "", "", 0, 0, "", "")
	if !errors.Is(err, ErrVKCookieRejected) {
		t.Fatal("enabled cookie mode must not try anonymous APIs")
	}
}
func TestCookieErrorsDoNotEchoSecrets(t *testing.T) {
	err := cookieResponseError(map[string]interface{}{"error": map[string]interface{}{"error_code": float64(15), "error_msg": "remixsid=secret access_token=secret"}})
	if err == nil || strings.Contains(err.Error(), "secret") {
		t.Fatal("response secrets in diagnostics")
	}
}
func TestCookieValidationDistinguishesNetworkFailure(t *testing.T) {
	network := errors.New("offline")
	_, err := cookieWebToken(context.Background(), "remixsid=secret", func(string, url.Values, string) (map[string]interface{}, error) { return nil, network })
	if !errors.Is(err, network) || errors.Is(err, ErrVKCookieRejected) {
		t.Fatal("network failure treated as revoked login")
	}
}
func seedCookieTest(t *testing.T) {
	t.Helper()
	SetVKCookieAuth(true, "remixsid=secret", []string{"https://vk.ru/call/join/abcdefghijklmnop"})
	t.Cleanup(func() { SetVKCookieAuth(false, "", nil) })
	c := cookieSnapshot()
	cookieMintPermit <- struct{}{}
	cookieMints.generation = c.generation
	cookieMints.cache = map[string]cookieCached{"abcdefghijklmnop": {creds: &TURNCreds{Username: "account-user", Password: "turn-secret", Address: "192.0.2.1:3478", Addresses: []string{"192.0.2.1:3478", "192.0.2.2:3478"}}, fetched: time.Now()}}
	cookieMints.assigned = map[int]string{}
	<-cookieMintPermit
}
func TestCookieCallQuotaCannotMultiplyAcrossRelayAddresses(t *testing.T) {
	seedCookieTest(t)
	a, err := VKCookieCredForSlot(context.Background(), 0, "", "", nil)
	if err != nil {
		t.Fatal(err)
	}
	if a.QuotaKey == "" {
		t.Fatal("account call has no quota identity")
	}
	if _, err = VKCookieCredForSlot(context.Background(), 1, "", "", nil); err == nil {
		t.Fatal("two addresses manufactured a second quota for one call")
	}
}
func TestCookieSlotHonorsHeldCallQuota(t *testing.T) {
	seedCookieTest(t)
	key := cookieCallQuotaKey("remixsid=secret", "abcdefghijklmnop")
	if _, err := VKCookieCredForSlot(context.Background(), 0, "", "", []string{key}); err == nil {
		t.Fatal("duplicated a call already held by another pool group")
	}
}

func TestCookieUsableRelayDoesNotRequireSecondaryCall(t *testing.T) {
	seedCookieTest(t)
	cookieState.Lock()
	cookieState.config.links = append(cookieState.config.links, "invalid/secondary")
	cookieState.Unlock()
	if _, err := VKCookieCredForSlot(context.Background(), 0, "", "", nil); err != nil {
		t.Fatal("an unused secondary call blocked the usable primary relay", err)
	}
}
func TestCookieOverrideCannotMultiplyOneRelayQuota(t *testing.T) {
	seedCookieTest(t)
	if _, err := VKCookieCredForSlot(context.Background(), 0, "198.51.100.1", "3478", nil); err != nil {
		t.Fatal(err)
	}
	if _, err := VKCookieCredForSlot(context.Background(), 1, "198.51.100.1", "3478", nil); err == nil {
		t.Fatal("single override was handed to multiple account slots")
	}
}
func TestCookieCacheModesSeparateAccountsAndAnonymous(t *testing.T) {
	SetVKCookieAuth(true, "remixsid=first", []string{"abcdefghijklmnop"})
	first := VKCredentialCacheMode()
	SetVKCookieAuth(true, "remixsid=second", []string{"abcdefghijklmnop"})
	second := VKCredentialCacheMode()
	SetVKCookieAuth(false, "", nil)
	if first == second || first == "anon" || second == "anon" || VKCredentialCacheMode() != "anon" || strings.Contains(first, "first") {
		t.Fatal("credential cache account isolation failed")
	}
}
func TestCancelledCookieWaitDoesNotBlockShutdown(t *testing.T) {
	seedCookieTest(t)
	cookieMintPermit <- struct{}{}
	defer func() { <-cookieMintPermit }()
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if _, err := VKCookieCredForSlot(ctx, 0, "", "", nil); !errors.Is(err, context.Canceled) {
		t.Fatal("cancelled mint waited on another request")
	}
}
func TestCookieLateRejectionDoesNotPoisonNewLogin(t *testing.T) {
	SetVKCookieAuth(true, "remixsid=old", []string{"abcdefghijklmnop"})
	old := cookieSnapshot().generation
	SetVKCookieAuth(true, "remixsid=new", []string{"abcdefghijklmnop"})
	recordCookieRejection(old, ErrVKCookieRejected)
	if VKCookieAuthError() != "" {
		t.Fatal("stale attempt invalidated a new login")
	}
	recordCookieRejection(cookieSnapshot().generation, ErrVKCookieRejected)
	if VKCookieAuthError() == "" {
		t.Fatal("runtime did not surface login rejection")
	}
	SetVKCookieAuth(false, "", nil)
}

func TestCookieDeviceIdentitySurvivesCredentialRefresh(t *testing.T) {
	id := cookieCallDeviceID("remixsid=saved-session", "call-one")
	if id != cookieCallDeviceID("remixsid=saved-session", "call-one") {
		t.Fatal("refresh changed device identity")
	}
	if id == cookieCallDeviceID("remixsid=saved-session", "call-two") || id == cookieCallDeviceID("remixsid=another-session", "call-one") {
		t.Fatal("device identity crossed call/account boundary")
	}
	if strings.Contains(id, "saved-session") {
		t.Fatal("device identity exposed cookie")
	}
}

func TestCookieFortyWorkersShareFourIndependentCallQuotas(t *testing.T) {
	var calls []string
	for i := 0; i < 4; i++ {
		calls = append(calls, fmt.Sprintf("abcdefghijklmnop%d", i))
	}
	SetVKCookieAuth(true, "remixsid=secret", calls)
	t.Cleanup(func() { SetVKCookieAuth(false, "", nil) })
	c := cookieSnapshot()
	cookieMintPermit <- struct{}{}
	cookieMints.generation = c.generation
	cookieMints.assigned = map[int]string{}
	cookieMints.cache = map[string]cookieCached{}
	for i, call := range calls {
		cookieMints.cache[call] = cookieCached{creds: &TURNCreds{Username: fmt.Sprint("account-", i), Password: "p", Address: "192.0.2.1:3478", Addresses: []string{"192.0.2.1:3478", "192.0.2.2:3478"}}, fetched: time.Now()}
	}
	<-cookieMintPermit
	p := NewProxy(Config{VKLink: strings.Join(calls, ","), NumConns: 40})
	defer p.Stop()
	if p.config.NumConns != 40 || p.credPool.size != 4 {
		t.Fatal("account plan does not match 4 calls x 10 streams")
	}
	counts := map[string]int{}
	var slots []int
	for worker := 0; worker < 40; worker++ {
		_, cred, slot, err := p.credPool.get(worker, false)
		if err != nil {
			t.Fatal(err)
		}
		counts[cred.QuotaKey]++
		slots = append(slots, slot)
		if counts[cred.QuotaKey] > 10 {
			t.Fatal("call quota exceeded")
		}
	}
	if len(counts) != 4 {
		t.Fatal("different calls on the same relay were merged")
	}
	if _, _, _, err := p.credPool.get(40, false); err == nil {
		t.Fatal("41st worker exceeded four-call quota")
	}
	for _, slot := range slots {
		p.credPool.release(slot)
	}
	if VKAccountWorkerLimit(100) != 40 {
		t.Fatal("requested worker limit exceeds available calls")
	}
}

func TestCookieInvalidationRetainsActiveCallBudget(t *testing.T) {
	for _, resetAll := range []bool{false, true} {
		cp := newCredPool(context.Background(), 1, time.Second, "", "", func(bool) (string, *TURNCreds, error) {
			t.Fatal("replaced a call while old leases were active")
			return "", nil, nil
		})
		cp.accountTarget = 1
		cp.pool[0] = credPoolEntry{addr: "192.0.2.1:3478", creds: &TURNCreds{QuotaKey: "call-a", RefreshAfter: time.Now().Add(time.Hour)}, active: 10}
		if resetAll {
			cp.invalidate()
		} else {
			cp.invalidateEntry(0)
		}
		if cp.pool[0].active != 10 || entryIsFresh(cp.pool[0]) {
			t.Fatal("invalidation lost leases or retained rejected credentials")
		}
		if _, _, _, err := cp.get(0, false); err == nil {
			t.Fatal("invalidation multiplied a live call's quota")
		}
		for i := 0; i < 10; i++ {
			cp.release(0)
		}
		if cp.pool[0].active != 0 {
			t.Fatal("old leases did not drain")
		}
	}
}

func TestCookieSRTPKeepsAuthenticatedPreflightWithoutReminting(t *testing.T) {
	seedCookieTest(t)
	seed := stampCookieCreds(&TURNCreds{Address: "192.0.2.1:3478", Addresses: []string{"192.0.2.1:3478", "192.0.2.2:3478"}, Username: "seed-user", Password: "seed-password"}, "remixsid=secret", "abcdefghijklmnop", time.Now())
	p := NewProxy(Config{VKLink: "abcdefghijklmnop", UseSrtp: true, NumConns: 20, SeededTURN: seed})
	defer p.Stop()
	p.credPool.fetchSlot = func(int, []string) (string, *TURNCreds, error) {
		t.Fatal("SRTP discarded authenticated preflight and repeated VK login")
		return "", nil, nil
	}
	for i := 0; i < 10; i++ {
		_, cred, _, err := p.credPool.get(i, false)
		if err != nil {
			t.Fatalf("authenticated preflight lost: %v", err)
		}
		if cred == nil || cred.QuotaKey != seed.QuotaKey || cred.Username != seed.Username {
			t.Fatal("authenticated preflight identity changed")
		}
	}
	if _, _, _, err := p.credPool.get(10, false); err == nil {
		t.Fatal("seed aliases multiplied one call's quota")
	}
	for i := 0; i < 10; i++ {
		p.credPool.release(0)
	}
}

func TestCookiePreflightRejectsExpiredAnonymousAndOtherAccountSeeds(t *testing.T) {
	seedCookieTest(t)
	base := stampCookieCreds(&TURNCreds{Address: "192.0.2.1:3478", Username: "u", Password: "p"}, "remixsid=secret", "abcdefghijklmnop", time.Now())
	for _, kind := range []string{"anonymous", "account", "call", "expired"} {
		seed := *base
		switch kind {
		case "anonymous":
			seed.QuotaKey = ""
		case "account":
			seed.QuotaKey = cookieCallQuotaKey("remixsid=another-account", "abcdefghijklmnop")
		case "call":
			seed.QuotaKey = cookieCallQuotaKey("remixsid=secret", "another-call")
		case "expired":
			seed.RefreshAfter = time.Now().Add(-time.Second)
		}
		if VKAccountSeed(&seed) != nil {
			t.Fatal("accepted foreign or stale seed", kind)
		}
	}
}

func TestCookieMissingCallDoesNotRevokeValidAuthorization(t *testing.T) {
	seedCookieTest(t)
	err := cookieResponseError(map[string]interface{}{"error_code": float64(1107), "error_msg": "EXTERNAL_API_ERROR : 9000:Call not found private-token"})
	var unavailable *CallUnavailableError
	if !errors.As(err, &unavailable) || unavailable.Code != 9000 || errors.Is(err, ErrVKCookieRejected) || strings.Contains(err.Error(), "private-token") {
		t.Fatal("missing call confused with bad login or exposed response")
	}
	recordCookieRejection(cookieSnapshot().generation, err)
	if VKCookieAuthError() != "" {
		t.Fatal("missing call invalidated saved authorization")
	}
}
