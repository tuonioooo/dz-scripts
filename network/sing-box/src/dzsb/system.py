"""Systemd integration, process identity and listener verification."""

import re
import socket
import time
from pathlib import Path

from dzsb import common, config, context, storage


def ctl(*args, **k):
    return common.run("systemctl", *args, **k)


def active():
    return ctl("is-active", "--quiet", context.paths.unit.name, check=False).returncode == 0


def running_owned():
    if not active():
        return 0
    return int(ctl("show", "-p", "MainPID", "--value", context.paths.unit.name).stdout.strip())


def conflicts():
    result = common.run("pgrep", "-x", "sing-box", check=False)
    common.req(result.returncode in (0, 1), "无法可靠检测其他 sing-box 实例。")
    own = running_owned()
    common.req(
        all(int(p) == own for p in result.stdout.split()), "检测到其他 sing-box 实例，拒绝接管。"
    )
    entries = (
        ctl("list-units", "--type=service", "--state=active,activating", "--no-legend", "--plain")
        .stdout.lower()
        .splitlines()
    )
    common.req(
        not any(
            re.search(
                r"\b(?:sing-box|singbox|xray|v2ray|mihomo|clash|tailscale|zerotier|warp-svc|wg-quick|openvpn)",
                x.split()[0],
            )
            for x in entries
            if x.split() and x.split()[0] != context.paths.unit.name
        ),
        "存在其他代理/VPN 服务，拒绝自动共存。",
    )


def socket_free(p):
    with socket.socket() as so:
        try:
            # Match the Linux TCP listener after a server-initiated close.
            # SO_REUSEADDR tolerates TIME_WAIT without sharing an active listener.
            so.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            so.bind(("127.0.0.1", p))
        except OSError:
            raise ValueError(f"127.0.0.1:{p} 无法绑定，请检查占用或修改本地端口。") from None


def restart_verify(action="restart"):
    ctl(action, context.paths.unit.name)
    p = storage.readstate()["port"]
    for _ in range(20):
        if active():
            try:
                with socket.create_connection(("127.0.0.1", p), timeout=0.3):
                    pass
                pid = running_owned()
                listeners = common.run("ss", "-Hlnpt", f"sport = :{p}").stdout
                if (
                    pid
                    and f"pid={pid}," in listeners
                    and Path(f"/proc/{pid}/exe").samefile(context.paths.root / "core")
                ):
                    return
            except OSError:
                pass
        time.sleep(0.2)
    raise ValueError("服务未就绪：检查本地端口、服务状态或 TUN 权限。")


def owned_service():
    storage.owned()
    path = ctl("show", "-p", "FragmentPath", "--value", context.paths.unit.name).stdout.strip()
    drop = ctl("show", "-p", "DropInPaths", "--value", context.paths.unit.name).stdout.strip()
    common.req(path == str(context.paths.unit) and not drop, "服务单元路径/覆盖异常；拒绝接管。")


def service(action):
    owned_service()
    storage.no_pending()
    s = storage.readstate()
    if action == "stop":
        if active():
            ctl("stop", context.paths.unit.name)
        if s["mode"] != "local":
            storage.select(s["fallback"])
            (context.paths.root / "confirmed").unlink(missing_ok=True)
        return
    if action == "disable":
        ctl("disable", context.paths.unit.name)
        return
    config.local_required(s)
    common.req(s["selected"], "先添加节点。")
    conflicts()
    if action == "enable":
        ctl("enable", context.paths.unit.name)
        return
    common.req(action in ("start", "restart"), "无效服务动作。")
    if not active():
        socket_free(s["port"])
    restart_verify(action)


def instance():
    return [storage.boot(), storage.current(), running_owned()]
