"""Proxy checks and health record scoped to the running generation."""

import json
import re
import time
from urllib.parse import urlsplit

from dzsb import common, context, storage, system


def request_test(portnum, url, scheme):
    try:
        u = urlsplit(url)
        common.req(
            u.scheme == "https"
            and u.hostname
            and not u.username
            and not u.password
            and not u.query
            and not u.fragment
            and not any(ord(c) <= 32 for c in url)
            and u.port != 0,
            "无效地址",
        )
    except ValueError:
        raise ValueError("仅接受不含凭据、查询参数和片段的 HTTPS 地址。") from None
    start = time.monotonic()
    r = common.run(
        "curl",
        "--disable",
        "--silent",
        "--fail",
        "--max-time",
        "12",
        "--noproxy",
        "",
        "--proxy",
        f"{scheme}://127.0.0.1:{portnum}",
        "--proto",
        "=https",
        "-o",
        "/dev/null",
        "-w",
        "%{http_code}",
        "--",
        url,
        check=False,
    )
    ms = int(1000 * (time.monotonic() - start))
    code = r.stdout.strip()
    if r.returncode or not re.fullmatch("[23][0-9]{2}", code):
        reason = {
            5: "代理地址解析失败",
            6: "域名解析失败",
            7: "连接失败，请检查监听端口",
            22: "目标站 HTTP 错误",
            28: "请求超时",
            35: "TLS 握手失败",
            60: "证书校验失败，请检查时钟和 CA",
            97: "代理握手失败",
        }.get(r.returncode, "请检查节点和目标站")
        return False, f"{reason} (curl {r.returncode})"
    return True, f"HTTP {code} · {ms} ms"


def proxy_test(url="https://example.com/", scheme="socks5h"):
    system.owned_service()
    key = system.instance()
    s = storage.readstate()
    common.req(key[2] and s["selected"], "请先启动代理服务。")
    print(f"经 {scheme} 代理发起 HTTPS 请求…", flush=True)
    ok, result = request_test(s["port"], url, scheme)
    with storage.lock():
        common.req(system.instance() == key, "测试期间配置或进程已变化，请重试。")
        storage.put(
            context.paths.root / "health",
            storage.js(dict(key=key, ok=ok, result=result, scheme=scheme, when=int(time.time()))),
        )
    common.req(ok, "代理请求未通过，" + result)
    common.note("ok", "代理请求成功，" + result)
    return key


def last_test():
    try:
        if (context.paths.root / "health").exists():
            h = json.loads(storage.safeget(context.paths.root / "health"))
            if h["key"] == system.instance() and h["key"][2]:
                return (
                    time.strftime("%m-%d %H:%M", time.localtime(h["when"]))
                    + " "
                    + h["scheme"]
                    + " "
                    + h["result"],
                    "ok" if h["ok"] else "bad",
                )
    except (OSError, ValueError, KeyError, TypeError, OverflowError):
        pass
    return "本次配置未测试", "dim"
