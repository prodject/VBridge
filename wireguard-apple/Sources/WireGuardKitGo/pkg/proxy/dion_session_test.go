package proxy

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/cookiejar"
	"net/http/httptest"
	"net/url"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

// These tests use only a local mock API/signaling server. They are intended
// for the GitHub test-dion job; they do not establish live DION/VPS behavior.
type dionSessionFixture struct {
	t                               *testing.T
	mu                              sync.Mutex
	server                          *httptest.Server
	names                           []string
	creates, subscriptions, sockets int
	connections                     []*websocket.Conn
	guestTTL                        time.Duration
	failCreate                      bool
	blockCreate                     bool
	createStarted                   chan struct{}
}

func newDIONSessionFixture(t *testing.T) *dionSessionFixture {
	f := &dionSessionFixture{t: t, createStarted: make(chan struct{}, 1)}
	f.server = httptest.NewServer(http.HandlerFunc(f.serve))
	t.Cleanup(f.server.Close)
	return f
}

func (f *dionSessionFixture) serve(w http.ResponseWriter, r *http.Request) {
	switch r.URL.Path {
	case "/platform/v1/users/register/guest":
		var body map[string]any
		if json.NewDecoder(r.Body).Decode(&body) != nil {
			f.t.Error("invalid guest JSON")
		}
		if eventID, _ := body["event_id"].(string); !strings.HasPrefix(eventID, "room-") {
			f.t.Error("guest did not join the account-created call")
		}
		name, _ := body["name"].(string)
		if !strings.HasPrefix(name, "Guest_") || len(name) != 18 {
			f.t.Error("missing random guest name")
		}
		if r.Header.Get("Cookie") != "" || r.Header.Get("Authorization") != "" {
			f.t.Error("new guest reused previous account state")
		}
		f.mu.Lock()
		f.names = append(f.names, name)
		n := len(f.names)
		ttl := f.guestTTL
		f.mu.Unlock()
		http.SetCookie(w, &http.Cookie{Name: "vc-refresh-token", Value: "must-not-reuse", Path: "/"})
		token := fmt.Sprintf("private-token-%d", n)
		if ttl != 0 {
			payload, _ := json.Marshal(map[string]any{"exp": time.Now().Add(ttl).Unix(), "sub": n})
			token = "header." + base64.RawURLEncoding.EncodeToString(payload) + ".signature"
		}
		json.NewEncoder(w).Encode(map[string]string{"access_token": token})
	case "/conference/v1/events":
		var body map[string]any
		json.NewDecoder(r.Body).Decode(&body)
		if len(body) != 1 || body["type"] != "temporary" {
			f.t.Error("temporary creation body differs from APK")
		}
		if r.Header.Get("Cookie") != "" {
			f.t.Error("new call reused previous guest cookies")
		}
		if r.Header.Get("Authorization") != "Bearer creator-account" {
			f.t.Error("room creation did not use creator account")
		}
		f.mu.Lock()
		f.creates++
		n := f.creates
		fail, block := f.failCreate, f.blockCreate
		f.mu.Unlock()
		select {
		case f.createStarted <- struct{}{}:
		default:
		}
		if block {
			<-r.Context().Done()
			return
		}
		if fail {
			w.WriteHeader(403)
			w.Write([]byte("private-token-forbidden"))
			return
		}
		json.NewEncoder(w).Encode(map[string]string{"id": fmt.Sprintf("room-%d", n), "slug": fmt.Sprintf("slug-%d", n)})
	case "/conference/v1/connect/wss":
		token := strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
		if token == "creator-account" {
			f.t.Error("creator token leaked into guest signaling")
		}
		json.NewEncoder(w).Encode(map[string]string{"url": "ws" + strings.TrimPrefix(f.server.URL, "http") + "/socket?token=" + url.QueryEscape(token)})
	case "/socket":
		upgrader := websocket.Upgrader{CheckOrigin: func(*http.Request) bool { return true }}
		conn, err := upgrader.Upgrade(w, r, nil)
		if err != nil {
			return
		}
		defer conn.Close()
		f.mu.Lock()
		f.sockets++
		f.connections = append(f.connections, conn)
		f.mu.Unlock()
		defer func() { f.mu.Lock(); f.sockets--; f.mu.Unlock() }()
		conn.WriteJSON(map[string]string{"method": "server:notify:main:connected"})
		var frame struct {
			Params struct {
				EventID string `json:"event_id"`
			} `json:"params"`
		}
		if conn.ReadJSON(&frame) != nil {
			return
		}
		f.mu.Lock()
		f.subscriptions++
		f.mu.Unlock()
		conn.WriteJSON(map[string]any{"method": "server:you_joined", "params": map[string]any{"ice_servers": []map[string]any{{"urls": []string{"turn:relay.example:3478?transport=udp"}, "username": "opaque-" + frame.Params.EventID, "credential": "private-turn-password"}}}})
		for {
			if _, _, err := conn.ReadMessage(); err != nil {
				return
			}
		}
	default:
		f.t.Errorf("unexpected auto-call endpoint: %s", r.URL.Path)
		http.NotFound(w, r)
	}
}

func (f *dionSessionFixture) session(age time.Duration, onRotate func(), onFatal func(error)) *DIONSession {
	client := f.server.Client()
	client.Jar, _ = cookiejar.New(nil)
	base, _ := url.Parse(f.server.URL)
	client.Jar.SetCookies(base, []*http.Cookie{{Name: "vc-refresh-token", Value: "previous-room-cookie", Path: "/"}})
	c := &dionConnector{client: client, api: f.server.URL, web: f.server.URL, dialer: websocket.DefaultDialer}
	c.creatorAccess = func(context.Context) (string, error) { return "creator-account", nil }
	s := newDIONSession(context.Background(), DIONAutoLink, c, age, onRotate, onFatal)
	f.t.Cleanup(s.Close)
	return s
}

func armDIONTestDeadline(s *DIONSession, delay time.Duration) {
	s.mu.Lock()
	room := s.room
	if s.timer != nil {
		s.timer.Stop()
	}
	room.deadline = time.Now().UTC().Add(delay)
	s.timer = time.AfterFunc(delay, func() { s.rotate(room) })
	s.mu.Unlock()
}

func TestDIONAutomaticCallSingleflightAndCredentialRefresh(t *testing.T) {
	f := newDIONSessionFixture(t)
	s := f.session(time.Hour, nil, nil)
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	var wg sync.WaitGroup
	for i := 0; i < 24; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			c, err := s.Credentials(ctx)
			if err != nil || c == nil || c.Username != "opaque-room-1" {
				t.Errorf("shared call: %+v %v", c, err)
			}
		}()
	}
	wg.Wait()
	f.mu.Lock()
	creates, names := f.creates, len(f.names)
	f.mu.Unlock()
	if creates != 1 || names != 1 {
		t.Fatalf("one VPN created %d calls/%d identities", creates, names)
	}
	s.mu.Lock()
	s.creds.RefreshAfter = time.Now().Add(-time.Second)
	s.mu.Unlock()
	if _, err := s.Credentials(ctx); err != nil {
		t.Fatal(err)
	}
	f.mu.Lock()
	creates, subscriptions := f.creates, f.subscriptions
	f.mu.Unlock()
	if creates != 1 || subscriptions != 2 {
		t.Fatal("credential refresh created a new room instead of refreshing same-room signaling")
	}
	other := f.session(time.Hour, nil, nil)
	if _, err := other.Credentials(ctx); err != nil {
		t.Fatal(err)
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.creates != 2 || f.names[0] == f.names[1] {
		t.Fatal("new VPN Connect reused the old anonymous call/name")
	}
}

func TestDIONTimerRotatesIdleCallBeforeReconnectCallback(t *testing.T) {
	f := newDIONSessionFixture(t)
	rotated := make(chan struct{}, 8)
	var s *DIONSession
	s = f.session(time.Hour, func() {
		s.mu.Lock()
		ready := s.creds != nil && s.room != nil && s.creds.Username != "opaque-room-1"
		s.mu.Unlock()
		if !ready {
			t.Error("reconnect callback ran before new call credentials were ready")
		}
		rotated <- struct{}{}
	}, nil)
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	old, err := s.Credentials(ctx)
	if err != nil {
		t.Fatal(err)
	}
	armDIONTestDeadline(s, 100*time.Millisecond)
	// No further credential requests: the timer must still replace the call.
	select {
	case <-rotated:
	case <-ctx.Done():
		t.Fatal("idle call did not rotate")
	}
	s.Close()
	if !old.IsInvalidated() {
		t.Fatal("old credentials remained usable after new-call handoff")
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.creates < 2 || len(f.names) < 2 || f.names[0] == f.names[1] {
		t.Fatal("rotation did not create a new random guest and call")
	}
}

func TestDIONWallDeadlineCheckRotatesAfterSuspension(t *testing.T) {
	f := newDIONSessionFixture(t)
	rotated := make(chan struct{}, 1)
	s := f.session(time.Hour, func() { rotated <- struct{}{} }, nil)
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if _, err := s.Credentials(ctx); err != nil {
		t.Fatal(err)
	}
	s.mu.Lock()
	s.room.deadline = time.Now().UTC().Add(-time.Minute)
	s.mu.Unlock()
	var checks sync.WaitGroup
	for i := 0; i < 32; i++ {
		checks.Add(1)
		go func() { defer checks.Done(); s.CheckDeadline() }()
	}
	checks.Wait()
	select {
	case <-rotated:
	case <-ctx.Done():
		t.Fatal("wake did not rotate overdue wall-clock call")
	}
}

func TestDIONCreationErrorDoesNotRetryMutationOrFallBack(t *testing.T) {
	f := newDIONSessionFixture(t)
	f.mu.Lock()
	f.failCreate = true
	f.mu.Unlock()
	fatal := make(chan error, 1)
	s := f.session(time.Hour, nil, func(err error) { fatal <- err })
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	for i := 0; i < 3; i++ {
		if _, err := s.Credentials(ctx); err == nil || strings.Contains(err.Error(), "private-token") || !strings.Contains(err.Error(), "temporary call creation") {
			t.Fatal("creation failure missing or leaked secret")
		}
	}
	select {
	case <-fatal:
	case <-ctx.Done():
		t.Fatal("creation failure was not surfaced")
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.creates != 1 || len(f.names) != 0 {
		t.Fatal("failed creation was retried and could duplicate rooms")
	}
}

func TestDIONManualDisconnectCancelsCreationAndTimers(t *testing.T) {
	f := newDIONSessionFixture(t)
	f.mu.Lock()
	f.blockCreate = true
	f.mu.Unlock()
	s := f.session(time.Hour, nil, nil)
	result := make(chan error, 1)
	go func() { _, err := s.Credentials(context.Background()); result <- err }()
	select {
	case <-f.createStarted:
	case <-time.After(3 * time.Second):
		t.Fatal("creation did not start")
	}
	s.Close()
	select {
	case err := <-result:
		if err == nil {
			t.Fatal("disconnected creation succeeded")
		}
	case <-time.After(3 * time.Second):
		t.Fatal("creation did not cancel")
	}
}

func TestDIONDisconnectClosesSignalingAndStopsRotation(t *testing.T) {
	f := newDIONSessionFixture(t)
	s := f.session(time.Hour, nil, nil)
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if _, err := s.Credentials(ctx); err != nil {
		t.Fatal(err)
	}
	armDIONTestDeadline(s, 100*time.Millisecond)
	s.Close()
	// Waiting longer than this mock call's renewal interval proves the timer
	// cannot create another anonymous room after manual disconnect.
	timer := time.NewTimer(350 * time.Millisecond)
	defer timer.Stop()
	<-timer.C
	poll := time.NewTicker(5 * time.Millisecond)
	defer poll.Stop()
	for {
		f.mu.Lock()
		creates, sockets := f.creates, f.sockets
		f.mu.Unlock()
		if creates != 1 {
			t.Fatal("disconnect timer created an extra call")
		}
		if sockets == 0 {
			return
		}
		select {
		case <-ctx.Done():
			t.Fatalf("disconnect leaked %d signaling sockets", sockets)
		case <-poll.C:
		}
	}
}

func TestDIONSignalingRecoveryKeepsExistingCall(t *testing.T) {
	f := newDIONSessionFixture(t)
	s := f.session(time.Hour, nil, nil)
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if _, err := s.Credentials(ctx); err != nil {
		t.Fatal(err)
	}
	f.mu.Lock()
	conn := f.connections[0]
	f.mu.Unlock()
	_ = conn.Close()
	ticker := time.NewTicker(5 * time.Millisecond)
	defer ticker.Stop()
	for {
		f.mu.Lock()
		subscriptions, creates, names := f.subscriptions, f.creates, len(f.names)
		f.mu.Unlock()
		if subscriptions >= 2 {
			if creates != 1 || names != 1 {
				t.Fatal("signaling recovery created another anonymous room")
			}
			return
		}
		select {
		case <-ctx.Done():
			t.Fatal("same-room signaling did not reconnect")
		case <-ticker.C:
		}
	}
}

func TestDIONProxyDoesNotLoadVKSeed(t *testing.T) {
	p := NewProxy(Config{VKLink: DIONAutoLink, NumConns: 1, SeededTURN: &TURNCreds{Username: "old-vk", Address: "127.0.0.1:19302"}})
	defer p.Stop()
	if p.config.SeededTURN != nil || p.config.CredCachePath != "" {
		t.Fatal("automatic DION call reused VK seed/cache")
	}
	if p.dion == nil {
		t.Fatal("automatic DION proxy has no session owner")
	}
}

func TestDIONJWTExpiryShortensCallDeadline(t *testing.T) {
	f := newDIONSessionFixture(t)
	f.mu.Lock()
	f.guestTTL = 5 * time.Minute
	f.mu.Unlock()
	s := f.session(DIONCallRotation, nil, nil)
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	c, err := s.Credentials(ctx)
	if err != nil {
		t.Fatal(err)
	}
	s.mu.Lock()
	deadline := s.room.deadline
	s.mu.Unlock()
	remaining := time.Until(deadline)
	if remaining < 3*time.Minute+45*time.Second || remaining > 4*time.Minute+time.Second {
		t.Fatalf("JWT expiry did not shorten55minute policy: %s", remaining)
	}
	if c.RefreshAfter.After(deadline) {
		t.Fatal("credential reuse can outlive guest authorization")
	}
}

func TestDIONNearExpiryGuestJWTRejectedBeforeJoining(t *testing.T) {
	f := newDIONSessionFixture(t)
	f.mu.Lock()
	f.guestTTL = 30 * time.Second
	f.mu.Unlock()
	s := f.session(DIONCallRotation, nil, nil)
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if _, err := s.Credentials(ctx); err == nil || !strings.Contains(err.Error(), "expires too soon") {
		t.Fatal("near-expiry token was not rejected")
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.creates != 1 || len(f.names) != 1 {
		t.Fatal("short-lived guest token triggered another room creation")
	}
}
