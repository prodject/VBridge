// Package subscription implements the version-1 client contract shared by Apple
// and Android. Link decoding remains with each platform's established importer.
package subscription

import (
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"
)

const MaxBytes = 4 * 1024 * 1024

type Error struct {
	Code    string
	Message string
}

func (e *Error) Error() string        { return e.Message }
func fail(code, message string) error { return &Error{code, message} }

type Entry struct {
	ID       string `json:"id"`
	Name     string `json:"name"`
	Provider string `json:"provider"`
	Peer     string `json:"peer,omitempty"`
	Link     string `json:"link"`
	Turn     string `json:"turn"`
	UseDION  bool   `json:"useDION"`
	Enabled  *bool  `json:"enabled,omitempty"`
}

type Payload struct {
	Version   int     `json:"version"`
	Name      string  `json:"name"`
	UpdatedAt int64   `json:"updatedAt"`
	ExpiresAt *int64  `json:"expiresAt,omitempty"`
	Servers   []Entry `json:"servers"`
}

type Result struct {
	ID          string   `json:"id"`
	URL         string   `json:"url"`
	NotModified bool     `json:"notModified"`
	ETag        string   `json:"etag,omitempty"`
	Payload     *Payload `json:"payload,omitempty"`
}

func NormalizeURL(raw string) (string, error) {
	raw = strings.TrimSpace(raw)
	if len(raw) > 8192 {
		return "", fail("invalid_url", "Invalid multi-link URL")
	}
	u, err := url.Parse(raw)
	if u != nil {
		u.Scheme = strings.ToLower(u.Scheme)
	}
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Hostname() == "" || u.Opaque != "" {
		return "", fail("invalid_url", "Enter an HTTP or HTTPS multi-link URL")
	}
	if strings.ContainsAny(u.Host, "\r\n\t ") {
		return "", fail("invalid_url", "Invalid multi-link host")
	}
	if u.Port() != "" {
		port, e := strconv.Atoi(u.Port())
		if e != nil || port < 1 || port > 65535 {
			return "", fail("invalid_url", "Invalid multi-link port")
		}
	}
	u.Fragment = ""
	return u.String(), nil
}

func ID(rawURL string) string {
	sum := sha256.Sum256([]byte(rawURL))
	return hex.EncodeToString(sum[:8])
}

func ValidPeer(peer string) bool {
	host, port, err := net.SplitHostPort(peer)
	if err != nil || host == "" || strings.ContainsAny(host, "/\\@?#\r\n\t ") {
		return false
	}
	number, err := strconv.Atoi(port)
	return err == nil && number >= 1 && number <= 65535
}

func Parse(body []byte) (*Payload, error) {
	if len(body) > MaxBytes {
		return nil, fail("too_large", "Multi-link response exceeds the size limit")
	}
	body = []byte(strings.TrimSpace(string(body)))
	if len(body) == 0 {
		return nil, fail("invalid_payload", "Empty multi-link response")
	}
	if body[0] != '{' {
		raw := strings.Join(strings.Fields(string(body)), "")
		var decoded []byte
		for _, encoding := range []*base64.Encoding{base64.StdEncoding, base64.RawStdEncoding, base64.URLEncoding, base64.RawURLEncoding} {
			if value, err := encoding.DecodeString(raw); err == nil {
				decoded = value
				break
			}
		}
		if len(decoded) == 0 {
			return nil, fail("invalid_payload", "Invalid multi-link JSON or base64 response")
		}
		body = decoded
	}
	var p Payload
	if json.Unmarshal(body, &p) != nil || p.Version != 1 || p.Servers == nil || len(p.Servers) > 1000 || p.UpdatedAt < 0 || (p.ExpiresAt != nil && *p.ExpiresAt < 0) {
		return nil, fail("invalid_payload", "Unsupported or damaged multi-link response")
	}
	if p.ExpiresAt != nil && *p.ExpiresAt == 0 {
		p.ExpiresAt = nil
	}
	if strings.TrimSpace(p.Name) == "" {
		p.Name = "Multi-Link"
	}
	seen := map[string]bool{}
	rows := make([]Entry, 0, len(p.Servers))
	for _, row := range p.Servers {
		if row.Enabled != nil && !*row.Enabled {
			continue
		}
		if row.Provider != "srtp" && row.Provider != "csqtt" {
			return nil, fail("invalid_payload", "Unsupported multi-link protocol")
		}
		if row.Link == "" || len(row.Link) > 65536 || (row.Peer != "" && !ValidPeer(row.Peer)) {
			return nil, fail("invalid_payload", "Invalid multi-link client")
		}
		if row.Provider == "srtp" && !strings.HasPrefix(row.Link, "vbridge://") {
			return nil, fail("invalid_payload", "Invalid SRTP client link")
		}
		if row.Provider == "csqtt" && !strings.HasPrefix(row.Link, "csqtt://") && !strings.HasPrefix(row.Link, "vbridge://") {
			return nil, fail("invalid_payload", "Invalid CSQTT client link")
		}
		if row.ID == "" {
			sum := sha256.Sum256([]byte(row.Link))
			row.ID = row.Provider + ":" + hex.EncodeToString(sum[:6])
		}
		if seen[row.ID] {
			return nil, fail("invalid_payload", "Duplicate multi-link client identity")
		}
		seen[row.ID] = true
		if strings.TrimSpace(row.Name) == "" {
			row.Name = strings.ToUpper(row.Provider)
		}
		row.UseDION = true
		row.Turn = "dion:auto"
		rows = append(rows, row)
	}
	p.Servers = rows
	return &p, nil
}

// Fetch never exposes the URL, capability token, body or TLS/network error detail
// in diagnostics. Redirects carry no referrer and never downgrade HTTPS.
func Fetch(ctx context.Context, rawURL, etag string) (*Result, error) {
	normalized, err := NormalizeURL(rawURL)
	if err != nil {
		return nil, err
	}
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, normalized, nil)
	if err != nil {
		return nil, fail("invalid_url", "Invalid multi-link URL")
	}
	request.Header.Set("Accept", "application/json, text/plain;q=0.9")
	request.Header.Set("Cache-Control", "no-cache")
	if etag != "" {
		request.Header.Set("If-None-Match", etag)
	}
	client := &http.Client{Timeout: 20 * time.Second, CheckRedirect: func(req *http.Request, via []*http.Request) error {
		if len(via) >= 5 {
			return fail("redirect", "Too many multi-link redirects")
		}
		if req.URL.Scheme != "http" && req.URL.Scheme != "https" {
			return fail("redirect", "Unsupported multi-link redirect")
		}
		previous := via[len(via)-1].URL
		if req.URL.User != nil && (req.URL.Host != previous.Host || previous.User == nil || req.URL.User.String() != previous.User.String()) {
			return fail("redirect", "Unsupported multi-link credentials redirect")
		}
		if via[len(via)-1].URL.Scheme == "https" && req.URL.Scheme != "https" {
			return fail("redirect", "Insecure multi-link redirect")
		}
		req.Header.Del("Referer")
		if req.URL.Host != via[len(via)-1].URL.Host {
			req.Header.Del("If-None-Match")
			req.Header.Del("Authorization")
		}
		return nil
	}}
	response, err := client.Do(request)
	if err != nil {
		return nil, fail("network", "Unable to download multi-link; check the connection and server")
	}
	defer response.Body.Close()
	result := &Result{ID: ID(normalized), URL: normalized, ETag: response.Header.Get("ETag")}
	if len(result.ETag) > 1024 {
		result.ETag = ""
	}
	switch response.StatusCode {
	case http.StatusNotModified:
		if etag == "" {
			return nil, fail("invalid_response", "Unexpected multi-link cache response")
		}
		result.NotModified = true
		if result.ETag == "" {
			result.ETag = etag
		}
		return result, nil
	case http.StatusNotFound:
		return nil, fail("not_found", "Multi-link was removed or revoked; saved profiles were kept")
	case http.StatusGone:
		return nil, fail("expired", "Multi-link has expired; saved profiles were kept")
	case http.StatusOK:
	default:
		return nil, fail("http", "Multi-link server returned an error; saved profiles were kept")
	}
	raw, err := io.ReadAll(io.LimitReader(response.Body, MaxBytes+1))
	if err != nil {
		return nil, fail("network", "Unable to read multi-link response")
	}
	p, err := Parse(raw)
	if err != nil {
		return nil, err
	}
	if p.ExpiresAt != nil && *p.ExpiresAt <= time.Now().UnixMilli() {
		return nil, fail("expired", "Multi-link has expired; saved profiles were kept")
	}
	result.Payload = p
	return result, nil
}
