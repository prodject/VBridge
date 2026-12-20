package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"context"
	"crypto/tls"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"net/http/cookiejar"
	"net/url"
	"strings"
	"time"
	"unicode"

	"golang.org/x/crypto/ssh"
)

type csqttAdminRequest struct {
	Action         string `json:"action"`
	Host           string `json:"host"`
	User           string `json:"user"`
	Password       string `json:"password"`
	Port           int    `json:"port"`
	WebPort        int    `json:"webPort"`
	WebUser        string `json:"webUser"`
	WebPassword    string `json:"webPassword"`
	ClientPassword string `json:"clientPassword,omitempty"`
	NewPassword    string `json:"newPassword,omitempty"`
	Label          string `json:"label,omitempty"`
	VKHash         string `json:"vkHash,omitempty"`
	UseVKToken     bool   `json:"useVKToken"`
	PeerPort       int    `json:"peerPort,omitempty"`
	LocalPort      int    `json:"localPort"`
	Workers        int    `json:"workers"`
	Days           int    `json:"days"`
}

//export VBridgeWGCSQTTAdmin
func VBridgeWGCSQTTAdmin(configJSON *C.char) *C.char {
	if configJSON == nil {
		return csqttAdminError(fmt.Errorf("empty CSQTT admin config"))
	}
	var req csqttAdminRequest
	if err := json.Unmarshal([]byte(C.GoString(configJSON)), &req); err != nil {
		return csqttAdminError(fmt.Errorf("invalid CSQTT admin JSON"))
	}
	return serverAdminCString(runCSQTTAdmin(req))
}

func csqttAdminError(err error) *C.char {
	return serverAdminCString(serverAdminResponse{OK: false, Status: "error", Message: err.Error()})
}

func (r *csqttAdminRequest) normalize() {
	r.Action = strings.ToLower(strings.TrimSpace(r.Action))
	r.Host = strings.TrimSpace(r.Host)
	r.User = strings.TrimSpace(r.User)
	if r.User == "" {
		r.User = "root"
	}
	r.WebUser = strings.TrimSpace(r.WebUser)
	if r.WebUser == "" {
		r.WebUser = "admin"
	}
	if r.Port == 0 {
		r.Port = 22
	}
	if r.WebPort == 0 {
		r.WebPort = 46002
	}
	r.Label = strings.TrimSpace(r.Label)
	r.VKHash = strings.TrimSpace(r.VKHash)
}

func (r csqttAdminRequest) validate() error {
	if r.Host == "" || r.Password == "" || r.WebPassword == "" {
		return fmt.Errorf("SSH host/password and CSQTT web credentials are required")
	}
	if r.Port < 1 || r.Port > 65535 || r.WebPort < 1 || r.WebPort > 65535 {
		return fmt.Errorf("invalid SSH or web port")
	}
	switch r.Action {
	case "list":
		return nil
	case "create", "update":
		if _, err := normalizeCSQTTHashes(r.VKHash); err != nil {
			return err
		}
		if r.Days < 0 || r.Days > 3650 {
			return fmt.Errorf("days must be 0..3650")
		}
		if r.Workers != 0 && (r.Workers < 3 || r.Workers > 100) {
			return fmt.Errorf("workers must be 0 (server default) or 3..100")
		}
		if r.PeerPort < 0 || r.PeerPort > 65535 || r.LocalPort < 0 || r.LocalPort > 65535 {
			return fmt.Errorf("invalid peer or local port")
		}
		if r.UseVKToken && r.VKHash != "" {
			return fmt.Errorf("choose VK hashes or VK token")
		}
		if r.NewPassword != "" && (len(r.NewPassword) > 128 || strings.ContainsAny(r.NewPassword, "|\x00\n\r")) {
			return fmt.Errorf("invalid client password")
		}
	case "extend":
		if r.Days < 1 || r.Days > 3650 {
			return fmt.Errorf("extension days must be 1..3650")
		}
	case "delete", "unbind", "activate", "deactivate", "reset-traffic":
	default:
		return fmt.Errorf("unsupported CSQTT admin action")
	}
	if r.Action != "create" && r.ClientPassword == "" {
		return fmt.Errorf("client password is required")
	}
	return nil
}

func runCSQTTAdmin(req csqttAdminRequest) serverAdminResponse {
	req.normalize()
	if err := req.validate(); err != nil {
		return serverAdminResponse{OK: false, Status: "error", Message: err.Error()}
	}
	sshClient, err := dialDeploySSH(deployRequest{Host: req.Host, User: req.User, Password: req.Password, Port: req.Port})
	if err != nil {
		return serverAdminResponse{OK: false, Status: "error", Message: "SSH connect failed: " + err.Error()}
	}
	defer sshClient.Close()
	api, closeAPI := newCSQTTAdminAPI(sshClient, req.Host, req.WebPort)
	defer closeAPI()
	ctx, cancel := context.WithTimeout(context.Background(), 70*time.Second)
	defer cancel()
	return api.execute(ctx, req)
}

func newCSQTTAdminAPI(sshClient *ssh.Client, host string, webPort int) (*csqttAdminAPI, func()) {
	// Every HTTP connection terminates on the VPS loopback interface through
	// authenticated SSH. Self-signed HTTPS is expected; redirects are refused.
	transport := &http.Transport{
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			return sshClient.DialContext(ctx, "tcp", net.JoinHostPort("127.0.0.1", fmt.Sprint(webPort)))
		},
		TLSClientConfig:       &tls.Config{InsecureSkipVerify: true}, // TLS inside the SSH tunnel
		TLSHandshakeTimeout:   10 * time.Second,
		ResponseHeaderTimeout: 20 * time.Second,
	}

	jar, _ := cookiejar.New(nil)
	client := &http.Client{Transport: transport, Jar: jar, Timeout: 25 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	api := &csqttAdminAPI{client: client, baseURL: "https://" + net.JoinHostPort("127.0.0.1", fmt.Sprint(webPort)), host: net.JoinHostPort(host, fmt.Sprint(webPort))}
	return api, transport.CloseIdleConnections
}

func csqttLoginValue(value string) string {
	data := []byte(value)
	for i := range data {
		data[i] += 47
	}
	return "c1:" + base64.StdEncoding.EncodeToString(data)
}

func normalizeCSQTTHashes(raw string) (string, error) {
	if strings.TrimSpace(raw) == "" {
		return "", nil
	}
	if len(raw) > 4096 {
		return "", fmt.Errorf("VK calls are too long")
	}
	parts := strings.Split(raw, ",")
	if len(parts) > 6 {
		return "", fmt.Errorf("provide 1 to 6 VK calls")
	}
	var result []string
	for _, part := range parts {
		hash := strings.TrimSpace(part)
		if strings.Contains(hash, "://") {
			u, err := url.Parse(hash)
			if err != nil || (strings.ToLower(u.Hostname()) != "vk.com" && strings.ToLower(u.Hostname()) != "vk.ru") || !strings.HasPrefix(u.Path, "/call/join/") {
				return "", fmt.Errorf("invalid VK call URL")
			}
			hash = strings.TrimSuffix(strings.TrimPrefix(u.Path, "/call/join/"), "/")
		}
		if len(hash) < 16 || strings.ContainsAny(hash, "|/?#&") || strings.ContainsFunc(hash, unicode.IsSpace) {
			return "", fmt.Errorf("provide valid VK call hashes (at least 16 characters)")
		}
		result = append(result, hash)
	}
	value := strings.Join(result, ",")
	if len(value) > 1024 {
		return "", fmt.Errorf("VK hashes are too long")
	}
	return value, nil
}
