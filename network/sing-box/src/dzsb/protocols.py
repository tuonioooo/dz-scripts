"""Offline validation and decoding for VMess, VLESS and subscription files."""

import base64
import binascii
import ipaddress
import json
import re
import unicodedata
import urllib.parse

from dzsb import common


class _NodeError(ValueError):
    pass


def _n_fail(message):
    raise _NodeError(message)


def _n_text(s, cap, message, space=False):
    if (
        not isinstance(s, str)
        or not (0 < len(s) <= cap)
        or any(unicodedata.category(c)[0] == "C" or (not space and c.isspace()) for c in s)
    ):
        _n_fail(message)
    return s


def validate_server(s):
    _n_text(s, 253, "服务器地址或主机名格式不正确。")
    if "%" not in s:
        try:
            return str(ipaddress.ip_address(s))
        except ValueError:
            pass
    if (
        not s.isascii()
        or re.fullmatch(r"[\d.]+", s)
        or not all(
            re.fullmatch(r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?", label)
            for label in s.split(".")
        )
    ):
        _n_fail("服务器地址或主机名格式不正确。")
    return s.lower()


def number_in_range(v, lo, hi, err):
    if type(v) is str and re.fullmatch(r"[0-9]{1,5}", v):
        v = int(v)
    if type(v) is not int or not lo <= v <= hi:
        _n_fail(err)
    return v


def _ws_path(path):
    if not isinstance(path, str) or not path:
        _n_fail("WebSocket 路径应为字符串，例如 /ws。")
    if re.match(r"[A-Za-z][A-Za-z0-9+.-]*:", path):
        _n_fail("WebSocket 路径只需填写 /ws 这样的路径，请勿填写完整网址。")
    # v2rayN may export a WS path without its leading slash.
    if not path.startswith("/"):
        path = "/" + path
    if len(path) > 2048:
        _n_fail("WebSocket 路径连同开头的 / 不能超过 2048 个字符。")
    if not path.isascii():
        _n_fail("WebSocket 路径只支持 ASCII，非 ASCII 字符请先做 URL 编码。")
    if not path.isprintable() or " " in path:
        _n_fail("WebSocket 路径不能含空白或控制字符，请检查空格和换行。")
    if "\\" in path or "#" in path:
        _n_fail("WebSocket 路径不能包含反斜杠或 #，请核对路径。")
    return path


def manual_node(fields: dict) -> dict:
    if type(fields) is not dict or fields.keys() - {
        "type",
        "server",
        "server_port",
        "uuid",
        "transport",
        "tls",
        "server_name",
        "host",
        "path",
        "security",
        "alter_id",
    }:
        _n_fail("节点字段不合法或含不支持的选项。")
    kind = fields.get("type")
    if kind not in ("vless", "vmess"):
        _n_fail("仅支持 VLESS 和 VMess 节点。")
    ident = fields.get("uuid")
    if not isinstance(ident, str) or not re.fullmatch(
        r"[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}", ident
    ):
        _n_fail("节点 UUID 格式不正确。")
    out = dict(
        type=kind,
        tag="proxy",
        server=validate_server(fields.get("server")),
        server_port=number_in_range(
            fields.get("server_port"), 1, 65535, "端口应为 1 到 65535 的整数。"
        ),
        uuid=ident.lower(),
    )
    if kind == "vmess":
        cipher = fields.get("security", "auto")
        if cipher not in ("auto", "aes-128-gcm", "chacha20-poly1305"):
            _n_fail("不支持此 VMess 加密选项。")
        out.update(
            security=cipher,
            alter_id=number_in_range(
                fields.get("alter_id", 0), 0, 0, "仅支持 AEAD VMess（alter_id 为零）。"
            ),
        )
    elif "security" in fields or "alter_id" in fields:
        _n_fail("VLESS 不能使用 VMess 专属字段。")
    tls = fields.get("tls", False)
    if type(tls) is not bool or not tls and "server_name" in fields:
        _n_fail("TLS 或 SNI 选项无效。")
    if tls:
        out["tls"] = {"enabled": True, "insecure": False}
        if "server_name" in fields:
            out["tls"]["server_name"] = validate_server(fields["server_name"])
    transport = fields.get("transport", "tcp")
    if transport not in ("ws", "tcp"):
        _n_fail("仅支持普通 TCP 和 WebSocket。")
    if transport == "ws":
        tr = dict(type="ws", path=_ws_path(fields.get("path", "/")))
        if "host" in fields:
            # WS Host header: single DNS/IP authority, no credentials, ports optional.
            h = _n_text(fields["host"], 260, "WebSocket Host 不合法。")
            m = re.fullmatch(r"(?:\[([A-Fa-f0-9:./]+)\]|([A-Za-z0-9.-]+))(?::([0-9]{1,5}))?", h)
            if not m or (m[1] and ":" not in m[1]):
                _n_fail("WebSocket Host 不合法。")
            validate_server(m[1] or m[2])
            if m[3]:
                number_in_range(m[3], 1, 65535, "WebSocket Host 端口不合法。")
            tr["headers"] = {"Host": h}
        out["transport"] = tr
    elif "path" in fields or "host" in fields:
        _n_fail("只有 WebSocket 模式可以设置 Host 和路径。")
    return out


def _n_unique(items):
    d = {}
    for key, value in items:
        if key in d:
            _n_fail("节点包含重复字段。")
        d[key] = value
    return d


def _n_ws_tls(f, path, host, sni):
    for k, v in (("path", path), ("host", host), ("server_name", sni)):
        if v != "":
            f[k] = v
    return manual_node(f)


def _n_parse_vless(text):
    u = urllib.parse.urlsplit(text)
    if u.path or u.netloc.count("@") != 1 or u.password is not None or not u.port or not u.hostname:
        _n_fail("VLESS 节点地址格式不正确。")
    authority = u.netloc.split("@", 1)[1]
    if not re.fullmatch(r"(?:\[[0-9A-Fa-f:.]+\]|[A-Za-z0-9.-]+):[0-9]{1,5}", authority):
        _n_fail("VLESS 地址应显式包含主机与端口。")
    if re.search(r"%(?![0-9A-Fa-f]{2})", text):
        _n_fail("链接的百分号编码不正确。")
    remark = ""
    if u.fragment:
        remark = _n_text(
            urllib.parse.unquote(u.fragment, errors="strict"), 256, "节点备注格式不正确。", True
        )
    q = _n_unique(
        urllib.parse.parse_qsl(
            u.query, keep_blank_values=True, strict_parsing=True, max_num_fields=16, errors="strict"
        )
    )
    if q.keys() - {"type", "security", "encryption", "path", "host", "sni", "headerType", "flow"}:
        known = {
            "fp",
            "alpn",
            "pbk",
            "sid",
            "spx",
            "serviceName",
            "allowInsecure",
            "packetEncoding",
        }
        unsupported = sorted(q.keys() & known)
        _n_fail(
            "VLESS 链接含不支持的字段"
            + (" " + ", ".join(unsupported) if unsupported else "")
            + "。"
        )
    if (
        q.get("security", "none") not in ("tls", "none")
        or q.get("encryption", "none") != "none"
        or q.get("flow", "") != ""
        or q.get("headerType", "none") not in ("none", "")
    ):
        _n_fail("不支持该 VLESS 安全、传输伪装或流控选项。")
    f = dict(
        type="vless",
        uuid=u.username,
        server=u.hostname,
        server_port=u.port,
        transport=q.get("type", "tcp"),
        tls=q.get("security") == "tls",
    )
    return _n_ws_tls(f, q.get("path", ""), q.get("host", ""), q.get("sni", "")), remark


def _vmess_tls(node, data):
    # Never turn a share link into permission to bypass certificate verification.
    flag = data.get("insecure", False)
    if not (flag is False or type(flag) is int and flag == 0 or flag in ("0", "false")):
        _n_fail("VMess insecure 仅接受 0 或 false，请使用启用证书校验的节点。")
    fp = data.get("fp", "")
    alpn = data.get("alpn", "")
    if fp == "" and alpn in ("", []):
        return
    if "tls" not in node:
        _n_fail("VMess fp 和 alpn 需要 tls=tls，请核实节点的 TLS 设置。")
    if fp != "":
        if fp not in ("chrome", "firefox", "safari", "edge", "ios", "android",
                      "360", "qq", "random", "randomized"):
            _n_fail("VMess fp 不受支持，请检查浏览器指纹（如 chrome、firefox、safari）。")
        node["tls"]["utls"] = dict(enabled=True, fingerprint=fp)
    if alpn not in ("", []):
        if isinstance(alpn, str):
            alpn = [part.strip() for part in alpn.split(",")]
        if (not isinstance(alpn, list) or len(alpn) > 3
                or any(p not in ("h2", "http/1.1", "h3") for p in alpn)
                or len(set(alpn)) != len(alpn)):
            _n_fail("VMess alpn 请使用不重复的 h2、http/1.1 或 h3，以逗号分隔或使用数组。")
        node["tls"]["alpn"] = alpn


def _n_parse_vmess(text):
    raw = text[len("vmess://") :]
    if not re.fullmatch(r"[a-zA-Z0-9+/_-]+={0,2}", raw) or ("=" in raw and len(raw) % 4):
        _n_fail("VMess 链接 Base64 格式不正确。")
    if any(c in raw for c in "-_") and any(c in raw for c in "+/"):
        _n_fail("VMess 链接 Base64 字符集混用。")
    data = base64.b64decode(raw + "=" * (-len(raw) % 4), altchars=b"-_", validate=True)
    v = json.loads(data.decode("utf-8"), object_pairs_hook=_n_unique)
    if type(v) is not dict:
        _n_fail("VMess 内容应为单个 JSON 对象。")
    unknown = v.keys() - {
        "v",
        "ps",
        "add",
        "port",
        "id",
        "aid",
        "scy",
        "net",
        "type",
        "host",
        "path",
        "tls",
        "sni",
        "alpn",
        "fp",
        "insecure",
    }
    if unknown:
        known = unknown & {"allowInsecure", "serviceName", "packetEncoding", "flow", "pbk", "sid"}
        hint = "、".join(sorted(known)) if known else "未知字段（内容已隐藏）"
        _n_fail(f"VMess 含不支持的参数 {hint}，请检查分享格式。")
    if v.get("v", "2") not in ("2", 2):
        _n_fail("VMess v 仅支持版本 2。")
    if v.get("type", "none") not in ("none", ""):
        _n_fail("VMess type 不支持传输伪装。")
    if v.get("tls", "") not in ("tls", "none", ""):
        _n_fail("VMess tls 仅支持普通 TLS 或不启用。")
    if v.get("ps", "") != "":
        _n_text(v["ps"], 256, "节点备注格式不正确。", True)
    f = dict(
        type="vmess",
        uuid=v.get("id"),
        server=v.get("add"),
        server_port=v.get("port"),
        transport=v.get("net", "tcp"),
        security=v.get("scy", "auto"),
        alter_id=v.get("aid", 0),
        tls=v.get("tls") == "tls",
    )
    node = _n_ws_tls(f, v.get("path", ""), v.get("host", ""), v.get("sni", ""))
    _vmess_tls(node, v)
    return node, v.get("ps", "")


def parse_named_link(text: str):
    _n_text(text, 16384, "节点链接有空格、控制字符、过长或为空。")
    try:
        if text.startswith("vless://"):
            return _n_parse_vless(text)
        if text.startswith("vmess://"):
            return _n_parse_vmess(text)
        if text.startswith(("http://", "https://")):
            _n_fail("这里需要单个节点，不能导入在线订阅网址。请从客户端复制节点分享链接。")
        _n_fail("仅支持 vless:// 和 vmess:// 节点链接。")
    except _NodeError:
        raise
    except (ValueError, TypeError, OverflowError, RecursionError, binascii.Error):
        pass
    # Raise outside exception handler; traceback never contains decoder input.
    _n_fail("节点链接解码失败，请检查编码或字段。")


def parse_link(text: str) -> dict:
    return parse_named_link(text)[0]


def parse_bundle(raw):
    # Accept only lines of already supported share links or a single Base64 wrapper.
    common.req(0 < len(raw) <= 1024 * 1024, "订阅文件为空或超过 1 MiB。")
    raw = raw.strip()
    if not raw.startswith((b"vless://", b"vmess://")):
        try:
            block = b"".join(raw.split())
            raw = base64.b64decode(block + b"=" * (-len(block) % 4), altchars=b"-_", validate=True)
        except ValueError:
            raise ValueError("订阅格式应为多行分享链接或其 Base64 编码。") from None
    try:
        lines = [v.strip() for v in raw.decode("utf-8").splitlines() if v.strip()]
    except UnicodeError:
        raise ValueError("订阅文件必须采用 UTF-8 编码。") from None
    common.req(0 < len(lines) <= 64, "每次可导入 1–64 个节点。")
    result = []
    for i, line in enumerate(lines, 1):
        try:
            result.append(parse_link(line))
        except _NodeError as exc:
            raise ValueError(f"第 {i} 个节点无效，未导入。{exc}") from None
    return result
