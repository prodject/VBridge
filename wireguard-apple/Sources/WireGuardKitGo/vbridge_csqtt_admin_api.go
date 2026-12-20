package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"

	"github.com/amnezia-vpn/amneziawg-apple/pkg/csqtt25"
)

type csqttAdminAPI struct {
	client        *http.Client
	baseURL, host string
}

type csqttAPIClient struct {
	Password  string `json:"password"`
	Name      string `json:"name"`
	Hashes    string `json:"vk_hashes"`
	Hash      string `json:"vk_hash"`
	UseToken  bool   `json:"vk_token"`
	Expires   int64  `json:"expires"`
	Active    bool   `json:"active"`
	Sessions  int    `json:"active_sessions"`
	Up        int64  `json:"up"`
	Down      int64  `json:"down"`
	PeerPort  int    `json:"peer_port"`
	LocalPort int    `json:"local_port"`
	Workers   *int   `json:"workers"`
	IP        string `json:"ip"`
	Link      string `json:"link"`
}

func (a *csqttAdminAPI) request(ctx context.Context, method, path string, body any) ([]byte, string, error) {
	var data []byte
	var err error
	if body != nil {
		data, err = json.Marshal(body)
		if err != nil {
			return nil, "", err
		}
	}
	req, err := http.NewRequestWithContext(ctx, method, a.baseURL+path, bytes.NewReader(data))
	if err != nil {
		return nil, "", err
	}
	req.Host = a.host
	req.Header.Set("Content-Type", "application/json")
	resp, err := a.client.Do(req)
	if err != nil {
		return nil, "", fmt.Errorf("CSQTT web API is unavailable: %w", err)
	}
	defer resp.Body.Close()
	result, err := io.ReadAll(io.LimitReader(resp.Body, 4*1024*1024+1))
	if err != nil {
		return nil, "", err
	}
	if len(result) > 4*1024*1024 {
		return nil, "", fmt.Errorf("CSQTT response is too large")
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		switch resp.StatusCode {
		case 401, 403:
			return nil, "", fmt.Errorf("invalid CSQTT web login/password or expired admin session")
		case 404:
			return nil, "", fmt.Errorf("CSQTT client or API endpoint was not found")
		case 429:
			return nil, "", fmt.Errorf("CSQTT admin rate limit reached; try later")
		}
		message := strings.TrimSpace(string(result))
		if len(message) > 300 {
			message = message[:300]
		}
		return nil, "", fmt.Errorf("CSQTT HTTP %d: %s", resp.StatusCode, message)
	}
	warning := resp.Header.Get("x-csqtt-reload-error")
	var status struct {
		ReloadError *string `json:"reload_error"`
	}
	if json.Unmarshal(result, &status) == nil && status.ReloadError != nil && *status.ReloadError != "" {
		warning = *status.ReloadError
	}
	return result, warning, nil
}

func (a *csqttAdminAPI) list(ctx context.Context) ([]csqttAPIClient, error) {
	body, _, err := a.request(ctx, http.MethodGet, "/api/clients", nil)
	if err != nil {
		return nil, err
	}
	var clients []csqttAPIClient
	if err := json.Unmarshal(body, &clients); err != nil {
		return nil, fmt.Errorf("invalid CSQTT clients response")
	}
	return clients, nil
}

func (a *csqttAdminAPI) authenticate(ctx context.Context, user, password string) (func(), error) {
	_, _, err := a.request(ctx, http.MethodPost, "/api/login", map[string]string{"user": csqttLoginValue(user), "pass": csqttLoginValue(password)})
	if err != nil {
		return nil, err
	}
	base, _ := url.Parse(a.baseURL)
	if a.host != "" {
		base.Host = a.host
	}
	loggedIn := false
	if a.client.Jar != nil {
		for _, cookie := range a.client.Jar.Cookies(base) {
			if cookie.Name == "csqtt_session" && cookie.Value != "" {
				loggedIn = true
			}
		}
	}
	if !loggedIn {
		return nil, fmt.Errorf("CSQTT login returned no secure admin session")
	}
	// Do not fill the server's bounded web-session table with one session per
	// operation. A cleanup has its own short deadline, even after cancellation.
	return func() {
		logout, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		defer cancel()
		_, _, _ = a.request(logout, http.MethodPost, "/api/logout", map[string]any{})
	}, nil
}

func (a *csqttAdminAPI) execute(ctx context.Context, r csqttAdminRequest) serverAdminResponse {
	fail := func(err error) serverAdminResponse {
		return serverAdminResponse{OK: false, Status: "error", Message: err.Error()}
	}
	hashes, err := normalizeCSQTTHashes(r.VKHash)
	if err != nil {
		return fail(err)
	}
	r.VKHash = hashes
	logout, err := a.authenticate(ctx, r.WebUser, r.WebPassword)
	if err != nil {
		return fail(err)
	}
	defer logout()
	clients, err := a.list(ctx)
	if err != nil {
		return fail(err)
	}
	compatible := false
	for _, client := range clients {
		if client.Link == "" {
			continue
		}
		link, err := csqtt25.DecodeLink(client.Link)
		if err != nil || link.Password != client.Password {
			return fail(fmt.Errorf("unsupported CSQTT server; CSQTT 2.5 is required"))
		}
		compatible = true
	}
	if !compatible {
		return fail(fmt.Errorf("server returned no CSQTT 2.5 connection links"))
	}
	if r.Action == "list" {
		state := &serverAdminState{OK: true, Message: "CSQTT 2.5 clients loaded", Passwords: []serverAdminPasswordInfo{}}
		for _, client := range clients {
			row, err := csqttClientInfo(client, r.Host)
			if err != nil {
				return fail(err)
			}
			state.Passwords = append(state.Passwords, row)
		}
		return serverAdminResponse{OK: true, Status: "success", Message: state.Message, State: state}
	}
	var current *csqttAPIClient
	if r.Action != "create" {
		for i := range clients {
			if clients[i].Password == r.ClientPassword {
				current = &clients[i]
				break
			}
		}
		if current == nil {
			return fail(fmt.Errorf("CSQTT client was not found; refresh the list"))
		}
		if current.IP == "10.66.67.2" && (r.Action == "delete" || r.Action == "activate" || r.Action == "deactivate" || r.Action == "extend") {
			return fail(fmt.Errorf("this action is not available for the server owner"))
		}
	}
	path := "/api/clients"
	method := http.MethodPost
	var payload any = map[string]any{}
	if r.Action != "create" {
		path += "/" + url.PathEscape(r.ClientPassword)
	}
	switch r.Action {
	case "create", "update":
		fields := map[string]any{"name": r.Label, "days": r.Days, "hash": r.VKHash, "vk_token": r.UseVKToken, "workers": r.Workers, "local_port": r.LocalPort}
		if r.PeerPort > 0 {
			fields["peer_port"] = r.PeerPort
		}
		if r.Action == "create" && r.NewPassword != "" {
			fields["password"] = r.NewPassword
		}
		payload = fields
	case "delete":
		method = http.MethodDelete
		payload = nil
	case "unbind":
		path += "/unbind"
	case "reset-traffic":
		path += "/reset-traffic"
	case "extend":
		path += "/extend"
		payload = map[string]int{"days": r.Days}
	case "activate", "deactivate":
		if current.Expires > 0 && current.Expires <= time.Now().Unix() {
			return fail(fmt.Errorf("renew the expired client before changing access"))
		}
		// The 2.5 batch endpoint is an explicit setter, including for one
		// access. Retrying or another administrator cannot invert it twice.
		path = "/api/clients/batch-toggle"
		payload = map[string]any{"passwords": []string{r.ClientPassword}, "active": r.Action == "activate"}
	default:
		return fail(fmt.Errorf("unsupported CSQTT action"))
	}
	body, warning, err := a.request(ctx, method, path, payload)
	if err != nil {
		return fail(err)
	}
	if r.Action == "activate" || r.Action == "deactivate" {
		var result struct {
			Updated int `json:"updated"`
		}
		if json.Unmarshal(body, &result) != nil || result.Updated != 1 {
			return fail(fmt.Errorf("CSQTT access was not updated; refresh the client list"))
		}
	}
	return serverAdminResponse{OK: true, Status: "success", Message: "CSQTT client changes saved", Warning: warning}
}

func csqttClientInfo(c csqttAPIClient, host string) (serverAdminPasswordInfo, error) {
	status := "inactive"
	if c.Active {
		status = "active"
	} else if c.Expires > 0 && c.Expires <= time.Now().Unix() {
		status = "expired"
	}
	hashes := c.Hashes
	if hashes == "" {
		hashes = c.Hash
	}
	link := c.Link
	if link != "" {
		decoded, err := csqtt25.DecodeLink(link)
		if err != nil || decoded.Password != c.Password {
			return serverAdminPasswordInfo{}, fmt.Errorf("server returned an unsupported CSQTT link")
		}
		// The API is reached on loopback; exports must use the public SSH
		// host entered by the administrator, including IPv6 literals.
		decoded.Host = host
		link, err = csqtt25.EncodeLink(decoded)
		if err != nil {
			return serverAdminPasswordInfo{}, err
		}
	} else if !c.UseToken {
		var calls []string
		for _, hash := range strings.Split(hashes, ",") {
			if h := strings.TrimSpace(hash); h != "" {
				calls = append(calls, h)
			}
		}
		var err error
		link, err = csqtt25.EncodeLink(csqtt25.Link{Host: host, Port: c.PeerPort, Password: c.Password, Hashes: calls})
		if err != nil {
			return serverAdminPasswordInfo{}, err
		}
	}
	return serverAdminPasswordInfo{Password: c.Password, Label: c.Name, VKHash: hashes, Ports: fmt.Sprintf("%d,0,%d", c.PeerPort, c.LocalPort), Status: status, ExpiresAt: c.Expires, UpBytes: c.Up, DownBytes: c.Down, Workers: c.Workers, QuickLink: link, Owner: c.IP == "10.66.67.2", VKToken: c.UseToken, ActiveSessions: c.Sessions}, nil
}
