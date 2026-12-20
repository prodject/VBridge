package mobile

import (
	"context"
	"encoding/json"
	"errors"
	"net"
	"strconv"
	"time"

	"github.com/amnezia-vpn/amneziawg-apple/pkg/subscription"
)

// FetchSubscription downloads the shared version-1 contract. Android's future
// UI/storage adapter can use this without implementing another HTTP parser.
func FetchSubscription(rawURL, etag string) (string, error) {
	result, err := subscription.Fetch(context.Background(), rawURL, etag)
	if err != nil {
		return "", err
	}
	data, err := json.Marshal(result)
	return string(data), err
}

// ImportSubscription maps all entries before returning any profiles. DION is
// authoritative here: native CSQTT hashes are never used as VK calls.
func ImportSubscription(raw string) (string, error) {
	payload, err := subscription.Parse([]byte(raw))
	if err != nil {
		return "", err
	}
	if payload.ExpiresAt != nil && *payload.ExpiresAt <= time.Now().UnixMilli() {
		return "", errors.New("Multi-link has expired; saved profiles were kept")
	}
	type imported struct {
		ID      string          `json:"id"`
		Profile json.RawMessage `json:"profile"`
	}
	result := struct {
		Name      string     `json:"name"`
		UpdatedAt int64      `json:"updatedAt"`
		ExpiresAt *int64     `json:"expiresAt,omitempty"`
		Entries   []imported `json:"entries"`
	}{Name: payload.Name, UpdatedAt: payload.UpdatedAt, ExpiresAt: payload.ExpiresAt, Entries: []imported{}}
	for _, entry := range payload.Servers {
		rawProfile, e := ImportProfile(entry.Link)
		if e != nil {
			return "", errors.New("Invalid multi-link client configuration")
		}
		var p profile
		if json.Unmarshal([]byte(rawProfile), &p) != nil || p.Mode != entry.Provider {
			return "", errors.New("Invalid multi-link client protocol")
		}
		p.UseDION = true
		p.Hashes = nil
		p.Cookie = ""
		if entry.Name != "" {
			p.Name = entry.Name
		}
		if entry.Peer != "" {
			host, port, e := net.SplitHostPort(entry.Peer)
			if e != nil {
				return "", errors.New("Invalid multi-link server endpoint")
			}
			p.Host = host
			p.Port, _ = strconv.Atoi(port)
		}
		if e = p.validate(); e != nil {
			return "", errors.New("Invalid multi-link client configuration")
		}
		data, _ := json.Marshal(p)
		result.Entries = append(result.Entries, imported{ID: entry.ID, Profile: data})
	}
	data, err := json.Marshal(result)
	return string(data), err
}
