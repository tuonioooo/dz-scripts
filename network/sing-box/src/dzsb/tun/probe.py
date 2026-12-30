"""Network preflight, SSH sessions and kernel route verification."""

import ipaddress
import json
import os
import socket
import time
from pathlib import Path

from dzsb import common, config, system


def tun_targets(s):
    nets = (
        config.cidrs(",".join(s["include"]))
        if s["mode"] == "split"
        else ["192.0.2.0/24", "2001:db8::/32"]
    )
    excludes = list(map(ipaddress.ip_network, s["exclude"]))
    ans = []
    for item in nets:
        net = ipaddress.ip_network(item)
        size = net.num_addresses
        # Only ask the kernel to look up a route; no packet goes to the probe address.
        choices = [
            net.network_address + min(i, size - 1) for i in (1, 17, size // 2, max(0, size - 2), 0)
        ]
        addr = next(
            (p for p in choices if not any(p.version == e.version and p in e for e in excludes)),
            None,
        )
        common.req(addr is not None, "找不到未被排除的路由验证地址，拒绝试用。")
        probe = str(addr)
        r = common.run("ip", "-j", "-" + str(addr.version), "route", "get", probe, check=False)
        reachable = r.returncode == 0 and bool(json.loads(r.stdout)[0].get("dev"))
        if not reachable:
            common.req(
                s["mode"] == "global" and r.returncode != 0 and "unreachable" in r.stderr.lower(),
                "无法确认切换前基础路由。",
            )
        ans.append(dict(ip=probe, required=reachable))
    common.req(any(x["required"] for x in ans), "没有可验证的出站地址族。")
    return ans


def wait_tun_path(s):
    """The Mixed listener can accept connections before the kernel installs TUN routes."""
    deadline = time.monotonic() + 4
    while True:
        try:
            verify_tun_path(s)
            return
        except ValueError:
            if time.monotonic() >= deadline or not system.active():
                raise
            time.sleep(0.2)


def verify_tun_path(s):
    r = common.run("ip", "-j", "-d", "link", "show", "dev", "dzsb0")
    links = json.loads(r.stdout)
    common.req(
        len(links) == 1
        and links[0].get("ifname") == "dzsb0"
        and "UP" in links[0].get("flags", [])
        and links[0].get("linkinfo", {}).get("info_kind") == "tun",
        "TUN 接口未正确建立。",
    )
    count = 0
    for p in s["probes"]:
        addr = ipaddress.ip_address(p["ip"])
        rr = common.run("ip", "-j", "-" + str(addr.version), "route", "get", str(addr), check=False)
        if rr.returncode != 0 and not p["required"] and "unreachable" in rr.stderr.lower():
            continue
        common.req(rr.returncode == 0 and bool(rr.stdout.strip()), "TUN 目的路由不可达。")
        routes = json.loads(rr.stdout)
        common.req(
            len(routes) == 1 and routes[0].get("dev") == "dzsb0",
            "目的路由未经过 dzsb0，拒绝保留 TUN。",
        )
        count += 1
    common.req(count > 0, "未能验证任何 TUN 路由。")


def ssh_end(x):
    host, pt = x.rsplit(":", 1)
    host = host.strip("[]")
    addr = ipaddress.ip_address(host)
    if isinstance(addr, ipaddress.IPv6Address) and addr.ipv4_mapped:
        addr = addr.ipv4_mapped
    return str(addr), int(pt)


def ssh_session():
    # SSH_CONNECTION alone can be stale; match it to established kernel sockets.
    try:
        a, b, c, d = os.environ.get("SSH_CONNECTION", "").split()
        peer = (str(ipaddress.ip_address(a)), int(b))
        local = (str(ipaddress.ip_address(c)), int(d))
        common.req(1 <= peer[1] <= 65535 and 1 <= local[1] <= 65535, "SSH 元信息异常。")
        matches = []
        for line in common.run("ss", "-Hnt", "state", "established").stdout.splitlines():
            w = line.split()
            if len(w) < 4:
                continue
            l = ssh_end(w[-2])
            r = ssh_end(w[-1])
            if l == local:
                matches.append(list(r))
        if list(peer) in matches:
            return dict(peer=peer[0], port=peer[1], host=local[0], ssh=local[1], existing=matches)
    except (ValueError, OSError):
        pass
    return None


def ipj(f, *args):
    return json.loads(common.run("ip", "-j", "-" + f, *args).stdout)


def tun_probe(node):
    sess = ssh_session()
    common.req(
        sess, "未验证当前 SSH TCP 连接；保留 SSH_CONNECTION，且从有备用控制台的 SSH 会话操作。"
    )
    common.req(Path("/dev/net/tun").is_char_device(), "无 /dev/net/tun。")
    system.conflicts()
    links = json.loads(common.run("ip", "-j", "-d", "link", "show").stdout)
    forbidden = {
        "tun",
        "wireguard",
        "vrf",
        "veth",
        "bridge",
        "vxlan",
        "gre",
        "ipip",
        "sit",
        "xfrm",
        "macvlan",
        "ipvlan",
    }
    common.req(
        not any(
            x.get("ifname") == "dzsb0" or x.get("linkinfo", {}).get("info_kind") in forbidden
            for x in links
        ),
        "现有 TUN/VPN/容器网络或桥接拓扑，不自动切换。",
    )
    # This manager supports a simple single-host network, not a router or a VM host.
    for path in ("/proc/sys/net/ipv4/ip_forward", "/proc/sys/net/ipv6/conf/all/forwarding"):
        common.req(
            not Path(path).exists() or Path(path).read_text().strip() == "0",
            "检测到转发/网关用途，不启用 TUN。",
        )
    reserved = [
        "0.0.0.0/8",
        "10.0.0.0/8",
        "100.64.0.0/10",
        "127.0.0.0/8",
        "169.254.0.0/16",
        "172.16.0.0/12",
        "192.168.0.0/16",
        "224.0.0.0/4",
        "240.0.0.0/4",
        "::/128",
        "::1/128",
        "fc00::/7",
        "fe80::/10",
        "ff00::/8",
    ]
    reserved += [str(ipaddress.ip_network(x[0])) for x in sess["existing"]]
    lots = [ipaddress.ip_network("198.18.75.0/30"), ipaddress.ip_network("fd57:7a9e:1133::/126")]
    # Refuse custom policies, active routing-table collisions and overlapping local links.
    for fam in ("4", "6"):
        rules = ipj(fam, "rule", "show")
        common.req(
            all(
                str(x.get("table")) in ("main", "local", "default", "253", "254", "255")
                and int(x.get("priority", -1)) in (0, 32766, 32767)
                and x.get("src", "all") == "all"
                for x in rules
            ),
            "已有自定义策略路由，不启用 TUN。",
        )
        routes = ipj(fam, "route", "show", "table", "all")
        for r in routes:
            common.req(
                str(r.get("table", "main")) in ("main", "default", "local", "253", "254", "255"),
                "已有非标准路由表，不启用 TUN。",
            )
            dest = r.get("dst", "default")
            if dest == "default":
                continue
            try:
                n = ipaddress.ip_network(dest, strict=False)
            except ValueError:
                raise ValueError("无法识别已有系统路由。") from None
            common.req(
                not any(n.version == q.version and n.overlaps(q) for q in lots),
                "TUN 地址与已有网段重叠。",
            )
            reserved.append(str(n))
    dns = [
        x.split()[1]
        for x in Path("/etc/resolv.conf").read_text().splitlines()
        if len(x.split()) >= 2 and x.split()[0] == "nameserver"
    ]
    # systemd-resolved's stub does not identify the real upstreams: don't promise DNS-direct unless known.
    if any(ipaddress.ip_address(x.split("%")[0]).is_loopback for x in dns):
        rr = common.run("resolvectl", "dns").stdout
        extra = [
            w
            for line in rr.splitlines()
            for w in line.partition(": ")[2].split()
            if config.is_ip(w.split("%")[0])
        ]
        common.req(extra, "无法识别本机 DNS 上游；拒绝 TUN。")
        dns += extra
    common.req(dns, "无可验证的 DNS 上游。")
    reserved += [str(ipaddress.ip_network(x.split("%")[0])) for x in dns]
    try:
        ips = list(
            dict.fromkeys(
                x[4][0].split("%")[0]
                for x in socket.getaddrinfo(
                    node["server"], node["server_port"], type=socket.SOCK_STREAM
                )
            )
        )
    except OSError:
        raise ValueError("无法在切换前解析节点。") from None
    common.req(bool(ips), "无法解析节点。")
    viable = []
    for addr in ips:
        x = common.run("ip", "-j", "route", "get", addr, check=False)
        if x.returncode == 0 and json.loads(x.stdout)[0].get("dev") not in ("lo", "dzsb0", None):
            viable.append(addr)
    common.req(viable, "节点没有可验证的外发路由。")
    reserved += [str(ipaddress.ip_network(x)) for x in ips]
    dev = ipj(str(ipaddress.ip_address(sess["peer"]).version), "route", "get", sess["peer"])[0].get(
        "dev"
    )
    common.req(dev and dev not in ("lo", "dzsb0"), "管理连接不是可保护的直连路由。")
    # Also exempt remote IPs currently connected to other services; new Internet-facing
    # inbound clients cannot be predicted. Operator must not use this mode on a public server.
    for line in common.run("ss", "-Hnt", "state", "established").stdout.splitlines():
        w = line.split()
        if len(w) >= 4:
            try:
                reserved.append(str(ipaddress.ip_network(ssh_end(w[-1])[0])))
            except ValueError:
                raise ValueError("无法保护已有连接，拒绝 TUN。") from None
    return sess, dev, viable[0], sorted(set(reserved))


def check_split(include, excluded):
    for dest in include:
        n = ipaddress.ip_network(dest)
        common.req(
            not any(
                n.version == x.version and n.subnet_of(x)
                for x in map(ipaddress.ip_network, excluded)
            ),
            "分流清单中的网段完全在直连保护范围内。",
        )
