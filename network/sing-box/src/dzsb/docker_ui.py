"""Short-lived offline editor. The host alone runs Docker commands."""

import json
import sys
from pathlib import Path

from dzsb import common, config, node_menu, nodes, prompts, storage


def edit(state, action):
    if action in ("install", "port", "add"):
        while True:
            if action != "add":
                old = state["port"]
                if action == "install":
                    prompts.heading("【3/6】设置代理端口")
                print("HTTP 与 SOCKS5 共用此端口，范围 1024–65535。")
                port = prompts.field(f"Mixed 端口 [{old}]，回车使用默认值，0 返回：", config.port, str(old))
                state = dict(state, port=port)
                if action == "port":
                    return state
                prompts.heading("【4/6】添加代理节点")
            common.req(len(state["nodes"]) < nodes.LIMIT, "节点已达上限。")
            try:
                name, node = node_menu.node_input(state["nodes"])
                return nodes.merge(state, {name: node})
            except common.Cancel:
                if action != "install":
                    raise

    common.req(action == "nodes", "无效操作。")
    names = list(state["nodes"])
    for i, name in enumerate(names, 1):
        current = " [当前]" if name == state["selected"] else ""
        print(i, name, node_menu.protocol(state["nodes"][name]) + current)
    name = names[prompts.number(len(names)) - 1]
    choice = prompts.choose("节点操作", ("切换", "重填配置", "重命名", "删除"), back="返回主菜单")
    if choice == "1":
        return nodes.select(state, name)
    if choice == "2":
        _, node = node_menu.node_input(state["nodes"], replace=name)
        return nodes.merge(state, {name: node}, replace=True)
    if choice == "3":
        return nodes.rename(state, name, node_menu.new_alias(state["nodes"]))
    common.req(name != state["selected"], "请先选中另一个节点再删除。")
    prompts.confirm_word(f"删除节点 {name}", "DELETE")
    return nodes.remove(state, {name}, active=True)


def prepare(path, action):
    state = config.empty() if action == "install" else json.loads((path / "state").read_text())
    updated = edit(state, action)
    conf = config.render(updated, docker=True)
    name = config.label(updated["selected"])
    summary = f"节点 {name} / 共 {len(updated['nodes'])} 个 · HTTP / SOCKS5 dz-singbox:{updated['port']}"
    storage.put(path / "state", storage.js(updated))
    storage.put(path / "config.json", storage.js(conf))
    storage.put(path / "port", str(updated["port"]))
    storage.put(path / "summary", summary + "\n")
    print(summary)


def run(action):
    common.req(sys.stdin.isatty(), "请在交互终端编辑。")
    try:
        prepare(Path("/edit"), action)
    except common.Cancel:
        raise SystemExit(2) from None
    except EOFError:
        raise SystemExit(130) from None
