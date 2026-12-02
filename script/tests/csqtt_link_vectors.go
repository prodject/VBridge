// Run from the WireGuardKitGo module with go run /path/to/this/file.go.
// Fixtures compare the production Go link encoder with the Swift importer.
package main

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"os"

	"github.com/amnezia-vpn/amneziawg-apple/pkg/csqtt25"
)

type vector struct {
	Name     string   `json:"name"`
	Link     string   `json:"link"`
	Valid    bool     `json:"valid"`
	Host     string   `json:"host,omitempty"`
	Port     int      `json:"port,omitempty"`
	Password string   `json:"password,omitempty"`
	Hashes   []string `json:"hashes,omitempty"`
	Token    string   `json:"token,omitempty"`
}

func encrypted(plain string) string {
	key := sha256.Sum256([]byte("csqtt-chiper-key"))
	block, _ := aes.NewCipher(key[:])
	g, _ := cipher.NewGCM(block)
	mac := hmac.New(sha256.New, key[:])
	mac.Write([]byte(plain))
	iv := mac.Sum(nil)[:12]
	return "csqtt://" + base64.RawURLEncoding.EncodeToString(append(iv, g.Seal(nil, iv, []byte(plain), nil)...))
}

func main() {
	var vectors []vector
	for _, item := range []struct {
		name   string
		fields csqtt25.Link
	}{
		{"hashes", csqtt25.Link{Host: "vpn.example.com", Port: 56000, Password: "p &+%=#/? Пароль", Hashes: []string{"abcdefghijklmnop", "ZYXWVUTSRQPONMLK_-"}}},
		{"token", csqtt25.Link{Host: "192.0.2.1", Port: 1, Password: "secret", Token: "vk1.a+b/c==&%#"}},
		{"ipv6", csqtt25.Link{Host: "2001:db8::1", Port: 65535, Password: "secret"}},
		{"padded_hash", csqtt25.Link{Host: "vpn.example.com", Port: 56000, Password: "secret", Hashes: []string{"abcdefghijklmnop=="}}},
		{"no_calls", csqtt25.Link{Host: "localhost", Port: 56000, Password: "secret"}},
	} {
		l := item.fields
		link, err := csqtt25.EncodeLink(l)
		if err != nil {
			panic(err)
		}
		vectors = append(vectors, vector{item.name, link, true, l.Host, l.Port, l.Password, l.Hashes, l.Token})
	}
	for _, item := range []struct{ name, plain string }{
		{"wrong_version", "connect?v=1&host=server&peer=9&password=p"},
		{"duplicate_host", "connect?v=2&host=server&host=other&peer=9&password=p"},
		{"missing_password", "connect?v=2&host=server&peer=9"},
		{"empty_password", "connect?v=2&host=server&peer=9&password=%20"},
		{"pipe_password", "connect?v=2&host=server&peer=9&password=p%7Cx"},
		{"control_password", "connect?v=2&host=server&peer=9&password=p%00x"},
		{"bad_host", "connect?v=2&host=server/path&peer=9&password=p"},
		{"bad_ipv6", "connect?v=2&host=::invalid&peer=9&password=p"},
		{"zero_port", "connect?v=2&host=server&peer=0&password=p"},
		{"large_port", "connect?v=2&host=server&peer=65536&password=p"},
		{"bad_percent", "connect?v=2&host=server&peer=9&password=%zz"},
		{"wrong_payload", "other?v=2&host=server&peer=9&password=p"},
		{"short_hash", "connect?v=2&host=server&peer=9&password=p&hashes=short"},
		{"empty_hash", "connect?v=2&host=server&peer=9&password=p&hashes=abcdefghijklmnop+"},
		{"duplicate_hash", "connect?v=2&host=server&peer=9&password=p&hashes=abcdefghijklmnop+abcdefghijklmnop"},
		{"both_credentials", "connect?v=2&host=server&peer=9&password=p&hashes=abcdefghijklmnop&token=token"},
		{"token_whitespace", "connect?v=2&host=server&peer=9&password=p&token=tok%20en"},
	} {
		vectors = append(vectors, vector{Name: item.name, Link: encrypted(item.plain)})
	}
	vectors = append(vectors, vector{Name: "plaintext", Link: "csqtt://connect?v=2&host=server&peer=9&password=p&hashes=abcdefghijklmnop"}, vector{Name: "old_uri", Link: "csqtt://password@server:9"})
	encoder := json.NewEncoder(os.Stdout)
	encoder.SetIndent("", "  ")
	if err := encoder.Encode(vectors); err != nil {
		panic(err)
	}
}
