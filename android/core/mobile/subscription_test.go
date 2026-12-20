package mobile

import (
	"encoding/base64"
	"encoding/json"
	"os"
	"testing"
)

func TestSubscriptionDIONOverridesAndAtomicMapping(t *testing.T) {
	raw, err := os.ReadFile("../../../script/tests/csqtt_link_vectors.json")
	if err != nil {
		t.Fatal(err)
	}
	var vectors []struct {
		Name string `json:"name"`
		Link string `json:"link"`
	}
	if json.Unmarshal(raw, &vectors) != nil {
		t.Fatal("invalid vectors")
	}
	links := map[string]string{}
	for _, v := range vectors {
		links[v.Name] = v.Link
	}
	source := map[string]any{"version": 1, "name": "Devices", "updatedAt": 1734300000000, "servers": []map[string]any{
		{"id": "csqtt:hash", "name": "DION client", "provider": "csqtt", "peer": "new.example:48123", "link": links["hashes"]},
		{"id": "csqtt:token", "provider": "csqtt", "peer": "[2001:db8::1]:46000", "link": links["token"]},
	}}
	data, _ := json.Marshal(source)
	for _, text := range []string{string(data), base64.StdEncoding.EncodeToString(data)} {
		result, err := ImportSubscription(text)
		if err != nil {
			t.Fatal(err)
		}
		var mapped struct {
			Entries []struct {
				ID      string
				Profile profile
			}
		}
		if json.Unmarshal([]byte(result), &mapped) != nil || len(mapped.Entries) != 2 {
			t.Fatal("invalid mapping")
		}
		p := mapped.Entries[0].Profile
		if !p.UseDION || len(p.Hashes) != 0 || p.Host != "new.example" || p.Port != 48123 {
			t.Fatal("wrong DION provider or peer priority")
		}
		p = mapped.Entries[1].Profile
		if !p.UseDION || p.Token != "vk1.a+b/c==&%#" || p.Host != "2001:db8::1" {
			t.Fatal("token/IPv6 mapping was lost")
		}
	}
	rows := source["servers"].([]map[string]any)
	rows[1]["link"] = "csqtt://broken"
	data, _ = json.Marshal(source)
	if result, err := ImportSubscription(string(data)); err == nil || result != "" {
		t.Fatal("partial import was published")
	}
}
