package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func csqttDeployTestRequest() deployRequest {
	r := deployRequest{DeployKind: "csqtt", Action: "install", Host: "example.org", Password: "ssh-password", DeployScript: "installer.sh", ServerBinary: "server", CSQTTTunnelPassword: "tunnel-secret", CSQTTWebUser: "admin", CSQTTWebPassword: "web-secret", DNS1: "1.1.1.1", DNS2: "8.8.8.8"}
	r.normalize()
	return r
}

func TestCSQTTDeployRejectsInvalidSettings(t *testing.T) {
	r := csqttDeployTestRequest()
	if err := r.validate(); err != nil {
		t.Fatal(err)
	}
	for name, change := range map[string]func(*deployRequest){
		"same ports":         func(r *deployRequest) { r.WGPort = r.DTLSPort },
		"ssh collision":      func(r *deployRequest) { r.DTLSPort = r.Port },
		"no web password":    func(r *deployRequest) { r.CSQTTWebPassword = "" },
		"protocol delimiter": func(r *deployRequest) { r.CSQTTTunnelPassword = "foo|bar" },
		"newline":            func(r *deployRequest) { r.CSQTTWebUser = "user\nOTHER=1" },
		"bad DNS":            func(r *deployRequest) { r.DNS1 = "1.1.1.999" },
		"IPv6 DNS":           func(r *deployRequest) { r.DNS2 = "::1" },
	} {
		t.Run(name, func(t *testing.T) {
			copy := r
			change(&copy)
			if err := copy.validate(); err == nil {
				t.Fatal("accepted invalid settings")
			}
		})
	}
}

func TestCSQTTDeployTransfersSecretsAsJSON(t *testing.T) {
	r := csqttDeployTestRequest()
	r.CSQTTWebPassword = `a"'$(touch /tmp/unwanted)&=`
	payload, err := csqttDeployConfig(r)
	if err != nil {
		t.Fatal(err)
	}
	var fields map[string]any
	if err := json.Unmarshal(payload, &fields); err != nil {
		t.Fatal(err)
	}
	if fields["web_password"] != r.CSQTTWebPassword || fields["dns"] != "1.1.1.1,8.8.8.8" {
		t.Fatal("config escaped incorrectly")
	}
	command := r.remoteCommand()
	for _, secret := range []string{r.CSQTTWebPassword, r.CSQTTTunnelPassword, r.Password} {
		if strings.Contains(command, secret) {
			t.Fatal("secret appeared in deploy command")
		}
	}
	r.Action = "update_preserve"
	if !strings.Contains(r.remoteCommand(), "CSQTT_PRESERVE_CONFIG=1") {
		t.Fatal("update did not request preservation")
	}
	r.Action = "uninstall"
	if !strings.HasSuffix(r.remoteCommand(), " uninstall") {
		t.Fatal("uninstall invokes wrong action")
	}
}

func TestCSQTTDeployChecksPackagedAssets(t *testing.T) {
	root := filepath.Join("..", "..", "..", "TurnBridge", "DeployAssets")
	for _, arch := range []string{"amd64", "arm64"} {
		path := filepath.Join(root, "csqtt-linux-"+arch)
		if _, err := verifyCSQTTServerAsset(path); err != nil {
			t.Fatalf("%s: %v", arch, err)
		}
	}
	data, err := os.ReadFile(filepath.Join(root, "csqtt-linux-amd64"))
	if err != nil {
		t.Fatal(err)
	}
	data[len(data)-1] ^= 1
	path := filepath.Join(t.TempDir(), "tampered")
	if err := os.WriteFile(path, data, 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := verifyCSQTTServerAsset(path); err == nil {
		t.Fatal("tampered asset accepted")
	}
}

func TestCSQTTDeployStatusRequiresCompatibleRunningServer(t *testing.T) {
	valid := "CSQTT_STATUS|installed=1|running=1|compatible=1|version=2.5.0|peer_port=46100|web_port=46102|dns1=1.1.1.1|dns2=8.8.8.8"
	s := parseCSQTTStatus(valid)
	if !s.ReadyToConnect || s.ServerVersion != "2.5.0" || s.DTLSPort != 46100 || s.WGPort != 46102 || s.DNS2 != "8.8.8.8" {
		t.Fatalf("incorrect status: %+v", s)
	}
	for _, bad := range []string{strings.Replace(valid, "version=2.5.0", "version=2.1.9", 1), strings.Replace(valid, "running=1", "running=0", 1), strings.Replace(valid, "compatible=1", "compatible=0", 1), strings.Replace(valid, "peer_port=46100", "peer_port=0", 1), "connection failed"} {
		if parseCSQTTStatus(bad).ReadyToConnect {
			t.Fatal("unready server accepted")
		}
	}
}
