package proxy

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strings"
	"sync"
	"time"
	"unicode"
)

var ErrDIONAuthorization = errors.New("DION: sign in through Settings → DION Authorization")

type DIONAuthorization struct {
	AuthorizationID  string  `json:"authorization_id"`
	AccessToken      string  `json:"access_token"`
	RefreshToken     string  `json:"refresh_token"`
	RefreshExpiresAt float64 `json:"refresh_expires_at,omitempty"`
}

func (a DIONAuthorization) Valid() bool {
	if a.AuthorizationID == "" || len(a.AuthorizationID) > 256 {
		return false
	}
	for _, token := range []string{a.AccessToken, a.RefreshToken} {
		if token == "" || len(token) > 65536 || strings.IndexFunc(token, unicode.IsControl) >= 0 {
			return false
		}
	}
	return a.RefreshExpiresAt <= 0 || a.RefreshExpiresAt > float64(time.Now().Unix())
}

type dionAuthorizationState struct {
	mu    sync.Mutex
	auth  DIONAuthorization
	save  func(DIONAuthorization) error
	dirty bool
}

var dionCreator dionAuthorizationState

func SetDIONAuthorization(a DIONAuthorization, save func(DIONAuthorization) error) error {
	if !a.Valid() {
		return ErrDIONAuthorization
	}
	dionCreator.mu.Lock()
	defer dionCreator.mu.Unlock()
	// A repeated start in the same process must not restore a spent refresh token.
	if dionCreator.auth.AuthorizationID != a.AuthorizationID {
		dionCreator.auth = a
		dionCreator.dirty = false
	}
	dionCreator.save = save
	return nil
}

func ClearDIONAuthorization() {
	dionCreator.mu.Lock()
	defer dionCreator.mu.Unlock()
	dionCreator.auth = DIONAuthorization{}
	dionCreator.save = nil
	dionCreator.dirty = false
}

func (s *dionAuthorizationState) access(ctx context.Context, client *http.Client, api string) (string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := ctx.Err(); err != nil {
		return "", err
	}
	if !s.auth.Valid() {
		return "", ErrDIONAuthorization
	}
	if s.dirty {
		if s.save == nil || s.save(s.auth) != nil {
			return "", errors.New("DION: unable to save renewed authorization securely")
		}
		s.dirty = false
	}
	if expiry, ok := dionJWTExpiry(s.auth.AccessToken); ok && time.Until(expiry) > 90*time.Second {
		return s.auth.AccessToken, nil
	}
	// One owner serializes refreshes: DION invalidates the previous refresh token.
	req, err := http.NewRequestWithContext(ctx, "POST", api+"/platform/v1/auth/refresh/web", bytes.NewReader(nil))
	if err != nil {
		return "", ErrDIONAuthorization
	}
	dionHeaders(req, "")
	req.AddCookie(&http.Cookie{Name: "vc-access-token", Value: s.auth.AccessToken})
	req.AddCookie(&http.Cookie{Name: "vc-refresh-token", Value: s.auth.RefreshToken})
	c := *client
	c.Jar = nil
	response, err := c.Do(req)
	if err != nil {
		return "", errors.New("DION: account refresh failed; check the connection")
	}
	defer response.Body.Close()
	if response.StatusCode == 401 || response.StatusCode == 403 {
		return "", ErrDIONAuthorization
	}
	if response.StatusCode != 200 {
		return "", errors.New("DION: account refresh temporarily unavailable")
	}
	var tokens struct {
		AccessToken  string `json:"access_token"`
		RefreshToken string `json:"refresh_token"`
	}
	if json.NewDecoder(io.LimitReader(response.Body, 1<<20)).Decode(&tokens) != nil || tokens.AccessToken == "" {
		return "", errors.New("DION: invalid account refresh response")
	}
	next := s.auth
	next.AccessToken = tokens.AccessToken
	if tokens.RefreshToken != "" {
		next.RefreshToken = tokens.RefreshToken
		next.RefreshExpiresAt = 0
	}
	for _, cookie := range response.Cookies() {
		if cookie.Name == "vc-refresh-token" {
			next.RefreshToken = cookie.Value
			next.RefreshExpiresAt = 0
			if !cookie.Expires.IsZero() {
				next.RefreshExpiresAt = float64(cookie.Expires.Unix())
			} else if cookie.MaxAge > 0 {
				next.RefreshExpiresAt = float64(time.Now().Add(time.Duration(cookie.MaxAge) * time.Second).Unix())
			} else if cookie.MaxAge < 0 {
				return "", ErrDIONAuthorization
			}
		}
	}
	if !next.Valid() {
		return "", ErrDIONAuthorization
	}
	// Keep the new token even if persistence fails: the old one may be spent.
	s.auth = next
	s.dirty = true
	if s.save == nil || s.save(next) != nil {
		return "", errors.New("DION: unable to save renewed authorization securely; reconnect or sign in again")
	}
	s.dirty = false
	expiry, ok := dionJWTExpiry(next.AccessToken)
	if !ok || time.Until(expiry) <= 90*time.Second {
		return "", ErrDIONAuthorization
	}
	return next.AccessToken, nil
}
