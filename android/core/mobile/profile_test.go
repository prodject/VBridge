package mobile

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"

	"github.com/amnezia-vpn/amneziawg-apple/pkg/proxy"
)

func TestImportUsesAppleCompatibilityVectors(t *testing.T) {
	path := filepath.Join("..", "..", "..", "script", "tests", "csqtt_link_vectors.json")
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	var vectors []struct {
		Name, Link string
		Valid      bool
		Host       string
		Port       int
		Password   string
		Hashes     []string
		Token      string
	}
	if err = json.Unmarshal(data, &vectors); err != nil {
		t.Fatal(err)
	}
	for _, v := range vectors {
		t.Run(v.Name, func(t *testing.T) {
			parsed, err := ImportProfile(v.Link)
			if !v.Valid {
				if err == nil {
					t.Fatal("accepted invalid link")
				}
				return
			}
			if err != nil {
				t.Fatal(err)
			}
			var p profile
			if json.Unmarshal([]byte(parsed), &p) != nil {
				t.Fatal("bad profile JSON")
			}
			if p.Host != v.Host || p.Port != v.Port || p.Password != v.Password || p.Token != v.Token {
				t.Fatalf("decoded fields changed: %s", v.Name)
			}
		})
	}
}
func TestProfileRoundTripAndSecretBoundary(t *testing.T) {
	raw := `{"name":"Test","host":"vpn.example.com","port":46000,"password":"private","hashes":["abcdefghijklmnop"],"workers":20,"cookie":"remixsid=must-not-import"}`
	result, err := ImportProfile(raw)
	if err != nil {
		t.Fatal(err)
	}
	var p profile
	json.Unmarshal([]byte(result), &p)
	if p.Cookie != "" || p.Workers != 20 {
		t.Fatal("device-local cookie leaked through import")
	}
	for _, bad := range []string{`{"host":"x/evil","port":1,"password":"p"}`, `{"host":"x","port":0,"password":"p"}`, `{"host":"x","port":1,"password":"p","workers":101}`} {
		if _, err := ImportProfile(bad); err == nil {
			t.Fatal("invalid profile accepted")
		}
	}
}
func TestRelayQuotaIsNotMultipliedByDuplicateAddresses(t *testing.T) {
	p := &credentialPool{fetch: func(context.Context, int) (*proxy.TURNCreds, error) {
		return &proxy.TURNCreds{Address: "127.0.0.1:3478", Addresses: []string{"127.0.0.1:3478", "127.0.0.2:3478"}, Username: "seed", Password: "p"}, nil
	}}
	var releases []func()
	counts := map[string]int{}
	for id := 1; id <= 20; id++ {
		c, release, err := p.acquire(context.Background(), id)
		if err != nil {
			t.Fatal(err)
		}
		counts[c.Address]++
		releases = append(releases, release)
	}
	if len(counts) != 2 || counts["127.0.0.1:3478"] != 10 {
		t.Fatal("relay distribution changed")
	}
	if _, _, err := p.acquire(context.Background(), 21); err == nil {
		t.Fatal("duplicate credential bypassed quota")
	}
	releases[0]()
	releases[0]()
	_, release, err := p.acquire(context.Background(), 21)
	if err != nil {
		t.Fatal(err)
	}
	release()
	for _, release := range releases {
		release()
	}
}

func TestDIONProfileRoundTrip(t *testing.T) {
	raw := `{"name":"DION","host":"vpn.example.com","port":46000,"password":"private","hashes":["abcdefghijklmnop"],"workers":3,"useDION":true,"cookie":"must-not-export"}`
	result, err := ImportProfile(raw)
	if err != nil {
		t.Fatal(err)
	}
	var p profile
	if json.Unmarshal([]byte(result), &p) != nil || !p.UseDION || p.Hashes[0] != "abcdefghijklmnop" || p.Cookie != "" {
		t.Fatal("DION/VK state lost in profile import")
	}

}
