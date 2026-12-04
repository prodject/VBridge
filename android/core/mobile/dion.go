package mobile

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strings"
	"time"

	"github.com/amnezia-vpn/amneziawg-apple/pkg/proxy"
	"github.com/google/uuid"
)

// AuthorizationStore persists a rotated single-use token synchronously, before
// the shared connector can create another room. Android implements this using
// its encrypted Keystore vault; returning false aborts the operation.
type AuthorizationStore interface{ SaveDION(record string) bool }

func SetDIONAuthorization(record string, store AuthorizationStore) error {
	var auth proxy.DIONAuthorization
	if store == nil || json.Unmarshal([]byte(record), &auth) != nil || !auth.Valid() {
		return proxy.ErrDIONAuthorization
	}
	rememberDIONSecrets(auth.AccessToken, auth.RefreshToken)
	return proxy.SetDIONAuthorization(auth, func(next proxy.DIONAuthorization) error {
		rememberDIONSecrets(next.AccessToken, next.RefreshToken)
		data, err := json.Marshal(next)
		if err != nil {
			return err
		}
		if !store.SaveDION(string(data)) {
			return errors.New("Не удалось сохранить обновлённую сессию DION")
		}
		return nil
	})
}
func ClearDIONAuthorization() { proxy.ClearDIONAuthorization() }

// Called after the WebView has navigated to about:blank, leaving native code
// as the sole refresh owner. Passwords never cross this boundary.
func AuthorizeDION(cookie string) (string, error) {
	invalid := errors.New("Завершите вход в аккаунт DION и повторите сохранение")
	if len(cookie) > 131072 || controls(cookie) {
		return "", invalid
	}
	cookies := (&http.Request{Header: http.Header{"Cookie": []string{cookie}}}).Cookies()
	var access, refresh string
	for _, c := range cookies {
		switch c.Name {
		case "vc-access-token":
			access = c.Value
		case "vc-refresh-token":
			refresh = c.Value
		}
	}
	if refresh == "" {
		return "", invalid
	}
	client := &http.Client{Timeout: 15 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	headers := func(r *http.Request) {
		r.Header.Set("User-Agent", "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36")
		r.Header.Set("Origin", "https://dion.vc")
		r.Header.Set("Referer", "https://dion.vc/")
		r.Header.Set("Accept", "application/json")
	}
	req, _ := http.NewRequest("POST", "https://api.dion.vc/platform/v1/auth/refresh/web", strings.NewReader(""))
	headers(req)
	req.AddCookie(&http.Cookie{Name: "vc-refresh-token", Value: refresh})
	if access != "" {
		req.AddCookie(&http.Cookie{Name: "vc-access-token", Value: access})
	}
	response, err := client.Do(req)
	if err != nil {
		return "", errors.New("Не удалось связаться с DION. Повторите вход")
	}
	defer response.Body.Close()
	var tokens struct {
		Access  string `json:"access_token"`
		Refresh string `json:"refresh_token"`
	}
	if response.StatusCode != 200 || json.NewDecoder(io.LimitReader(response.Body, 1<<20)).Decode(&tokens) != nil || tokens.Access == "" {
		return "", invalid
	}
	access = tokens.Access
	if tokens.Refresh != "" {
		refresh = tokens.Refresh
	}
	var expiry float64
	for _, c := range response.Cookies() {
		if c.Name == "vc-refresh-token" {
			refresh = c.Value
			if c.MaxAge < 0 {
				return "", invalid
			}
			if !c.Expires.IsZero() {
				expiry = float64(c.Expires.Unix())
			} else if c.MaxAge > 0 {
				expiry = float64(time.Now().Add(time.Duration(c.MaxAge) * time.Second).Unix())
			}
		}
	}
	req, _ = http.NewRequest("GET", "https://api.dion.vc/platform/v1/whoami", nil)
	headers(req)
	req.Header.Set("Authorization", "Bearer "+access)
	identity, err := client.Do(req)
	if err != nil {
		return "", errors.New("Не удалось проверить аккаунт DION. Повторите вход")
	}
	defer identity.Body.Close()
	var who struct {
		Authorized *bool `json:"is_authorized"`
		Guest      *bool `json:"is_guest"`
	}
	if identity.StatusCode != 200 || json.NewDecoder(io.LimitReader(identity.Body, 1<<20)).Decode(&who) != nil || who.Authorized == nil || who.Guest == nil || !*who.Authorized || *who.Guest {
		return "", errors.New("Нужен аккаунт DION: гостевая сессия не может создавать звонки")
	}
	auth := proxy.DIONAuthorization{AuthorizationID: uuid.NewString(), AccessToken: access, RefreshToken: refresh, RefreshExpiresAt: expiry}
	if !auth.Valid() {
		return "", invalid
	}
	data, _ := json.Marshal(auth)
	return string(data), nil
}
