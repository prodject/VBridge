// SPDX-License-Identifier: GPL-3.0-only
package mobile

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"net"
	"net/url"
	"strconv"
	"strings"
	"unicode"
)

type profile struct {
	UseUDP        *bool    `json:"useUDP,omitempty"`
	Mode          string   `json:"mode,omitempty"`
	WGQuickConfig string   `json:"wgQuickConfig,omitempty"`
	Name          string   `json:"name"`
	Host          string   `json:"host"`
	Port          int      `json:"port"`
	Password      string   `json:"password"`
	Hashes        []string `json:"hashes"`
	Token         string   `json:"token,omitempty"`
	Workers       int      `json:"workers"`
	Cookie        string   `json:"cookie,omitempty"`
	UseDION       bool     `json:"useDION,omitempty"`
}

// ImportProfile accepts SRTP vkturnproxy/vbridge links, encrypted CSQTT
// links or a Connector JSON export. It never includes the original secret-bearing text in an error.
func ImportProfile(raw string) (string, error) {
	if len(raw) > 65536 {
		return "", errors.New("Конфигурация слишком большая")
	}
	raw = strings.TrimSpace(raw)
	var p profile
	if strings.HasPrefix(strings.ToLower(raw), "vkturnproxy://") || strings.HasPrefix(strings.ToLower(raw), "vbridge://") {
		var err error
		p, err = importSRTPLink(raw)
		if err != nil {
			return "", err
		}
	} else if strings.HasPrefix(strings.ToLower(raw), "csqtt://") {
		body, name, _ := strings.Cut(raw[8:], "#")
		body, err := url.PathUnescape(body)
		if err != nil {
			return "", invalidProfile()
		}
		body = strings.Join(strings.Fields(body), "")
		var blob []byte
		for _, encoding := range []*base64.Encoding{base64.RawURLEncoding, base64.URLEncoding, base64.RawStdEncoding, base64.StdEncoding} {
			blob, err = encoding.DecodeString(body)
			if err == nil {
				break
			}
		}
		if err != nil || len(blob) < 28 {
			return "", invalidProfile()
		}
		key := sha256.Sum256([]byte("csqtt-chiper-key"))
		block, _ := aes.NewCipher(key[:])
		gcm, _ := cipher.NewGCM(block)
		plain, err := gcm.Open(nil, blob[:12], blob[12:], nil)
		if err != nil || !strings.HasPrefix(string(plain), "connect?") {
			return "", invalidProfile()
		}
		fields := map[string]string{}
		for _, item := range strings.Split(string(plain)[8:], "&") {
			k, v, ok := strings.Cut(item, "=")
			if !ok {
				return "", invalidProfile()
			}
			if _, exists := fields[k]; exists {
				return "", invalidProfile()
			}
			decoded, e := url.PathUnescape(v)
			if e != nil {
				return "", invalidProfile()
			}
			fields[k] = decoded
		}
		if fields["v"] != "2" {
			return "", invalidProfile()
		}
		p.Host = fields["host"]
		p.Port, err = strconv.Atoi(fields["peer"])
		if err != nil {
			return "", invalidProfile()
		}
		p.Password = fields["password"]
		p.Token = fields["token"]
		if fields["hashes"] != "" {
			p.Hashes = strings.Split(fields["hashes"], "+")
		}
		p.Name, _ = url.PathUnescape(name)
	} else {
		if err := json.Unmarshal([]byte(raw), &p); err != nil {
			return "", invalidProfile()
		}
		var apple struct {
			Mode    string `json:"transportMode"`
			Peer    string `json:"peerAddr"`
			Workers int    `json:"nValue"`
			Link    string `json:"vkLink"`
		}
		_ = json.Unmarshal([]byte(raw), &apple)
		if p.Mode == "" && apple.Mode == "srtp" {
			p.Mode = "srtp"
			if p.Host == "" {
				host, port, err := net.SplitHostPort(apple.Peer)
				if err != nil {
					return "", invalidProfile()
				}
				p.Host = host
				p.Port, _ = strconv.Atoi(port)
			}
			if p.Workers == 0 {
				p.Workers = apple.Workers
			}
			if apple.Link == "dion:auto" {
				p.UseDION = true
				apple.Link = ""
			}
			if len(p.Hashes) == 0 && apple.Link != "" {
				p.Hashes = strings.FieldsFunc(apple.Link, func(r rune) bool { return r == ',' || unicode.IsSpace(r) })
			}
		}
	}
	if err := p.validate(); err != nil {
		return "", err
	}
	p.Cookie = "" // Accounts are device-local and never imported/exported.
	data, _ := json.Marshal(p)
	return string(data), nil
}

func invalidProfile() error {
	return errors.New("Не удалось прочитать клиент. Нужна ссылка SRTP (vkturnproxy://, vbridge://), CSQTT или JSON Connector")
}
func (p *profile) validate() error {
	if p.Mode == "" {
		p.Mode = "csqtt"
	}
	if p.Mode != "csqtt" && p.Mode != "srtp" {
		return errors.New("Поддерживаются CSQTT и SRTP")
	}
	if p.Mode == "srtp" {
		if _, err := parseWireGuard(p.WGQuickConfig); err != nil {
			return err
		}
	}

	p.Host = strings.Trim(strings.TrimSpace(p.Host), "[]")
	if len(p.Host) == 0 || len(p.Host) > 253 || p.Port < 1 || p.Port > 65535 {
		return errors.New("Проверьте адрес и порт сервера")
	}
	if net.ParseIP(p.Host) == nil {
		for _, part := range strings.Split(strings.TrimSuffix(p.Host, "."), ".") {
			if len(part) == 0 || len(part) > 63 || part[0] == '-' || part[len(part)-1] == '-' {
				return errors.New("Некорректный адрес сервера")
			}
			for _, c := range part {
				if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-') {
					return errors.New("Некорректный адрес сервера")
				}
			}
		}
	}
	p.Password = strings.TrimSpace(p.Password)
	if p.Mode != "srtp" && (len(p.Password) == 0 || len(p.Password) > 128 || strings.Contains(p.Password, "|") || controls(p.Password)) {
		return errors.New("Некорректный пароль CSQTT")
	}
	if len(p.Hashes) > 6 || len(p.Token) > 4096 || controls(p.Token) || strings.ContainsAny(p.Token, " \t\r\n") || (p.Token != "" && len(p.Hashes) > 0) {
		return invalidProfile()
	}
	seen := map[string]bool{}
	for i, h := range p.Hashes {
		if strings.HasPrefix(h, "https://") {
			u, e := url.Parse(h)
			if e != nil || (u.Host != "vk.ru" && u.Host != "vk.com" && u.Host != "m.vk.ru" && u.Host != "m.vk.com") || !strings.HasPrefix(u.Path, "/call/join/") {
				return errors.New("Нужна ссылка на звонок VK")
			}
			h = strings.TrimPrefix(u.Path, "/call/join/")
		}
		if len(h) < 16 || len(h) > 1024 || controls(h) || strings.ContainsAny(h, " \t\r\n|/?#&,+") || seen[h] {
			return errors.New("Некорректная ссылка на звонок VK")
		}
		seen[h] = true
		p.Hashes[i] = h
	}
	p.Name = strings.TrimSpace(strings.Map(func(r rune) rune {
		if unicode.IsControl(r) {
			return -1
		}
		return r
	}, p.Name))
	if p.Name == "" {
		p.Name = "Мой клиент"
	}
	if len([]rune(p.Name)) > 64 {
		p.Name = string([]rune(p.Name)[:64])
	}
	if p.Workers == 0 {
		p.Workers = 20
	}
	minimum := 3
	if p.Mode == "srtp" {
		minimum = 1
	}
	if p.Workers < minimum || p.Workers > 100 {
		if minimum == 1 {
			return errors.New("Количество потоков: от 1 до 100")
		}
		return errors.New("Количество потоков: от 3 до 100")
	}
	return nil
}
func controls(s string) bool {
	for _, r := range s {
		if unicode.IsControl(r) {
			return true
		}
	}
	return false
}
