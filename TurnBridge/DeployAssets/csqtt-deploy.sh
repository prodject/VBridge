#!/bin/bash
# VBridge installer for the pinned CSQTT 2.5.0 Linux server.
set -Eeuo pipefail
umask 077
WORK_DIR=/opt/vbridge-csqtt
UNIT=/etc/systemd/system/vbridge-csqtt.service
SYSCTL=/etc/sysctl.d/90-vbridge-csqtt.conf
UPLOAD=/tmp/csqtt
CONFIG_UPLOAD=/tmp/vbridge-csqtt-config.json
LOG_FILE=/var/log/csqtt-install.log
SNAPSHOT=
CUTOVER=0
STOPPED=0
ACTION=${1:-install}
fail() { echo "error: $*" >&2; exit 1; }

rollback() {
    local rc=$?
    trap - EXIT
    rm -f "$UPLOAD" "$CONFIG_UPLOAD"
    if [ "$rc" != 0 ] && [ "$CUTOVER" = 1 ]; then
        systemctl stop vbridge-csqtt 2>/dev/null || true
        if [ -x "$WORK_DIR/network.sh" ]; then "$WORK_DIR/network.sh" down || true; fi
        rm -rf "$WORK_DIR"
        if [ -n "$SNAPSHOT" ]; then
            cp -a "$SNAPSHOT/server" "$WORK_DIR"
            cp -a "$SNAPSHOT/service" "$UNIT"
            systemctl daemon-reload
            systemctl start vbridge-csqtt || true
            echo "Previous CSQTT installation restored; snapshot: $SNAPSHOT"
        else
            systemctl disable vbridge-csqtt 2>/dev/null || true
            rm -f "$UNIT" "$SYSCTL"
            systemctl daemon-reload
        fi
    fi
    if [ "$rc" != 0 ] && [ "$CUTOVER" = 0 ] && [ "$STOPPED" = 1 ]; then
        systemctl start vbridge-csqtt || true
    fi
    exit "$rc"
}

write_network_helper() {
    cat > "$WORK_DIR/network.sh" <<'NETWORK'
#!/bin/bash
set -euo pipefail
read -r peer web < <(python3 - <<'PY'
import json
with open('/opt/vbridge-csqtt/config/deploy.json') as f: c=json.load(f)
print(int(c['peer_port']),int(c['web_port']))
PY
)
rule() {
    local table=$1 chain=$2; shift 2
    if [ "${1:-}" = -- ]; then shift; fi
    if [ "$ACTION" = up ]; then
        iptables -w 5 -t "$table" -C "$chain" "$@" 2>/dev/null || iptables -w 5 -t "$table" -I "$chain" "$@"
    else
        while iptables -w 5 -t "$table" -C "$chain" "$@" 2>/dev/null; do iptables -w 5 -t "$table" -D "$chain" "$@"; done
    fi
}
ACTION=${1:?up or down required}
case "$ACTION" in up|down) ;; *) exit 2;; esac
rule filter INPUT -- -p udp --dport "$peer" -m comment --comment VBRIDGE_CSQTT -j ACCEPT
rule filter INPUT -- -p tcp --dport "$web" -m comment --comment VBRIDGE_CSQTT -j ACCEPT
rule filter FORWARD -- -i csqtt1 -s 10.66.67.0/24 -m comment --comment VBRIDGE_CSQTT -j ACCEPT
rule filter FORWARD -- -o csqtt1 -d 10.66.67.0/24 -m conntrack --ctstate ESTABLISHED,RELATED -m comment --comment VBRIDGE_CSQTT -j ACCEPT
rule nat POSTROUTING -- -s 10.66.67.0/24 ! -o csqtt1 -m comment --comment VBRIDGE_CSQTT -j MASQUERADE
rule mangle FORWARD -- -s 10.66.67.0/24 -p tcp --tcp-flags SYN,RST SYN -m comment --comment VBRIDGE_CSQTT -j TCPMSS --clamp-mss-to-pmtu
rule mangle FORWARD -- -d 10.66.67.0/24 -p tcp --tcp-flags SYN,RST SYN -m comment --comment VBRIDGE_CSQTT -j TCPMSS --clamp-mss-to-pmtu
NETWORK
    chmod 700 "$WORK_DIR/network.sh"
}

install_server() {
    # Verify all uploaded inputs before stopping an existing installation.
    command -v systemctl >/dev/null || fail 'systemd is required'
    command -v apt-get >/dev/null || fail 'Debian or Ubuntu with apt-get is required'
    case "${CSQTT_BINARY_SHA256:-}" in
        e6f5b785feda10991060f6ac024a8faf5e740b168a991ab2a0e065505b215e8c|d8930e19d628dec7715def67c6cc7a9a2d66120bbb7559b2db403763fa6fc73e) ;;
        *) fail 'Unknown CSQTT 2.5 binary checksum';;
    esac
    [ -s "$UPLOAD" ] && [ -s "$CONFIG_UPLOAD" ] || fail 'Missing uploaded server or configuration'
    printf '%s  %s\n' "$CSQTT_BINARY_SHA256" "$UPLOAD" | sha256sum -c - >/dev/null || fail 'Server checksum mismatch'
    chmod 700 "$UPLOAD"
    [ "$("$UPLOAD" --version)" = 'csqtt 2.5.0' ] || fail 'Server version or architecture is incompatible'
    export DEBIAN_FRONTEND=noninteractive
    apt-get update
    apt-get install -y --no-install-recommends python3 iptables iproute2 ca-certificates curl
    python3 - "$CONFIG_UPLOAD" <<'PY'
import json,sys,ipaddress
c=json.load(open(sys.argv[1]))
for k in ('peer_port','web_port','ssh_port'):
    if type(c.get(k)) is not int or not 1<=c[k]<=65535: raise SystemExit('error: invalid '+k)
if len({c[k] for k in ('peer_port','web_port','ssh_port')})!=3: raise SystemExit('error: ports must differ')
for k in ('main_password','web_user','web_password'):
    if not c.get(k) or any(x in c[k] for x in ('\x00','\n','\r','|')): raise SystemExit('error: invalid '+k)
for v in c['dns'].split(','): ipaddress.IPv4Address(v)
PY
    if [ -d "$WORK_DIR" ]; then
        [ "${CSQTT_PRESERVE_CONFIG:-0}" = 1 ] || fail 'Server already exists; use Update With Preserve or Reinstall'
        [ -f "$WORK_DIR/version" ] && grep -Fqx '2.5.0' "$WORK_DIR/version" || fail 'Update requires a VBridge CSQTT 2.5 installation; use Reinstall'
        [ -f "$UNIT" ] && [ -f "$WORK_DIR/config/deploy.json" ] || fail 'Existing deployment is incomplete'
        systemctl stop vbridge-csqtt
        STOPPED=1
        SNAPSHOT=$(mktemp -d /var/backups/vbridge-csqtt.XXXXXXXX)
        # SQLite and its WAL are copied only after the writer is stopped.
        cp -a "$WORK_DIR" "$SNAPSHOT/server"
        cp -a "$UNIT" "$SNAPSHOT/service"
    elif [ "${CSQTT_PRESERVE_CONFIG:-0}" = 1 ]; then
        fail 'No CSQTT 2.5 installation to update'
    fi
    CUTOVER=1
    mkdir -p "$WORK_DIR/config"
    chmod 700 "$WORK_DIR" "$WORK_DIR/config"
    if [ -z "$SNAPSHOT" ]; then
        cp "$CONFIG_UPLOAD" "$WORK_DIR/config/deploy.json"
        python3 - "$WORK_DIR/config" <<'PY'
import json,sys,pathlib
root=pathlib.Path(sys.argv[1]);c=json.loads((root/'deploy.json').read_text())
# The server consumes and deletes this file after seeding the database.
(root/'deploy-overrides.json').write_text(json.dumps({'main_password':c['main_password']}))
values={'CSQTT_WEB_USER':c['web_user'],'CSQTT_WEB_PASS':c['web_password'],'CSQTT_SECURE_COOKIE':'true','CSQTT_DNS':c['dns']}
(root/'csqtt.env').write_text(''.join(k+'='+json.dumps(v,ensure_ascii=False)+'\n' for k,v in values.items()))
PY
    fi
    install -m 755 "$UPLOAD" "$WORK_DIR/csqtt"
    printf '2.5.0\n' > "$WORK_DIR/version"
    write_network_helper
    read -r peer web < <(python3 - "$WORK_DIR/config/deploy.json" <<'PY'
import json,sys
c=json.load(open(sys.argv[1]));print(c['peer_port'],c['web_port'])
PY
)
    cat > "$UNIT" <<UNITFILE
[Unit]
Description=VBridge CSQTT 2.5
After=network-online.target
Wants=network-online.target
[Service]
Type=simple
UMask=0077
EnvironmentFile=$WORK_DIR/config/csqtt.env
WorkingDirectory=$WORK_DIR/config
ExecStartPre=$WORK_DIR/network.sh up
ExecStart=$WORK_DIR/csqtt --listen 0.0.0.0:$peer --web-port $web --config-dir $WORK_DIR/config
ExecStopPost=$WORK_DIR/network.sh down
Restart=on-failure
RestartSec=3
TimeoutStopSec=15
[Install]
WantedBy=multi-user.target
UNITFILE
    printf 'net.ipv4.ip_forward=1\n' > "$SYSCTL"
    sysctl -w net.ipv4.ip_forward=1 >/dev/null
    systemctl daemon-reload
    systemctl enable vbridge-csqtt
    systemctl restart vbridge-csqtt
    local stable=0
    for _ in {1..30}; do
        if systemctl is-active --quiet vbridge-csqtt &&
            ss -H -lun "sport = :$peer" | grep -q . &&
            curl --fail --silent --insecure --max-time 2 "https://127.0.0.1:$web/" >/dev/null; then
            stable=$((stable+1))
            if [ "$stable" -ge 5 ]; then
                CUTOVER=0
                STOPPED=0
                echo 'CSQTT 2.5.0 ready'
                [ -z "$SNAPSHOT" ] || echo "Previous installation backed up: $SNAPSHOT"
                return
            fi
        else
            stable=0
        fi
        sleep 1
    done
    journalctl -u vbridge-csqtt --no-pager -n 40 || true
    fail 'CSQTT startup health check failed'
}

uninstall_server() {
    if [ -f "$UNIT" ]; then
        systemctl stop vbridge-csqtt
        systemctl disable vbridge-csqtt
    fi
    if [ -x "$WORK_DIR/network.sh" ]; then "$WORK_DIR/network.sh" down; fi
    # Remove the old VBridge-owned Docker runtime when Reinstall is requested.
    if [ -f "$WORK_DIR/docker-compose.yml" ]; then
        if docker compose version >/dev/null 2>&1; then
            docker compose -f "$WORK_DIR/docker-compose.yml" down --remove-orphans
        else
            docker-compose -f "$WORK_DIR/docker-compose.yml" down --remove-orphans
        fi
    fi
    rm -rf "$WORK_DIR"
    rm -f "$UNIT" "$SYSCTL"
    systemctl daemon-reload
    echo 'CSQTT uninstalled'
}

main() {
    [ "$(id -u)" = 0 ] || fail 'root is required'
    mkdir -p /var/backups
    touch "$LOG_FILE"
    exec > >(tee -a "$LOG_FILE") 2>&1
    trap rollback EXIT
    case "$ACTION" in
        install) install_server;;
        uninstall) uninstall_server;;
        *) fail 'Unsupported action';;
    esac
}
main "$@"
