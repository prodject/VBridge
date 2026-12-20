package main

import (
	"context"
	"crypto/sha256"
	_ "embed"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net"
	"strings"
	"time"

	"github.com/amnezia-vpn/amneziawg-apple/pkg/csqtt25"
	"golang.org/x/crypto/ssh"
)

//go:embed vbridge_server_catalog_probe.py
var serverCatalogProbe string

type catalogClient struct {
	ID       string `json:"id"`
	Name     string `json:"name"`
	Provider string `json:"provider"`
	Peer     string `json:"peer"`
	Link     string `json:"link"`
	Enabled  bool   `json:"enabled"`
}

type catalogProtocol struct {
	Provider string          `json:"provider"`
	Clients  []catalogClient `json:"clients"`
	Error    string          `json:"error,omitempty"`
}

type serverCatalog struct {
	Protocols []catalogProtocol `json:"protocols"`
}

type catalogProbeProtocol struct {
	PeerPort    int               `json:"peerPort"`
	WebPort     int               `json:"webPort"`
	WebUser     string            `json:"webUser"`
	WebPassword string            `json:"webPassword"`
	Clients     []srtpAdminClient `json:"clients"`
	Error       string            `json:"error"`
}

type catalogProbe struct {
	SRTP  catalogProbeProtocol `json:"srtp"`
	CSQTT catalogProbeProtocol `json:"csqtt"`
}

// This action is read-only. Credentials, keys and raw remote output never enter
// diagnostics; protocol failures remain separate so callers can retain old rows.
func collectServerCatalog(client *ssh.Client, req srtpAdminRequest) srtpAdminResponse {
	command := "printf '%s' " + shellQuoteDeploy(base64.StdEncoding.EncodeToString([]byte(serverCatalogProbe))) + " | base64 -d | python3"
	stdout, _, err := runSSHCommandSeparated(client, rootDeployCommand(command, req.Password), 55*time.Second)
	if err != nil {
		return srtpAdminResponse{Message: "Unable to read server catalog over SSH; Python 3 and administrator access are required"}
	}
	var probe catalogProbe
	if len(stdout) > 4*1024*1024 || json.Unmarshal([]byte(stdout), &probe) != nil {
		return srtpAdminResponse{Message: "Server returned an invalid catalog response"}
	}
	result := serverCatalog{Protocols: []catalogProtocol{{Provider: "srtp", Clients: []catalogClient{}}, {Provider: "csqtt", Clients: []catalogClient{}}}}
	srtp, csqtt := &result.Protocols[0], &result.Protocols[1]
	srtp.Error = probe.SRTP.Error
	if srtp.Error == "" {
		srtp.Clients, err = catalogSRTPClients(req.Host, probe.SRTP.PeerPort, probe.SRTP.Clients)
		if err != nil {
			srtp.Error = err.Error()
			srtp.Clients = []catalogClient{}
		}
	}
	csqtt.Error = probe.CSQTT.Error
	if csqtt.Error == "" {
		if !catalogPort(probe.CSQTT.WebPort) || !catalogPort(probe.CSQTT.PeerPort) || probe.CSQTT.WebPassword == "" {
			csqtt.Error = "Incomplete CSQTT server settings"
		} else {
			api, closeAPI := newCSQTTAdminAPI(client, req.Host, probe.CSQTT.WebPort)
			defer closeAPI()
			ctx, cancel := context.WithTimeout(context.Background(), 55*time.Second)
			defer cancel()
			csqtt.Clients, err = api.catalogClients(ctx, probe.CSQTT, req.Host)
			if err != nil {
				csqtt.Error = "Unable to load CSQTT clients; check server configuration, panel access and CSQTT 2.5 compatibility"
				csqtt.Clients = []catalogClient{}
			}
		}
	}
	return srtpAdminResponse{OK: true, Message: "Server catalog loaded", Catalog: &result}
}

func catalogPort(port int) bool { return port > 0 && port <= 65535 }

func catalogSRTPClients(host string, port int, rows []srtpAdminClient) ([]catalogClient, error) {
	if !catalogPort(port) {
		return nil, fmt.Errorf("Unable to determine SRTP server port")
	}
	result := make([]catalogClient, 0, len(rows))
	seen := map[string]bool{}
	for _, row := range rows {
		if row.Config == "" {
			return nil, fmt.Errorf("SRTP client has no configuration")
		}
		name := row.Label
		if name == "" {
			name = row.Address
		}
		peer := net.JoinHostPort(host, fmt.Sprint(port))
		payload := map[string]any{"mode": "srtp", "name": name, "turn": "dion:auto", "useDION": true, "peer": peer, "listen": "127.0.0.1:9000", "n": 30, "udp": true, "wg": row.Config}
		raw, err := json.Marshal(payload)
		if err != nil {
			return nil, fmt.Errorf("Unable to encode SRTP client")
		}
		link := "vbridge://" + base64.StdEncoding.EncodeToString(raw)
		id := "srtp:" + row.PublicKey
		if row.PublicKey == "" {
			id = catalogFallbackID("srtp", link)
		}
		if seen[id] {
			return nil, fmt.Errorf("Duplicate SRTP client identity")
		}
		seen[id] = true
		result = append(result, catalogClient{ID: id, Name: name, Provider: "srtp", Peer: peer, Link: link, Enabled: true})
	}
	return result, nil
}

func (a *csqttAdminAPI) catalogClients(ctx context.Context, config catalogProbeProtocol, host string) ([]catalogClient, error) {
	logout, err := a.authenticate(ctx, config.WebUser, config.WebPassword)
	if err != nil {
		return nil, err
	}
	defer logout()
	rows, err := a.list(ctx)
	if err != nil {
		return nil, err
	}
	return catalogCSQTTClients(host, config.PeerPort, rows)
}

func catalogCSQTTClients(host string, port int, rows []csqttAPIClient) ([]catalogClient, error) {
	if !catalogPort(port) {
		return nil, fmt.Errorf("Unable to determine CSQTT server port")
	}
	result := make([]catalogClient, 0, len(rows))
	seen := map[string]bool{}
	for _, row := range rows {
		decoded, err := csqtt25.DecodeLink(row.Link)
		if err != nil || (row.Password != "" && decoded.Password != row.Password) {
			return nil, fmt.Errorf("Unsupported CSQTT client link")
		}
		// The panel is reached over loopback. The server config's actual peer
		// port and the administrator's public host override stale exports.
		decoded.Host, decoded.Port = host, port
		link, err := csqtt25.EncodeLink(decoded)
		if err != nil {
			return nil, fmt.Errorf("Unable to encode CSQTT client")
		}
		id := "csqtt:" + row.IP + ":" + row.Name
		if row.IP == "" || row.Name == "" {
			id = catalogFallbackID("csqtt", link)
		}
		if seen[id] {
			return nil, fmt.Errorf("Duplicate CSQTT client identity")
		}
		seen[id] = true
		enabled := row.Active && (row.Expires == 0 || row.Expires > time.Now().Unix())
		result = append(result, catalogClient{ID: id, Name: row.Name, Provider: "csqtt", Peer: net.JoinHostPort(host, fmt.Sprint(port)), Link: link, Enabled: enabled})
	}
	return result, nil
}

func catalogFallbackID(provider, link string) string {
	sum := sha256.Sum256([]byte(link))
	return fmt.Sprintf("%s:%x", provider, sum[:6])
}

func validCatalogHost(host string) bool {
	return host != "" && !strings.ContainsAny(host, "/\\\x00\r\n\t ") && !strings.HasPrefix(host, "-")
}
