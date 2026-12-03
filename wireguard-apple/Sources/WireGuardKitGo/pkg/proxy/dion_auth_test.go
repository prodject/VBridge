package proxy

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func dionAuthTestToken(expiry time.Time) string {
	raw, _ := json.Marshal(map[string]any{"exp": expiry.Unix()})
	return "header." + base64.RawURLEncoding.EncodeToString(raw) + ".signature"
}

func TestDIONCreatorRefreshSingleOwnerAndPersistedRotation(t *testing.T) {
	var requests, saves atomic.Int32
	token := dionAuthTestToken(time.Now().Add(time.Hour))
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		requests.Add(1)
		cookie, err := r.Cookie("vc-refresh-token")
		if r.URL.Path != "/platform/v1/auth/refresh/web" || r.Method != "POST" || err != nil || cookie.Value != "old-refresh" || r.Header.Get("Authorization") != "" {
			t.Error("refresh mixed creator/guest credentials")
		}
		http.SetCookie(w, &http.Cookie{Name: "vc-refresh-token", Value: "rotated-refresh", Path: "/"})
		json.NewEncoder(w).Encode(map[string]string{"access_token": token})
	}))
	defer server.Close()
	state := &dionAuthorizationState{auth: DIONAuthorization{AuthorizationID: "account", AccessToken: dionAuthTestToken(time.Now().Add(-time.Minute)), RefreshToken: "old-refresh"}, save: func(next DIONAuthorization) error {
		if next.RefreshToken != "rotated-refresh" || next.AccessToken != token {
			t.Error("new tokens not persisted together")
		}
		saves.Add(1)
		return nil
	}}
	var workers sync.WaitGroup
	for i := 0; i < 20; i++ {
		workers.Add(1)
		go func() {
			defer workers.Done()
			got, err := state.access(context.Background(), server.Client(), server.URL)
			if err != nil || got != token {
				t.Error("parallel creator failed", err)
			}
		}()
	}
	workers.Wait()
	if requests.Load() != 1 || saves.Load() != 1 {
		t.Fatal("single-use refresh token was shared by multiple owners")
	}
}

func TestDIONCreatorDoesNotReuseSpentTokenAfterPersistenceFailure(t *testing.T) {
	var calls int
	token := dionAuthTestToken(time.Now().Add(time.Hour))
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		calls++
		json.NewEncoder(w).Encode(map[string]string{"access_token": token, "refresh_token": "new-refresh"})
	}))
	defer server.Close()
	fail := true
	state := &dionAuthorizationState{auth: DIONAuthorization{AuthorizationID: "account", AccessToken: "expired", RefreshToken: "old-refresh"}, save: func(next DIONAuthorization) error {
		if fail {
			return errors.New("locked keychain")
		}
		return nil
	}}
	if _, err := state.access(context.Background(), server.Client(), server.URL); err == nil {
		t.Fatal("continued without saving rotated refresh token")
	}
	fail = false
	if _, err := state.access(context.Background(), server.Client(), server.URL); err != nil {
		t.Fatal(err)
	}
	if calls != 1 || state.auth.RefreshToken != "new-refresh" {
		t.Fatal("spent refresh token was replayed")
	}
}

func TestDIONAutoCallRequiresCreatorAuthorization(t *testing.T) {
	ClearDIONAuthorization()
	c := newDIONConnector()
	defer c.close()
	if _, err := c.createRoom(context.Background()); !errors.Is(err, ErrDIONAuthorization) {
		t.Fatal("automatic call attempted anonymous creation", err)
	}
}

func TestDIONRepeatedStartCannotRestoreStaleAppTokens(t *testing.T) {
	defer ClearDIONAuthorization()
	old := DIONAuthorization{AuthorizationID: "account-a", AccessToken: "initial", RefreshToken: "initial-refresh"}
	if err := SetDIONAuthorization(old, func(DIONAuthorization) error { return nil }); err != nil {
		t.Fatal(err)
	}
	dionCreator.mu.Lock()
	dionCreator.auth.RefreshToken = "rotated"
	dionCreator.mu.Unlock()
	if err := SetDIONAuthorization(old, func(DIONAuthorization) error { return nil }); err != nil {
		t.Fatal(err)
	}
	dionCreator.mu.Lock()
	got := dionCreator.auth.RefreshToken
	dionCreator.mu.Unlock()
	if got != "rotated" {
		t.Fatal("reconnect restored single-use token from app")
	}
	ClearDIONAuthorization()
	if _, err := dionCreator.access(context.Background(), http.DefaultClient, "https://api.dion.vc"); !errors.Is(err, ErrDIONAuthorization) {
		t.Fatal("logout retained creator credentials")
	}
}
