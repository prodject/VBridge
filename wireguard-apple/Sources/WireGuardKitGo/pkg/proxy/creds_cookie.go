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

	fhttp "github.com/bogdanfinn/fhttp"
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
		for _, part := range strings.FieldsFunc(link, func(r rune) bool { return r == ',' || r == '\n' || r == '\r' }) {
			part = strings.TrimSpace(part)
			if i := strings.Index(part, "/call/join/"); i >= 0 {
				part = part[i+len("/call/join/"):]
			}
			if i := strings.IndexAny(part, "?#"); i >= 0 {
				part = part[:i]
			}
			part = strings.TrimRight(part, "/")
			if part != "" {
				normalized = append(normalized, part)
			}
		}
	}
	mode := "anon"
	if enabled {
		sum := sha256.Sum256([]byte(header + "\x00" + strings.Join(normalized, "\x00")))
		mode = "cookie:" + hex.EncodeToString(sum[:])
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
	client := newFreshSessionClient()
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
	sessionData, _ := json.Marshal(map[string]interface{}{"version": 3, "device_id": uuid.New().String(), "client_version": "1.1", "client_type": "SDK_JS", "auth_token": authToken})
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

// Unique relay per pool slot: an account has one quota per TURN relay, not
// one quota per newly minted token. Re-minting must not manufacture twins.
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
	for _, a := range held {
		unavailable[a] = true
	}
	for s, a := range cookieMints.assigned {
		if s != slot {
			unavailable[a] = true
		}
	}
	type candidate struct {
		address string
		creds   *TURNCreds
	}
	claim := func(item candidate) *TURNCreds {
		cookieMints.assigned[slot] = item.address
		return &TURNCreds{Username: item.creds.Username, Password: item.creds.Password, Address: item.address, Addresses: []string{item.address}}
	}
	var list []candidate
	seen := map[string]bool{}
	for _, link := range c.links {
		cached := cookieMints.cache[link]
		if cached.creds == nil || time.Since(cached.fetched) > 5*time.Minute {
			creds, err := fetchVKCookieCreds(ctx, link, c.header, cookiePost(ctx, c.header))
			if err != nil {
				recordCookieRejection(c.generation, err)
				return nil, err
			}
			cached = cookieCached{creds: creds, fetched: time.Now()}
			cookieMints.cache[link] = cached
		}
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
			address = net.JoinHostPort(host, port)
			if !seen[address] {
				seen[address] = true
				item := candidate{address, cached.creds}
				list = append(list, item)
				// Discover another call only when this one has no usable relay.
				// A dead secondary call must not break an already usable slot.
				if !unavailable[address] && (cookieMints.assigned[slot] == "" || cookieMints.assigned[slot] == address) {
					return claim(item), nil
				}
			}
		}
	}
	selected := -1
	for i, item := range list {
		if !unavailable[item.address] {
			if selected < 0 {
				selected = i
			}
			if cookieMints.assigned[slot] == item.address {
				selected = i
				break
			}
		}
	}
	if selected < 0 {
		return nil, errors.New("no distinct authenticated TURN relay available; add a different VK call or lower Connections")
	}
	return claim(list[selected]), nil
}
func GetVKCookieProbe(ctx context.Context, linkID string) (*TURNCreds, error) {
	c := cookieSnapshot()
	if !c.enabled || c.header == "" {
		return nil, ErrVKCookieRejected
	}
	creds, err := fetchVKCookieCreds(ctx, linkID, c.header, cookiePost(ctx, c.header))
	recordCookieRejection(c.generation, err)
	return creds, err
}
