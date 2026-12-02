package proxy

import (
	"context"
	"errors"
	"net/url"
	"strings"
	"testing"
	"time"
)

func TestCookieRecipeUsesAuthenticatedJoin(t *testing.T) {
	calls := 0
	post := func(endpoint string, form url.Values, bearer string) (map[string]interface{}, error) {
		calls++
		switch calls {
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
func TestCookieSlotsAreDistinctRelaysNotTokenTwins(t *testing.T) {
	seedCookieTest(t)
	a, err := VKCookieCredForSlot(context.Background(), 0, "", "", nil)
	if err != nil {
		t.Fatal(err)
	}
	b, err := VKCookieCredForSlot(context.Background(), 1, "", "", nil)
	if err != nil {
		t.Fatal(err)
	}
	if a.Address == b.Address || a.Username != b.Username {
		t.Fatal("same account quota must be split across distinct relays")
	}
	if _, err = VKCookieCredForSlot(context.Background(), 2, "", "", nil); err == nil {
		t.Fatal("manufactured another account quota by minting a token")
	}
}
func TestCookieSlotHonorsExistingPoolSeed(t *testing.T) {
	seedCookieTest(t)
	c, err := VKCookieCredForSlot(context.Background(), 1, "", "", []string{"192.0.2.1:3478"})
	if err != nil {
		t.Fatal(err)
	}
	if c.Address != "192.0.2.2:3478" {
		t.Fatal("duplicated a relay already held by another pool slot")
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
