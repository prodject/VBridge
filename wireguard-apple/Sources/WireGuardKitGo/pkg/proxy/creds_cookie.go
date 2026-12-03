package proxy

// Authenticated TURN recipe from anton48/vk-turn-proxy-ios, pinned commit
// 0fddeef5b70044a0cf9bcd9fe093edfc4956d8c6, pkg/proxy/creds_vkcookie.go:
// session cookie -> web_token -> calls.getSettings -> messages.getCallToken
// -> auth.anonymLogin(auth_token) -> joinConversationByLink(session_key).
// The last step MUST NOT carry an anonymToken. No anonymous fallback.

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/url"
	"strings"
	"sync"
	"time"
	"unicode"

	fhttp "github.com/bogdanfinn/fhttp"
	tls_client "github.com/bogdanfinn/tls-client"
	"github.com/google/uuid"
)

var ErrVKCookieRejected = errors.New("saved VK session rejected; sign in to VK again")

type cookieConfig struct {
	enabled    bool
	header     string
	links      []string
	mode       string
	generation uint64
	fatal      string
}
type cookieCached struct {
	creds   *TURNCreds
	fetched time.Time
}

var cookieState struct {
	sync.RWMutex
	config cookieConfig
}
var cookieMintPermit = make(chan struct{}, 1)
var cookieMints struct {
	generation uint64
	cache      map[string]cookieCached
	assigned   map[int]string
}

// Header is process-memory only. Call before each probe/runtime start. Cache
// mode includes a fingerprint, so another account cannot reuse prior creds.
func SetVKCookieAuth(enabled bool, header string, links []string) {
	header = strings.TrimSpace(header)
	var normalized []string
	for _, link := range links {
		for _, part := range strings.FieldsFunc(link, func(r rune) bool { return r == ',' || unicode.IsSpace(r) }) {
			part = strings.TrimSpace(part)
			if i := strings.Index(part, "/call/join/"); i >= 0 {
				part = part[i+len("/call/join/"):]
			}
			if i := strings.IndexAny(part, "?#"); i >= 0 {
				part = part[:i]
			}
			part = strings.TrimRight(part, "/")
			if part != "" && !containsCookieCall(normalized, part) {
				normalized = append(normalized, part)
			}
		}
	}
	mode := "anon"
	if enabled {
		sum := sha256.Sum256([]byte(header + "\x00" + strings.Join(normalized, "\x00")))
		mode = "cookie-call-v2:" + hex.EncodeToString(sum[:])
	}
	cookieState.Lock()
	cookieState.config = cookieConfig{enabled: enabled, header: header, links: normalized, mode: mode, generation: cookieState.config.generation + 1}
	cookieState.Unlock()
}
func cookieSnapshot() cookieConfig {
	cookieState.RLock()
	defer cookieState.RUnlock()
	return cookieState.config
}
func VKCookieAuthEnabled() bool { return cookieSnapshot().enabled }
func VKCredentialCacheMode() string {
	c := cookieSnapshot()
	if c.mode == "" {
		return "anon"
	}
	return c.mode
}

// Fetch is injectable for recipe tests. Production uses the same browser TLS
// transport as the VK anonymous flow, with redirects disabled for secrets.
func VKCookieAuthError() string { return cookieSnapshot().fatal }
func recordCookieRejection(generation uint64, err error) {
	if !errors.Is(err, ErrVKCookieRejected) {
		return
	}
	cookieState.Lock()
	defer cookieState.Unlock()
	if cookieState.config.generation == generation {
		cookieState.config.fatal = ErrVKCookieRejected.Error()
	}
}

func cookiePost(ctx context.Context, header string) func(string, url.Values, string) (map[string]interface{}, error) {
	client := newFreshSessionClient(tls_client.WithProxyDialerFactory(vkDNSDialerFactory))
	context.AfterFunc(ctx, client.CloseIdleConnections)
	client.SetFollowRedirect(false)
	return func(endpoint string, form url.Values, bearer string) (map[string]interface{}, error) {
		req, err := fhttp.NewRequestWithContext(ctx, "POST", endpoint, strings.NewReader(form.Encode()))
		if err != nil {
			return nil, err
		}
		req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
		req.Header.Set("User-Agent", GetSessionUserAgent())
		req.Header.Set("Origin", "https://vk.ru")
		req.Header.Set("Referer", "https://vk.ru/")
		if req.URL.Hostname() == "login.vk.ru" || req.URL.Hostname() == "api.vk.ru" {
			req.Header.Set("Cookie", header)
		}
		if bearer != "" {
			req.Header.Set("Authorization", "Bearer "+bearer)
		}
		resp, err := client.Do(req)
		if err != nil {
			if ctx.Err() != nil {
				return nil, ctx.Err()
			}
			return nil, errors.New("VK account request failed; check network connectivity")
		}
		defer resp.Body.Close()
		if resp.StatusCode == 401 || resp.StatusCode == 403 {
			return nil, ErrVKCookieRejected
		}
		if resp.StatusCode != 200 {
			return nil, fmt.Errorf("VK account request HTTP %d", resp.StatusCode)
		}
		data, err := io.ReadAll(io.LimitReader(resp.Body, 512*1024+1))
		if err != nil || len(data) > 512*1024 {
			return nil, errors.New("invalid VK account response")
		}
		var out map[string]interface{}
		if json.Unmarshal(data, &out) != nil {
			return nil, errors.New("invalid VK account JSON")
		}
		return out, nil
	}
}
func cookieString(value map[string]interface{}, keys ...string) string {
	var current interface{} = value
	for _, key := range keys {
		m, ok := current.(map[string]interface{})
		if !ok {
			return ""
		}
		current = m[key]
	}
	result, _ := current.(string)
	return result
}
func cookieResponseError(value map[string]interface{}) error {
	item := value
	if nested, ok := value["error"].(map[string]interface{}); ok {
		item = nested
	}
	code, _ := item["error_code"].(float64)
	if code == 0 {
		return nil
	}
	if code == 5 || code == 27 || code == 28 {
		return ErrVKCookieRejected
	}
	message, _ := item["error_msg"].(string)
	if code == 9000 || code == 951 || (code == 1107 && strings.Contains(strings.ToLower(message), "call not found")) {
		return &CallUnavailableError{Code: 9000, Message: "VK call not found. Create a new call or replace the invite link."}
	}
	if code == 9008 || code == 954 {
		return &CallUnavailableError{Code: int(code), Message: "VK call invite is unavailable. Replace the invite link."}
	}
	return fmt.Errorf("VK account API error %d", int(code)) // never echo server text/tokens
}
func cookieWebToken(ctx context.Context, header string, post func(string, url.Values, string) (map[string]interface{}, error)) (string, error) {
	if header == "" || strings.ContainsAny(header, "\r\n") {
		return "", ErrVKCookieRejected
	}
	if err := ctx.Err(); err != nil {
		return "", err
	}
	value, err := post("https://login.vk.ru/?act=web_token", url.Values{"version": {"1"}, "app_id": {"6287487"}}, "")
	if err != nil {
		return "", err
	}
	if err = cookieResponseError(value); err != nil {
		return "", err
	}
	token := cookieString(value, "data", "access_token")
	if token == "" {
		return "", ErrVKCookieRejected
	}
	return token, nil
}
func ValidateVKCookieSession(ctx context.Context, header string) error {
	_, err := cookieWebToken(ctx, header, cookiePost(ctx, header))
	return err
}

func fetchVKCookieCreds(ctx context.Context, linkID, header string, post func(string, url.Values, string) (map[string]interface{}, error)) (*TURNCreds, error) {
	if header == "" || strings.ContainsAny(header, "\r\n") {
		return nil, ErrVKCookieRejected
	}
	if linkID == "" || strings.ContainsAny(linkID, "|/?#&, \r\n\t") {
		return nil, errors.New("invalid authenticated call hash")
	}
	request := func(endpoint string, form url.Values, bearer string) (map[string]interface{}, error) {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		value, err := post(endpoint, form, bearer)
		if err != nil {
			return nil, err
		}
		if err = cookieResponseError(value); err != nil {
			return nil, err
		}
		return value, nil
	}
	token, err := cookieWebToken(ctx, header, post)
	if err != nil {
		return nil, err
	}
	settings, err := request("https://api.vk.ru/method/calls.getSettings", url.Values{"v": {"5.280"}}, token)
	if err != nil {
		return nil, err
	}
	appKey := cookieString(settings, "response", "settings", "public_key")
	if appKey == "" {
		appKey = cookieString(settings, "response", "public_key")
	}
	if appKey == "" {
		appKey = "CGMMEJLGDIHBABABA"
	}
	call, err := request("https://api.vk.ru/method/messages.getCallToken", url.Values{"v": {"5.280"}, "env": {"production"}}, token)
	if err != nil {
		return nil, err
	}
	authToken := cookieString(call, "response", "token")
	api, err := url.Parse(cookieString(call, "response", "api_base_url"))
	if authToken == "" || err != nil || api.Scheme != "https" || api.User != nil || api.Port() != "" || !(api.Hostname() == "calls.okcdn.ru" || strings.HasSuffix(api.Hostname(), ".okcdn.ru")) {
		return nil, errors.New("invalid authenticated Calls endpoint")
	}
	api.Path = strings.TrimRight(api.Path, "/")
	if !strings.HasSuffix(api.Path, "/fb.do") {
		api.Path += "/fb.do"
	}
	api.RawQuery = ""
	api.Fragment = ""
	sessionData, _ := json.Marshal(map[string]interface{}{"version": 3, "device_id": cookieCallDeviceID(header, linkID), "client_version": 1.1, "client_type": "SDK_JS", "auth_token": authToken})
	login, err := request(api.String(), url.Values{"method": {"auth.anonymLogin"}, "application_key": {appKey}, "format": {"JSON"}, "session_data": {string(sessionData)}}, "")
	if err != nil {
		return nil, err
	}
	session := cookieString(login, "session_key")
	if session == "" {
		return nil, errors.New("authenticated Calls session missing")
	}
	join, err := request(api.String(), url.Values{"method": {"vchat.joinConversationByLink"}, "session_key": {session}, "application_key": {appKey}, "format": {"JSON"}, "joinLink": {linkID}, "isVideo": {"false"}, "isAudio": {"false"}, "protocolVersion": {"5"}, "capabilities": {"2F7F"}}, "")
	if err != nil {
		return nil, err
	}
	creds := &TURNCreds{Username: cookieString(join, "turn_server", "username"), Password: cookieString(join, "turn_server", "credential")}
	turn, _ := join["turn_server"].(map[string]interface{})
	urls, _ := turn["urls"].([]interface{})
	seen := map[string]bool{}
	for _, value := range urls {
		raw, _ := value.(string)
		raw = strings.SplitN(raw, "?", 2)[0]
		raw = strings.TrimPrefix(strings.TrimPrefix(raw, "turns:"), "turn:")
		host, port, e := net.SplitHostPort(raw)
		if e == nil && host != "" && port != "" && !seen[raw] {
			creds.Addresses = append(creds.Addresses, raw)
			seen[raw] = true
		}
	}
	if creds.Username == "" || creds.Password == "" || len(creds.Addresses) == 0 {
		return nil, errors.New("authenticated TURN credentials missing")
	}
	creds.Address = creds.Addresses[0]
	return creds, nil
}

// Account quotas belong to calls, not to TURN addresses or token generations.
// A refreshed token for the same call must never create another allocation budget.
func containsCookieCall(calls []string, call string) bool {
	for _, existing := range calls {
		if existing == call {
			return true
		}
	}
	return false
}

func cookieCallDeviceID(header, call string) string {
	// The saved session cookie is device-local and survives process restarts.
	// Hash it; never expose cookies in a device ID, quota key or log.
	return uuid.NewSHA1(uuid.NameSpaceOID, []byte("vbridge-vk-call\x00"+header+"\x00"+call)).String()
}

func cookieCallQuotaKey(header, call string) string {
	return "vkcall:" + cookieCallDeviceID(header, call)
}

func stampCookieCreds(creds *TURNCreds, header, call string, fetched time.Time) *TURNCreds {
	copy := *creds
	copy.QuotaKey = cookieCallQuotaKey(header, call)
	copy.RefreshAfter = fetched.Add(5 * time.Minute)
	if expiry, ok := parseCredExpiry(copy.Username); ok && expiry.Add(-30*time.Second).Before(copy.RefreshAfter) {
		copy.RefreshAfter = expiry.Add(-30 * time.Second)
	}
	return &copy
}

// VKAccountSeed accepts only a fresh preflight from this saved session and
// one of its configured calls. Anonymous/old-account seeds cannot enter it.
func VKAccountSeed(creds *TURNCreds) *TURNCreds {
	c := cookieSnapshot()
	if creds == nil || !c.enabled || c.header == "" || creds.Address == "" || creds.Username == "" || creds.Password == "" || !time.Now().Before(creds.RefreshAfter) {
		return nil
	}
	for _, call := range c.links {
		if creds.QuotaKey == cookieCallQuotaKey(c.header, call) {
			copy := stampCookieCreds(creds, c.header, call, time.Now())
			if creds.RefreshAfter.Before(copy.RefreshAfter) {
				copy.RefreshAfter = creds.RefreshAfter
			}
			if !time.Now().Before(copy.RefreshAfter) {
				return nil
			}
			return copy
		}
	}
	return nil
}

func VKAccountWorkerLimit(requested int) int {
	c := cookieSnapshot()
	if c.enabled && len(c.links) > 0 && requested > len(c.links)*10 {
		return len(c.links) * 10
	}
	return requested
}

// held contains quota identities from other slots, not relay addresses.
func VKCookieCredForSlot(ctx context.Context, slot int, hostOverride, portOverride string, held []string) (*TURNCreds, error) {
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	c := cookieSnapshot()
	if !c.enabled || c.header == "" {
		return nil, ErrVKCookieRejected
	}
	select {
	case cookieMintPermit <- struct{}{}:
	case <-ctx.Done():
		return nil, ctx.Err()
	}
	defer func() { <-cookieMintPermit }()
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	if cookieMints.generation != c.generation {
		cookieMints.generation = c.generation
		cookieMints.cache = map[string]cookieCached{}
		cookieMints.assigned = map[int]string{}
	}
	unavailable := map[string]bool{}
	for _, key := range held {
		unavailable[key] = true
	}
	for other, key := range cookieMints.assigned {
		if other != slot {
			unavailable[key] = true
		}
	}
	// Prefer this slot's call across refreshes and address changes.
	calls := append([]string(nil), c.links...)
	for i, call := range calls {
		if cookieCallQuotaKey(c.header, call) == cookieMints.assigned[slot] {
			calls[0], calls[i] = calls[i], calls[0]
			break
		}
	}
	var lastErr error
	for _, call := range calls {
		key := cookieCallQuotaKey(c.header, call)
		if unavailable[key] {
			continue
		}
		cached := cookieMints.cache[call]
		if cached.creds == nil || time.Since(cached.fetched) > 5*time.Minute {
			creds, err := fetchVKCookieCreds(ctx, call, c.header, cookiePost(ctx, c.header))
			if err != nil {
				recordCookieRejection(c.generation, err)
				if errors.Is(err, ErrVKCookieRejected) || ctx.Err() != nil {
					return nil, err
				}
				lastErr = err
				continue // An unavailable call must not hide another working call.
			}
			cached = cookieCached{creds: creds, fetched: time.Now()}
			cookieMints.cache[call] = cached
		}
		copy := *stampCookieCreds(cached.creds, c.header, call, cached.fetched)
		copy.Addresses = nil
		for _, address := range cached.creds.Addresses {
			host, port, err := net.SplitHostPort(address)
			if err != nil {
				continue
			}
			if hostOverride != "" {
				host = hostOverride
			}
			if portOverride != "" {
				port = portOverride
			}
			copy.Addresses = append(copy.Addresses, net.JoinHostPort(host, port))
		}
		if len(copy.Addresses) == 0 {
			continue
		}
		copy.Address = copy.Addresses[0]
		// Refresh on a short provider-specific deadline, not the anonymous
		// pool's 30-minute expiry margin; authenticated TTL may be shorter.
		if !time.Now().Before(copy.RefreshAfter) {
			delete(cookieMints.cache, call)
			continue
		}
		cookieMints.assigned[slot] = key
		return &copy, nil
	}
	if lastErr != nil {
		return nil, lastErr
	}
	return nil, errors.New("no free VK call quota; add another call or lower Connections (maximum 10 per call)")
}
func GetVKCookieProbe(ctx context.Context, linkID string) (*TURNCreds, error) {
	c := cookieSnapshot()
	if !c.enabled || c.header == "" {
		return nil, ErrVKCookieRejected
	}
	creds, err := fetchVKCookieCreds(ctx, linkID, c.header, cookiePost(ctx, c.header))
	recordCookieRejection(c.generation, err)
	if err == nil {
		creds = stampCookieCreds(creds, c.header, linkID, time.Now())
	}
	return creds, err
}
