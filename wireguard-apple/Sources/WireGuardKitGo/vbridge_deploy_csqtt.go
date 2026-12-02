package main

import (
	"strings"
	"time"

	"golang.org/x/crypto/ssh"
)

func exportCSQTTLogsCommand() string {
	return `systemctl status vbridge-csqtt --no-pager -n 40 2>&1 || true
journalctl -u vbridge-csqtt --no-pager -b -n 400 2>&1 || true
if [ -f /var/log/csqtt-install.log ]; then tail -n 200 /var/log/csqtt-install.log; fi
ss -lunpt 2>&1 | grep -E '(csqtt|vbridge)' || true`
}

func csqttStatusCommand() string {
	return `root=/opt/vbridge-csqtt
installed=0; running=0; compatible=0; version=unknown; peer=46000; web=46002; dns1=; dns2=
if [ -x "$root/csqtt" ]; then
    installed=1
    version=$(timeout 3 "$root/csqtt" --version 2>/dev/null | awk '{print $NF}')
fi
if [ -f "$root/config/deploy.json" ] && command -v python3 >/dev/null 2>&1; then
    values=$(python3 - "$root/config/deploy.json" <<'PY'
import json,sys,ipaddress
c=json.load(open(sys.argv[1]))
p,w=int(c['peer_port']),int(c['web_port'])
if not (1<=p<=65535 and 1<=w<=65535): raise SystemExit(1)
dns=[str(ipaddress.IPv4Address(x)) for x in c['dns'].split(',')]
print(p,w,*dns)
PY
)
    read -r peer web dns1 dns2 <<VALUES
$values
VALUES
fi
if [ "$version" = 2.5.0 ] && [ -f "$root/version" ] && grep -Fqx 2.5.0 "$root/version"; then compatible=1; fi
if systemctl is-active --quiet vbridge-csqtt 2>/dev/null && curl --fail --silent --insecure --max-time 2 "https://127.0.0.1:$web/" >/dev/null; then running=1; fi
printf 'CSQTT_STATUS|installed=%s|running=%s|compatible=%s|version=%s|peer_port=%s|web_port=%s|dns1=%s|dns2=%s\n' "$installed" "$running" "$compatible" "$version" "$peer" "$web" "$dns1" "$dns2"`
}

func checkCSQTTStatus(client *ssh.Client, password string) (deployStatusChecks, string) {
	text, err := runSSHCommand(client, rootDeployCommand(csqttStatusCommand(), password), 20*time.Second)
	if err != nil {
		return deployStatusChecks{ServerConnected: true}, text + "\nstatus check failed: " + err.Error()
	}
	return parseCSQTTStatus(text), text
}

func parseCSQTTStatus(text string) deployStatusChecks {
	checks := deployStatusChecks{ServerConnected: true}
	var running, compatible bool
	for _, line := range strings.Split(text, "\n") {
		if !strings.HasPrefix(line, "CSQTT_STATUS|") {
			continue
		}
		for _, field := range strings.Split(strings.TrimPrefix(line, "CSQTT_STATUS|"), "|") {
			key, value, ok := strings.Cut(field, "=")
			if !ok {
				continue
			}
			switch key {
			case "installed":
				checks.WDTTInstalled = value == "1"
			case "running":
				running = value == "1"
			case "compatible":
				compatible = value == "1"
			case "version":
				checks.ServerVersion = value
			case "peer_port":
				checks.DTLSPort = parseDeployPort(value)
			case "web_port":
				checks.WGPort = parseDeployPort(value)
			case "dns1":
				checks.DNS1 = value
			case "dns2":
				checks.DNS2 = value
			}
		}
	}
	if checks.WDTTInstalled {
		checks.DetectedDeployKind = "csqtt"
	}
	checks.ReadyToConnect = checks.WDTTInstalled && running && compatible && checks.ServerVersion == "2.5.0" && checks.DTLSPort > 0 && checks.WGPort > 0
	return checks
}
