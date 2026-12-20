"""Read-only VPS discovery, invoked over authenticated SSH by the Go bridge."""
import json
import os
import re
import subprocess


def run(args):
    return subprocess.run(args, capture_output=True, text=True, timeout=15, check=True).stdout


def valid_port(value):
    try:
        value = int(value)
        return value if 1 <= value <= 65535 else 0
    except (TypeError, ValueError):
        return 0


def listen_port(value):
    match = re.search(r"(?:^|\s)-listen(?:=|\s+)(?:\"([^\"]+)\"|'([^']+)'|(\S+))", value)
    if not match:
        return 0
    address = next(part for part in match.groups() if part is not None)
    return valid_port(address.rsplit(":", 1)[-1])


def service_port(service, pattern, tcp=False):
    if not tcp:
        try:
            value = run(["systemctl", "show", service, "--property=ExecStart", "--value"])
            port = listen_port(value)
            if port:
                return port
        except Exception:
            pass
        try:
            with open("/etc/systemd/system/" + service + ".service", encoding="utf-8") as file:
                port = listen_port(file.read())
                if port:
                    return port
        except OSError:
            pass
    try:
        output = run(["ss", "-Hltnp" if tcp else "-Hlunp"])
        for line in output.splitlines():
            if re.search(pattern, line):
                fields = line.split()
                for index in (3, 4):
                    if len(fields) > index:
                        port = valid_port(fields[index].rsplit(":", 1)[-1])
                        if port:
                            return port
    except Exception:
        pass
    return 0


def discover():
    result = {"srtp": {}, "csqtt": {}}
    srtp = result["srtp"]
    tool = "/usr/local/sbin/vbridge-srtp-client"
    if not os.access(tool, os.X_OK):
        srtp["error"] = "SRTP client management is not installed"
    else:
        try:
            port = service_port("vbridge-srtp", r"vbridge-srtp")
            if not port:
                raise ValueError("port")
            response = json.loads(run([tool, "list"]))
            if response.get("ok") is not True or not isinstance(response.get("clients"), list):
                raise ValueError("clients")
            srtp.update(peerPort=port, clients=response["clients"])
        except Exception:
            srtp["error"] = "Unable to read SRTP clients or determine the server port"
    csqtt = result["csqtt"]
    try:
        with open("/opt/vbridge-csqtt/config/deploy.json", encoding="utf-8") as file:
            config = json.load(file)
        peer = valid_port(config.get("peer_port")) or service_port("vbridge-csqtt", r"vbridge-csqtt|csqtt")
        web = valid_port(config.get("web_port")) or service_port("vbridge-csqtt", r"vbridge-csqtt|csqtt", tcp=True)
        if not peer or not web or not config.get("web_password"):
            raise ValueError("incomplete")
        csqtt.update(peerPort=peer, webPort=web, webUser=config.get("web_user") or "admin", webPassword=config["web_password"])
    except FileNotFoundError:
        csqtt["error"] = "CSQTT deployment configuration was not found"
    except Exception:
        csqtt["error"] = "Unable to read CSQTT deployment configuration or ports"
    return result


if __name__ == "__main__":
    print(json.dumps(discover(), ensure_ascii=False))
