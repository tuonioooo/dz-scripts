"""Short-lived offline editor. The host alone runs Docker commands."""

import json
import sys
from pathlib import Path

from dzsb import common, config, node_menu, nodes, prompts, storage


def edit(state, action):
    if action in ("install", "port"):
        old = state["port"]
        port = prompts.field(f"Mixed 端口 [{old}]，0 取消：", config.port, str(old))
        state = dict(state, port=port)
        if action == "port":
            return state
    if action in ("install", "add"):
        common.req(len(state["nodes"]) < nodes.LIMIT, "节点已达上限。")
        name = node_menu.new_alias(state["nodes"])
        return nodes.merge(state, {name: node_menu.node_input()})

    common.req(action == "nodes", "无效操作。")
    names = list(state["nodes"])
    for i, name in enumerate(names, 1):
        current = " [当前]" if name == state["selected"] else ""
        print(i, name, node_menu.protocol(state["nodes"][name]) + current)
    name = names[prompts.number(len(names)) - 1]
    choice = prompts.choose("1 切换 / 2 重填配置 / 3 重命名 / 4 删除", "1234")
    if choice == "1":
        return nodes.select(state, name)
    if choice == "2":
        return nodes.merge(state, {name: node_menu.node_input()}, replace=True)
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
    except (common.Cancel, EOFError):
        raise SystemExit(2) from None
