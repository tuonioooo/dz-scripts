"""Node editor, offline imports and local port prompts."""

import re
from pathlib import Path

from dzsb import (
    changes,
    common,
    config,
    diagnostics,
    nodes,
    prompts,
    protocols,
    storage,
    system,
)


def new_alias(nodes):
    def validate(v):
        config.label(v)
        common.req(v not in nodes, "节点别名重复，请换一个。")
        return v

    return prompts.field("节点别名（请勿填写凭据、域名或账户）：", validate)


def protocol(n):
    return " + ".join(
        [n["type"].upper(), n.get("transport", {}).get("type", "tcp").upper()]
        + (["TLS"] if n.get("tls", {}).get("enabled") else [])
    )


def manual():
    kind = {"1": "vless", "2": "vmess"}[prompts.choose("协议", ("VLESS", "VMess"))]
    f = dict(
        type=kind,
        server=prompts.field("节点主机（隐藏）：", protocols.validate_server, hidden=True),
        server_port=prompts.field(
            "节点端口：", lambda v: protocols.number_in_range(v, 1, 65535, "端口范围 1–65535。")
        ),
    )

    def ident(v):
        return protocols.manual_node(dict(f, uuid=v))["uuid"]

    f["uuid"] = prompts.field("UUID（隐藏）：", ident, hidden=True)
    if kind == "vmess":
        f["security"] = {"1": "auto", "2": "aes-128-gcm", "3": "chacha20-poly1305"}[
            prompts.choose("加密", ("auto", "AES-GCM", "ChaCha20"), "1")
        ]
    f["transport"] = (
        "ws" if prompts.choose("传输", ("TCP", "WebSocket"), "1") == "2" else "tcp"
    )

    def optional(key, prompt, default=""):
        def check(v):
            if v:
                protocols.manual_node(dict(f, **{key: v}))
            return v

        v = prompts.field(prompt, check, default, True)
        if v:
            f[key] = v

    if f["transport"] == "ws":
        optional("path", "WS 路径（隐藏，默认 /）：", "/")
        optional("host", "WS Host（隐藏，可空）：")
    f["tls"] = prompts.yes("启用 TLS 证书校验？", True)
    if f["tls"]:
        optional("server_name", "SNI（隐藏，可空）：")
    else:
        common.note("warn", "未启用 TLS，请确认与服务端配置一致。")
    return protocols.manual_node(f)


def suggested_name(remark, node, existing):
    # Never derive a public label from a server, UUID or URL.
    name = re.sub(r"\s+", "_", remark.strip())
    if (not re.fullmatch(r"[\w-]{1,20}", name) or name == "0"
            or name.lower() in (node["server"].lower(), node.get("tls", {}).get("server_name", "").lower())
            or re.fullmatch(r"[0-9a-fA-F]{12,}", name)):
        name = node["type"].upper()
    result = name
    i = 1
    while result in existing:
        i += 1
        result = f"{name[:17]}-{i}"
    return result


def preview(node, name):
    tls = node.get("tls", {})
    prompts.heading("节点预览 · 尚未保存")
    print("  节点名称  ", name)
    print("  协议与传输", protocol(node))
    print("  远端端口  ", node["server_port"])
    print("  服务器地址、UUID 和路径已隐藏")
    print("  TLS       ", "校验证书" if tls else "未启用")
    if "utls" in tls:
        print("  浏览器指纹", tls["utls"]["fingerprint"])
    if "alpn" in tls:
        print("  ALPN      ", ", ".join(tls["alpn"]))


def link_input():
    print("请粘贴单个 vmess:// 或 vless:// 节点，不支持在线订阅网址。")
    print("粘贴时不回显，按回车解析。输入 0 返回录入方式。")
    while True:
        text = prompts.ask("节点分享链接（隐藏）：", True)
        try:
            return protocols.parse_named_link(text)
        except ValueError as exc:
            common.note("bad", str(exc))
        while True:
            action = prompts.choose("没有保存此节点", ("重新粘贴", "手动填写", "查看支持的格式"), "1")
            if action == "1":
                break
            if action == "2":
                return manual(), ""
            print("VMess 使用 vmess:// 加 Base64 编码的 JSON，要求 aid=0。")
            print("VLESS 示例 vless://UUID@服务器:443?security=tls&type=tcp")
            print("支持 TCP、WebSocket 和普通 TLS，不支持 REALITY、Vision、gRPC。")


def node_input(existing, replace=None):
    print("需要已有的远程节点。名称会显示在菜单中，请勿用凭据作名称。")
    while True:
        method = prompts.choose("选择节点录入方式", ("导入节点分享链接", "手动填写节点参数"), "1")
        try:
            node, remark = link_input() if method == "1" else (manual(), "")
        except common.Cancel:
            continue
        name = replace or suggested_name(remark, node, existing)
        while True:
            preview(node, name)
            choices = ("确认替换当前配置", "重新录入") if replace else (
                "确认使用此节点", "修改节点名称", "重新录入")
            try:
                choice = prompts.choose("", choices, "" if replace else "1", back="返回录入方式")
            except common.Cancel:
                break
            if choice == "1":
                return name, node
            if choice == "2" and not replace:
                try:
                    name = new_alias(existing)
                except common.Cancel:
                    continue
            else:
                break


def add_nodes():
    before = changes.local_state()
    s = before
    print("输入 0 取消。敏感字段不回显，别名将公开显示在菜单上。")
    while True:
        common.req(len(s["nodes"]) < nodes.LIMIT, "节点已达 64 个。")
        name, obj = node_input(s["nodes"])
        s = nodes.merge(s, {name: obj})
        print("待保存", name, protocol(obj))
        if len(s["nodes"]) == nodes.LIMIT or not prompts.yes("继续添加并一次保存？"):
            break
    changes.commit_nodes(before, s)
    common.note(
        "ok", f"已保存 {len(s['nodes']) - len(before['nodes'])} 个节点，当前选中 {s['selected']}。"
    )
    if not system.active():
        common.note("warn", "服务尚未启动，可进入「服务 / 开机自启」启动。")


def nodes_menu():
    s = config.effective(storage.readstate())
    if not s["nodes"]:
        if prompts.yes("暂无节点，立即添加？", True):
            add_nodes()
        return
    names = list(s["nodes"])
    for i, n in enumerate(names, 1):
        print(f"{i:2d}.", n, protocol(s["nodes"][n]), "[当前]" if n == s["selected"] else "")
    n = names[prompts.number(len(names)) - 1]
    node = s["nodes"][n]
    print(f"{n}   {protocol(node)}   远端端口 {node['server_port']}   主机及凭据已隐藏")
    if s["mode"] != "local":
        common.note("warn", "TUN 运行时仅可查看，修改前请切回本地模式。")
        return
    k = prompts.choose("节点操作", ("切换", "重填配置", "重命名", "删除", "测试当前节点"))
    if k == "5":
        common.req(n == s["selected"], "仅测试正在使用的节点，请先切换。")
        if prompts.yes("通过当前节点访问 https://example.com/？"):
            diagnostics.proxy_test()
        return
    before = s
    if k == "1":
        if n == s["selected"]:
            common.note("ok", "已经选中该节点。")
            return
        if system.active() and not prompts.yes("切换会重启服务，继续？"):
            raise common.Cancel()
        s = nodes.select(s, n)
    elif k == "2":
        if (
            n == s["selected"]
            and system.active()
            and not prompts.yes("更改当前节点将重启服务，继续？")
        ):
            raise common.Cancel()
        _, obj = node_input(s["nodes"], replace=n)
        s = nodes.merge(s, {n: obj}, replace=True)
    elif k == "3":
        name = new_alias(s["nodes"])
        s = nodes.rename(s, n, name)
    else:
        s = nodes.remove(s, {n}, active=system.active())
        prompts.confirm_word(f"从当前配置删除 {n}，历史与快照可能仍保留凭据", "DELETE")

    changes.commit_nodes(before, s)
    common.note("ok", "已保存。当前节点 " + (s["selected"] or "无"))


def pick_port(old, live=False):
    def validate(v):
        p = config.port(v)
        if p != old or not live:
            system.socket_free(p)
        return p

    return prompts.field(f"Mixed 端口 1024–65535，回车使用 {old}，0 返回：", validate, str(old))


def port_menu():
    s = changes.local_state()
    live = system.active()
    p = pick_port(s["port"], live)
    if p == s["port"]:
        return
    if live and not prompts.yes("修改端口将重启服务，继续？"):
        raise common.Cancel()
    changes.commit_nodes(s, dict(s, port=p))
    common.note("ok", f"监听地址已设为 127.0.0.1:{p}，请同步修改应用设置。")


def import_bundle():
    before = changes.local_state()
    print("从本机导入多行 VLESS / VMess 分享链接或 Base64 订阅文件。")
    print("文件应为 root 所有、权限 600。使用相同前缀可按编号更新已有节点。")
    path = Path(prompts.ask("文件绝对路径（隐藏）：", True))
    common.req(path.is_absolute(), "请指定绝对路径。")
    storage.trusted(path)
    common.req(not path.stat().st_mode & 0o077, "请将订阅文件权限设置为 600。")
    with path.open("rb") as f:
        items = protocols.parse_bundle(f.read(1024 * 1024 + 1))
    prefix = config.label(prompts.ask("节点前缀（最多 17 个字符）："))
    common.req(len(prefix) <= 17, "前缀过长。")
    incoming = {f"{prefix}-{i:02d}": n for i, n in enumerate(items, 1)}
    duplicates = incoming.keys() & before["nodes"].keys()
    s = nodes.merge(before, incoming, replace=True)
    print(f"共 {len(items)} 个节点，按文件顺序命名。未列出的已有节点不会被删除。")
    if duplicates:
        print("将覆盖同名节点：", ", ".join(sorted(duplicates)))
    if config.render(before) != config.render(s) and system.active():
        common.note("warn", "当前节点配置将改变，服务会重启。")
    prompts.confirm_word("确认本次导入", "IMPORT")
    changes.commit_nodes(before, s)
    common.note("ok", "已导入。原始文件仍由你保管。")


def bulk_remove():
    before = changes.local_state()
    names = list(before["nodes"])
    common.req(names, "暂无节点。")
    for i, n in enumerate(names, 1):
        print(i, n, "[当前]" if n == before["selected"] else "")
    ids = prompts.ask("待删除的节点编号（以逗号分隔）：").split(",")
    chosen = {
        names[protocols.number_in_range(v.strip(), 1, len(names), "无效编号。") - 1] for v in ids
    }
    s = nodes.remove(before, chosen, active=system.active())
    print("即将删除", ", ".join(sorted(chosen)))
    prompts.confirm_word("从当前配置中删除，历史和快照可能仍保留凭据", "DELETE")

    changes.commit_nodes(before, s)
    common.note("ok", "已保存节点列表。")
