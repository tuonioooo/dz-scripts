"""Configuration rendering, validation and private staging."""

import copy
import hashlib
import ipaddress
import re
import secrets

from dzsb import common, context, storage


def empty():
    return dict(nodes={}, selected=None, port=10808, mode="local")


def label(s):
    common.req(
        isinstance(s, str) and re.fullmatch(r"[\w-]{1,20}", s),
        "节点别名限 1–20 个字母、汉字、数字、下划线或短横线。",
    )
    return s


def port(s):
    common.req(
        re.fullmatch(r"[0-9]{1,5}", str(s)) and 1024 <= int(s) <= 65535,
        "Mixed 端口范围是 1024–65535。",
    )
    return int(s)


def cidrs(s):
    a = s.split(",")
    common.req(0 < len(a) <= 16, "请输入 1–16 个 CIDR。")
    try:
        v = [ipaddress.ip_network(x.strip(), strict=True) for x in a]
    except ValueError:
        raise ValueError("CIDR 无效或没有按网段对齐。") from None
    common.req(
        all("/" in x and n.prefixlen >= (8 if n.version == 4 else 16) for x, n in zip(a, v)),
        "分流请使用明确的 CIDR，不能覆盖默认路由。",
    )
    return [str(n) for n in v]


def localize(s):
    t = {k: copy.deepcopy(s[k]) for k in ("nodes", "selected", "port")}
    t["mode"] = "local"
    return t


def render(s, *, docker=False):
    common.req(not docker or s["mode"] == "local", "Docker 模式不支持 TUN。")
    address = "0.0.0.0" if docker else "127.0.0.1"
    ib = [dict(type="mixed", tag="local", listen=address, listen_port=port(s["port"]))]
    route = {}
    out = copy.deepcopy(s["nodes"][s["selected"]]) if s["selected"] else None
    if s["mode"] != "local":
        common.req(out is not None, "TUN 需要已选节点。")
        old = out["server"]
        if out.get("tls", {}).get("enabled") and not out["tls"].get("server_name"):
            out["tls"]["server_name"] = old
        if out.get("transport", {}).get("type") == "ws" and "Host" not in out["transport"].get(
            "headers", {}
        ):
            out["transport"].setdefault("headers", {})["Host"] = old
        out["server"] = s["lit"]
        tun = dict(
            type="tun",
            tag="captured",
            interface_name="dzsb0",
            address=["198.18.75.1/30", "fd57:7a9e:1133::1/126"],
            auto_route=True,
            auto_redirect=False,
            dns_mode="disabled",
            strict_route=False,
            route_exclude_address=s["exclude"],
            iproute2_table_index=21322,
            iproute2_rule_index=18220,
        )
        if s["mode"] == "split":
            tun["route_address"] = s["include"]
        ib.append(tun)
        route["auto_detect_interface"] = True
    if out:
        route["final"] = "proxy"
    else:
        route["rules"] = [{"action": "reject"}]
    conf = dict(log={"disabled": True}, inbounds=ib, outbounds=[out] if out else [], route=route)
    if out and not is_ip(out["server"]):
        conf["dns"] = {"servers": [{"type": "local", "tag": "host-dns"}]}
        route["default_domain_resolver"] = "host-dns"
    return conf


def is_ip(x):
    try:
        ipaddress.ip_address(x)
        return True
    except ValueError:
        return False


def checkcfg(p, bin=None):
    common.run(bin or context.paths.root / "core", "check", "-c", p)


def stage(s, bin=None, *, root=None):
    g = "g-" + secrets.token_hex(8)
    p = (root or context.paths.root) / g
    p.mkdir(mode=0o700)
    try:
        storage.put(p / "state", storage.js(s))
        storage.put(p / "config.json", storage.js(render(s)))
        checkcfg(p / "config.json", bin)
        storage.put(
            p / "seal",
            hashlib.sha256(
                (p / "state").read_bytes() + (p / "config.json").read_bytes()
            ).hexdigest(),
        )
    except BaseException:
        for q in ("seal", "state", "config.json"):
            (p / q).unlink(missing_ok=True)
        p.rmdir()
        raise
    return g


def effective(s):
    return s if s["mode"] == "local" or s.get("boot") == storage.boot() else localize(s)


def fixed_network(s):
    return s["mode"] == "local" or s.get("boot") != storage.boot()


def local_required(s):
    common.req(fixed_network(s), "请先切回本地模式，再改节点/端口、重启或升级。")
