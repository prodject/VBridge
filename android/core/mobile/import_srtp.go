package mobile

import (
	"encoding/base64"
	"encoding/json"
	"errors"
	"net"
	"net/url"
	"strconv"
	"strings"
)

func decodeConnectionData(value string) ([]byte, error) {
	if len(value) == 0 || len(value) > 65536 {
		return nil, invalidProfile()
	}
	for _, encoding := range []*base64.Encoding{base64.RawURLEncoding, base64.URLEncoding, base64.RawStdEncoding, base64.StdEncoding} {
		if data, err := encoding.DecodeString(value); err == nil && len(data) <= 65536 {
			return data, nil
		}
	}
	return nil, invalidProfile()
}

func importSRTPLink(raw string) (profile, error) {
	var p profile
	p.Mode = "srtp"
	if strings.HasPrefix(strings.ToLower(raw), "vbridge://") {
		// Native VBridge SRTP export (including the server management screen).
		encoded, err := url.PathUnescape(raw[len("vbridge://"):])
		if err != nil {
			return p, invalidProfile()
		}
		data, err := decodeConnectionData(encoded)
		if err != nil {
			return p, err
		}
		var source struct {
			Mode     string `json:"mode"`
			Peer     string `json:"peer"`
			WG       string `json:"wg"`
			Name     string `json:"name"`
			Calls    string `json:"turn"`
			Workers  int    `json:"n"`
			UDP      *bool  `json:"udp"`
			UseDION  bool   `json:"useDION"`
			TurnHost string `json:"turnHost"`
			TurnPort string `json:"turnPort"`
		}
		if json.Unmarshal(data, &source) != nil {
			return p, invalidProfile()
		}
		if source.Mode != "srtp" {
			return p, errors.New("Ссылка VBridge должна содержать профиль SRTP")
		}
		if source.TurnHost != "" || source.TurnPort != "" {
			return p, errors.New("Импорт SRTP с переопределением TURN пока не поддерживается")
		}
		p.Host, p.Port, err = importPeer(source.Peer)
		if err != nil {
			return p, err
		}
		p.Name, p.WGQuickConfig, p.Workers, p.UseUDP, p.UseDION = source.Name, source.WG, source.Workers, source.UDP, source.UseDION
		p.importCalls(source.Calls)
		return p, nil
	}
	u, err := url.Parse(raw)
	if err != nil || !strings.EqualFold(u.Scheme, "vkturnproxy") || !strings.EqualFold(u.Host, "import") || u.User != nil || (u.Path != "" && u.Path != "/") || u.Fragment != "" {
		return p, invalidProfile()
	}
	query, err := url.ParseQuery(u.RawQuery)
	if err != nil || len(query["data"]) != 1 {
		return p, invalidProfile()
	}
	data, err := decodeConnectionData(query.Get("data"))
	if err != nil {
		return p, err
	}
	var source struct {
		Version  int    `json:"version"`
		Type     string `json:"type"`
		Settings struct {
			SRTP    bool   `json:"useSrtp"`
			WrapA   bool   `json:"useWrapA"`
			Wrap    bool   `json:"useWrap"`
			WrapS   bool   `json:"useWrapS"`
			CSQTT   bool   `json:"useCsqtt"`
			Peer    string `json:"peerAddress"`
			Name    string `json:"serverName"`
			Calls   string `json:"vkLink"`
			Workers int    `json:"numConnections"`
			UDP     *bool  `json:"useUDP"`
			UseDION bool   `json:"useDION"`
			Private string `json:"privateKey"`
			Public  string `json:"peerPublicKey"`
			PSK     string `json:"presharedKey"`
			Address string `json:"tunnelAddress"`
			Allowed string `json:"allowedIPs"`
			DNS     string `json:"dnsServers"`
		} `json:"settings"`
	}
	if json.Unmarshal(data, &source) != nil || source.Version != 1 || source.Type != "connection" {
		return p, invalidProfile()
	}
	s := source.Settings
	if !s.SRTP || s.WrapA || s.Wrap || s.WrapS || s.CSQTT {
		return p, errors.New("Эта ссылка VK TURN Proxy не содержит поддерживаемый профиль SRTP")
	}
	p.Host, p.Port, err = importPeer(s.Peer)
	if err != nil {
		return p, err
	}
	// Check every field before constructing wg-quick; embedded newlines must
	// never inject another section or option into the generated configuration.
	for _, field := range []string{s.Private, s.Public, s.PSK, s.Address, s.Allowed, s.DNS} {
		if controls(field) {
			return p, invalidProfile()
		}
	}
	allowed := s.Allowed
	if allowed == "" {
		allowed = "0.0.0.0/0, ::/0"
	}
	dns := s.DNS
	if dns == "" {
		dns = "1.1.1.1"
	}
	lines := []string{"[Interface]", "PrivateKey = " + s.Private, "Address = " + s.Address, "DNS = " + dns,
		"MTU = 1280", "", "[Peer]", "PublicKey = " + s.Public}
	if s.PSK != "" {
		lines = append(lines, "PresharedKey = "+s.PSK)
	}
	lines = append(lines, "AllowedIPs = "+allowed, "PersistentKeepalive = 25")
	p.WGQuickConfig = strings.Join(lines, "\n") + "\n"
	p.Name, p.Workers, p.UseUDP, p.UseDION = s.Name, s.Workers, s.UDP, s.UseDION
	p.importCalls(s.Calls)
	return p, nil
}

func importPeer(value string) (string, int, error) {
	host, port, err := net.SplitHostPort(value)
	if err != nil {
		return "", 0, invalidProfile()
	}
	number, err := strconv.Atoi(port)
	if err != nil {
		return "", 0, invalidProfile()
	}
	return host, number, nil
}

func (p *profile) importCalls(value string) {
	if value == "dion:auto" {
		p.UseDION = true
		return
	}
	p.Hashes = strings.FieldsFunc(value, func(r rune) bool { return r == ',' || r == ' ' || r == '\t' || r == '\n' || r == '\r' })
}
