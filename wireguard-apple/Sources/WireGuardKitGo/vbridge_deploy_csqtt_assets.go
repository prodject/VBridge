package main

import (
	"crypto/sha256"
	"debug/elf"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"os"
	"strings"
)

// Release v2.5.0, verified against the APK's server provenance manifest.
var csqttServerAssets = map[elf.Machine]struct {
	size int64
	hash string
}{
	elf.EM_X86_64:  {10999960, "e6f5b785feda10991060f6ac024a8faf5e740b168a991ab2a0e065505b215e8c"},
	elf.EM_AARCH64: {9304696, "d8930e19d628dec7715def67c6cc7a9a2d66120bbb7559b2db403763fa6fc73e"},
}

func verifyCSQTTServerAsset(path string) (string, error) {
	binary, err := elf.Open(path)
	if err != nil {
		return "", fmt.Errorf("invalid CSQTT server ELF: %w", err)
	}
	asset, ok := csqttServerAssets[binary.Machine]
	valid := ok && binary.Class == elf.ELFCLASS64 && binary.Data == elf.ELFDATA2LSB
	binary.Close()
	if !valid {
		return "", fmt.Errorf("unsupported CSQTT server architecture")
	}
	file, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer file.Close()
	hash := sha256.New()
	size, err := io.Copy(hash, file)
	if err != nil {
		return "", err
	}
	actual := hex.EncodeToString(hash.Sum(nil))
	if size != asset.size || actual != asset.hash {
		return "", fmt.Errorf("CSQTT 2.5.0 server checksum mismatch")
	}
	return actual, nil
}

func validateCSQTTDeploySettings(r deployRequest) error {
	if r.DTLSPort == r.WGPort || r.DTLSPort == r.Port || r.WGPort == r.Port {
		return fmt.Errorf("CSQTT peer, web and SSH ports must differ")
	}
	for key, value := range map[string]string{"tunnel password": r.CSQTTTunnelPassword, "web login": r.CSQTTWebUser, "web password": r.CSQTTWebPassword} {
		if strings.TrimSpace(value) == "" || strings.ContainsAny(value, "\x00\n\r|") {
			return fmt.Errorf("invalid CSQTT %s", key)
		}
	}
	if r.DNS1 == "" {
		return fmt.Errorf("CSQTT primary DNS is required")
	}
	for _, value := range []string{r.DNS1, r.DNS2} {
		if value != "" {
			ip := net.ParseIP(value)
			if ip == nil || ip.To4() == nil {
				return fmt.Errorf("CSQTT DNS must be an IPv4 address")
			}
		}
	}
	return nil
}

func csqttDeployConfig(r deployRequest) ([]byte, error) {
	return json.Marshal(struct {
		MainPassword string `json:"main_password"`
		WebUser      string `json:"web_user"`
		WebPassword  string `json:"web_password"`
		DNS          string `json:"dns"`
		PeerPort     int    `json:"peer_port"`
		WebPort      int    `json:"web_port"`
		SSHPort      int    `json:"ssh_port"`
	}{r.CSQTTTunnelPassword, r.CSQTTWebUser, r.CSQTTWebPassword, deployDNSValue(r.DNS1, r.DNS2), r.DTLSPort, r.WGPort, r.Port})
}
