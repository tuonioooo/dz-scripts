"""Destructive only on a disposable GitHub-hosted runner with an unused network name."""

import base64
import json
import os
import pty
import select
import subprocess
import sys
import time
import uuid
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "dz-singbox.sh"
HOME = Path("/opt/dz-sb-docker")
NETWORK = "1panel-network"
PY311 = "python:3.11.12-slim-bookworm"
PY312 = "python:3.12.10-slim-bookworm"


def output(*args):
    return subprocess.check_output(args, text=True).strip()


def interact(command, steps):
    master, slave = pty.openpty()
    proc = subprocess.Popen(command, stdin=slave, stdout=slave, stderr=slave, start_new_session=True)
    os.close(slave)
    pending = b""
    try:
        for prompt, value in steps:
            end = time.monotonic() + 90
            while prompt.encode() not in pending:
                if time.monotonic() > end:
                    raise TimeoutError(prompt)
                if select.select([master], [], [], 1)[0]:
                    pending += os.read(master, 4096)
            pending = pending.split(prompt.encode(), 1)[1]
            os.write(master, (value + "\n").encode())
        assert proc.wait(timeout=30) == 0
    except BaseException:
        tail = pending.decode(errors="replace")
        for _, value in steps:
            if "://" in value:
                tail = tail.replace(value, "***")
        print("Failed at", prompt, tail[-1500:])
        proc.kill()
        proc.wait()
        raise
    finally:
        os.close(master)


def test_proxy(image, port, host="dz-singbox"):
    client = """
import http.client, socket, struct, sys
port = int(sys.argv[1])
http = http.client.HTTPConnection(sys.argv[2], port, timeout=8)
http.request("GET", "http://dz-origin:8000/result")
assert http.getresponse().read() == b"via-test-node"
sock = socket.create_connection((sys.argv[2], port), timeout=8)
reader = sock.makefile("rb")
sock.sendall(bytes([5, 1, 0]))
assert reader.read(2) == bytes([5, 0])
sock.sendall(bytes([5,1,0,3,9]) + b"dz-origin" + struct.pack("!H", 8000))
assert reader.read(2) == bytes([5, 0])
sock.sendall(b"GET /result HTTP/1.0\\r\\nHost: dz-origin\\r\\n\\r\\n")
assert reader.read().endswith(b"via-test-node")
"""
    output("docker", "run", "--rm", "--network", NETWORK, image, "python", "-c", client, str(port), host)
    print(f"HTTP + SOCKS5 verified at {host}:{port}")


if __name__ == "__main__":
    if os.getenv("RUNNER_ENVIRONMENT") != "github-hosted" or HOME.exists():
        sys.exit("Requires a fresh GitHub-hosted Linux runner")
    ident = str(uuid.uuid4())
    link = f"vless://{ident}@dz-upstream:2443?type=tcp#first"
    # Hide the host interpreter only for the manager process and its children.
    without_python = [
        "sudo", "unshare", "--mount", "--propagation", "private", "sh", "-ec",
        'mount --bind /dev/null "$(realpath /usr/bin/python3)"\n'
        'test ! -x /usr/bin/python3\nexec "$@"', "runner"
    ]
    manager = [*without_python, str(HOME / "manager")]
    menu = "请选择："
    choose = "请选择 [1]："
    paste = "节点分享链接（隐藏）："
    entry = [*without_python, "bash", str(SCRIPT)]
    SCRIPT.chmod(0o600)
    for tag in (PY311, PY312):
        subprocess.run(["docker", "pull", tag], check=True)
    assert subprocess.run(entry + ["--docker", "--check"]).returncode != 0
    output("docker", "network", "create", NETWORK)
    output("docker", "network", "create", "--internal", "origin-only")
    output("docker", "run", "-d", "--name", "dz-origin", "--network", "origin-only", PY311,
           "sh", "-c", "cd /tmp && printf via-test-node > result && exec python -m http.server")
    cert = Path.cwd() / "upstream.crt"
    key = Path.cwd() / "upstream.key"
    output("openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
           "-subj", "/CN=dz-upstream", "-addext", "subjectAltName=DNS:dz-upstream",
           "-keyout", str(key), "-out", str(cert))
    vmess = dict(type="vmess", listen="0.0.0.0", listen_port=2444, users=[dict(uuid=ident)],
                 transport=dict(type="ws", path="/" + ident + "-ws"),
                 tls=dict(enabled=True, certificate_path="/test.crt", key_path="/test.key"))
    server = dict(inbounds=[dict(type="vless", listen="0.0.0.0", listen_port=2443,
                                 users=[dict(uuid=ident)]), vmess], outbounds=[dict(type="direct")],
                  dns={"servers": [{"type": "local", "tag": "docker"}]},
                  route={"default_domain_resolver": "docker"})
    path = Path.cwd() / "upstream.json"
    path.write_text(json.dumps(server))
    recommended = "请选择 [2]："
    interact(entry, [(recommended, "99"), (recommended, ""), (recommended, "0"),
                     (recommended, "2"), (recommended, ""), ("输入 INSTALL", "INSTALL"),
                     ("Mixed 端口", "10808"), (choose, "0"), ("Mixed 端口 [10808]", ""),
                     (choose, ""), (paste, "0"), (choose, ""), (paste, link),
                     (choose, ""), (menu, "0")])
    info = json.loads(output("docker", "inspect", "dz-singbox"))[0]
    assert not info["HostConfig"]["PortBindings"]
    assert list(info["NetworkSettings"]["Networks"]) == [NETWORK]
    assert PY312 in output(*manager, "--status")
    output("docker", "run", "-d", "--name", "dz-upstream", "--network", NETWORK,
           "-v", f"{path}:/server.json:ro", "-v", f"{cert}:/test.crt:ro",
           "-v", f"{key}:/test.key:ro", info["Image"], "run", "-c", "/server.json")
    output("docker", "network", "connect", "origin-only", "dz-upstream")
    test_proxy(PY311, 10808)
    interact(manager + ["--image"], [(recommended, "1")])
    assert PY311 in output(*manager, "--status")
    node = dict(v="2", ps="VMess-TLS", add="dz-upstream", port="2444", id=ident,
                aid="0", net="ws", path=ident + "-ws", tls="tls", sni="dz-upstream",
                fp="chrome", alpn="http/1.1", insecure="0")
    encoded = "vmess://" + base64.b64encode(json.dumps(node).encode()).decode()
    interact(manager, [(menu, "2"), (choose, ""), (paste, "vmess://!"), (choose, "3"),
                       (choose, ""), (paste, encoded), (choose, "2"), ("节点别名", "second"),
                       (choose, ""), (menu, "3"), (menu, "2"), (menu, "1"),
                       ("输入 APPLY", "APPLY"), (menu, "0")])
    assert "second" in output(*manager, "--status")
    # Only this ephemeral client trusts the test CA. Use the exact generated config.
    cfg = HOME / "current/config.json"
    generated = json.loads(output("sudo", "cat", str(cfg)))
    assert generated["outbounds"][0]["transport"]["path"] == "/" + ident + "-ws"
    print("VMess WebSocket path normalized and verified in the generated configuration")
    output("docker", "run", "-d", "--name", "dz-vmess", "--network", NETWORK,
           "-v", f"{cfg}:/client.json:ro", "-v", f"{cert}:/test.crt:ro",
           "-e", "SSL_CERT_FILE=/test.crt", info["Image"], "run", "-c", "/client.json")
    test_proxy(PY311, 10808, "dz-vmess")
    interact(manager, [(menu, "3"), (menu, "1"), (menu, "1"), ("输入 APPLY", "APPLY"), (menu, "0")])
    interact(manager, [(menu, "4"), ("Mixed 端口", "18080"), ("输入 APPLY", "APPLY"), (menu, "0")])
    assert "18080" in output(*manager, "--status")
    output("sudo", "mv", str(HOME / "current"), str(HOME / "previous"))
    assert subprocess.run(manager + ["--status"]).returncode != 0
    output(*manager, "--recover")
    output(*manager, "--stop")
    assert "exited" in output(*manager, "--status")
    output(*manager, "--start")
    output(*manager, "--restart")
    test_proxy(PY312, 18080)
    output("sudo", "touch", str(HOME / "unmanaged"))
    interact(manager, [(menu, "9"), ("输入 UNINSTALL", "UNINSTALL"), (menu, "0")])
    assert "running" in output(*manager, "--status")
    output("sudo", "unlink", str(HOME / "unmanaged"))
    interact(manager, [(menu, "9"), ("输入 UNINSTALL", "UNINSTALL")])
    output("docker", "network", "inspect", NETWORK)
    assert not HOME.exists()
    assert not output("docker", "ps", "-aq", "--filter", "name=^/dz-singbox$")
    print("Docker deployment, image selection, lifecycle and cleanup verified")
