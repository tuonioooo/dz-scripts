"""Pure edits for validated node definitions. Callers commit after confirmation."""

from dzsb import common, config

LIMIT = 64


def merge(state, incoming, *, replace=False):
    common.req(incoming, "节点清单为空。")
    for name in incoming:
        config.label(name)
    common.req(replace or not state["nodes"].keys() & incoming.keys(), "节点别名重复。")
    updated = {**state["nodes"], **incoming}
    common.req(len(updated) <= LIMIT, "最多支持 64 个节点，未保存。")
    return dict(state, nodes=updated, selected=state["selected"] or next(iter(updated)))


def select(state, name):
    common.req(name in state["nodes"], "没有这个节点。")
    return dict(state, selected=name)


def rename(state, old, new):
    current = state["nodes"]
    config.label(new)
    common.req(old in current and new not in current, "节点不存在或别名重复。")
    updated = {new if key == old else key: value for key, value in current.items()}
    selected = new if state["selected"] == old else state["selected"]
    return dict(state, nodes=updated, selected=selected)


def remove(state, names, *, active):
    common.req(names and names <= state["nodes"].keys(), "没有这个节点。")
    selected = state["selected"]
    common.req(not active or selected not in names, "请先切换或停止当前节点。")
    updated = {k: v for k, v in state["nodes"].items() if k not in names}
    if selected in names:
        selected = next(iter(updated), None)
    return dict(state, nodes=updated, selected=selected)
