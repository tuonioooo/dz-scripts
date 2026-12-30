"""Guarded edits and rollback on service restart failure."""

from dzsb import common, config, context, storage, system


def apply(s):
    storage.owned()
    old = storage.current()
    storage.genfiles(context.paths.root / old)
    before = storage.readstate(old)
    if before == s:
        return old
    changed = config.render(config.effective(before)) != config.render(s)
    was = changed and system.active()
    if was:
        system.conflicts()
        if before["port"] != s["port"]:
            system.socket_free(s["port"])
    new = config.stage(s)
    switched = False
    try:
        storage.select(new)
        switched = True
        if was:
            system.restart_verify()
    except BaseException as exc:
        try:
            storage.select(old)
            if was and switched:
                system.restart_verify()
        except Exception:
            raise ValueError("应用失败，旧服务未能恢复。请检查端口与服务日志。") from None
        if isinstance(exc, KeyboardInterrupt):
            raise
        detail = str(exc) if type(exc) is ValueError else ""
        raise ValueError("应用失败，已恢复之前的配置。" + detail) from None
    storage.prune_history()
    return new


def local_state():
    system.owned_service()
    storage.no_pending()
    s = config.effective(storage.readstate())
    config.local_required(s)
    return s


def commit_nodes(before, after):
    with storage.lock():
        common.req(local_state() == before, "另一会话已修改配置，请重新操作。")
        if (
            before["selected"]
            and before["selected"] not in after["nodes"]
            and len(after["nodes"]) < len(before["nodes"])
        ):
            common.req(not system.active(), "服务已启动，请先切换或停止当前节点。")
        apply(after)
