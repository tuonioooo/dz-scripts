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
    print("每一步输入 0 返回上一项，隐藏字段不会回显。")
    fields = {}

    def read(key):
        if key == "type":
            return {"1": "vless", "2": "vmess"}[prompts.choose("协议", ("VLESS", "VMess"))]
        if key == "server":
            return prompts.field("节点主机（隐藏）：", protocols.validate_server, hidden=True)
        if key == "server_port":
            return prompts.field("节点端口：", lambda v: protocols.number_in_range(
                v, 1, 65535, "端口范围 1–65535。"))
        if key == "uuid":
            return prompts.field("UUID（隐藏）：", lambda v: protocols.manual_node(
                dict(fields, uuid=v))["uuid"], hidden=True)
        if key == "security":
            choice = prompts.choose("加密", ("auto", "AES-GCM", "ChaCha20"), "1")
            return {"1": "auto", "2": "aes-128-gcm", "3": "chacha20-poly1305"}[choice]
        if key == "transport":
            return "ws" if prompts.choose("传输", ("TCP", "WebSocket"), "1") == "2" else "tcp"
        if key == "tls":
            return prompts.yes("启用 TLS 并校验证书？", True)
        prompt = {"path": "WS 路径（隐藏，默认 /）：", "host": "WS Host（隐藏，可空）：",
                  "server_name": "SNI（隐藏，可空）："}[key]

        def check(value):
            if value:
                protocols.manual_node(dict(fields, **{key: value}))
            return value

        return prompts.field(prompt, check, "/" if key == "path" else "", True)

    # Recompute the remaining steps after a change of protocol, transport or TLS.
    history = []
    while True:
        steps = ["type", "server", "server_port", "uuid"]
        if fields.get("type") == "vmess":
            steps.append("security")
        steps.append("transport")
        if fields.get("transport") == "ws":
            steps.extend(["path", "host"])
        steps.append("tls")
        if fields.get("tls"):
            steps.append("server_name")
        if len(history) == len(steps):
            if not fields["tls"]:
                common.note("warn", "未启用 TLS，请确认与服务端配置一致。")
            return protocols.manual_node(fields)
        key = steps[len(history)]
        try:
            value = read(key)
        except common.Cancel:
            if not history:
                raise
            fields.pop(history.pop(), None)
            continue
        if value != "":
            fields[key] = value
        history.append(key)


def suggested_name(remark, node, existing):
    # Never derive a public label from a server, UUID or URL.
    name = re.sub(r"\s+", "_", remark.strip())
    transport = node.get("transport", {})
    private = [node["server"], node["uuid"], node.get("tls", {}).get("server_name", ""),
               transport.get("headers", {}).get("Host", ""), transport.get("path", "")]
    if (not re.fullmatch(r"[\w-]{1,20}", name) or name == "0"
            or any(name.casefold() in field.casefold() for field in private)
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
        method = prompts.choose("选择节点录入方式 · 先选编号，下一步再粘贴链接",
                                ("导入节点分享链接", "手动填写节点参数"), "1")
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
    while True:
        common.req(len(s["nodes"]) < nodes.LIMIT, "节点已达 64 个。")
        try:
            name, obj = node_input(s["nodes"])
        except common.Cancel:
            if s is before:
                raise
            action = prompts.choose("还有已确认的节点未保存", ("保存已确认节点", "继续添加"),
                                    back="放弃本批并返回主菜单")
            if action == "1":
                break
            continue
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
    k = prompts.choose("节点操作", ("切换", "重填配置", "重命名", "删除", "测试当前节点"), back="返回主菜单")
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
