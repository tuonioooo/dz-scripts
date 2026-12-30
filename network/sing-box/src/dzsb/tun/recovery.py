"""Boot-time routing decision and recovery independent of menus and downloads."""

import os
import time

from dzsb import common, context, storage, system


def local_generation(name):
    """A rollback target must be a sealed local configuration."""
    name = storage.validgen(name)
    storage.genfiles(context.paths.root / name)
    common.req(storage.readstate(name)["mode"] == "local", "回退版本异常，请检查配置。")
    return name


def reconcile():
    # Called under lock. A previous boot's service already uses the local fallback.
    r = storage.pending()
    if r and r["boot"] != storage.boot():
        old = local_generation(r["old"])
        storage.select(old)
        (context.paths.root / "confirmed").unlink(missing_ok=True)
        (context.paths.root / "pending").unlink()
        common.note("warn", "主机已重启，已恢复本地配置并清除上次试用记录。")
    elif r and time.monotonic() >= r["deadline"]:
        rollback(r["id"])
        common.note("warn", "TUN 确认已超时，已回退。")
    elif not r:
        s = storage.readstate()
        if s["mode"] != "local" and s.get("boot") != storage.boot():
            old = local_generation(s["fallback"])
            storage.select(old)
            (context.paths.root / "confirmed").unlink(missing_ok=True)


def serve():
    # ExecStart never takes manager lock (systemctl waits for this process).
    storage.owned()
    g = storage.current()
    s = storage.readstate(g)
    common.req(s["selected"], "请先添加节点。")
    if s["mode"] != "local":
        # The temporary boot id prevents accidental TUN on subsequent reboots.
        if s.get("boot") != storage.boot():
            g = local_generation(s["fallback"])
        else:
            guard = storage.pending()
            common.req(
                (
                    guard
                    and guard["new"] == g
                    and guard["boot"] == storage.boot()
                    and time.monotonic() < guard["deadline"]
                )
                or (context.paths.root / "confirmed").exists()
                and storage.safeget(context.paths.root / "confirmed") == g,
                "TUN 未获有效授权。",
            )
    storage.genfiles(context.paths.root / g)
    cfg = context.paths.root / g / "config.json"
    storage.trusted(cfg)
    storage.trusted(context.paths.root / "core")
    os.execv(str(context.paths.root / "core"), ["sing-box", "run", "-c", str(cfg)])


def rollback(ident=None):
    storage.owned()
    r = storage.pending()
    if ident is not None and (not r or r["id"] != ident):
        return
    if r:
        storage.select(local_generation(r["old"]))
        if r["boot"] == storage.boot() or system.active():
            system.restart_verify()
        (context.paths.root / "pending").unlink()
        (context.paths.root / "confirmed").unlink(missing_ok=True)
    else:
        s = storage.readstate()
        if s["mode"] != "local":
            storage.select(local_generation(s["fallback"]))
            if system.active():
                system.restart_verify()
            (context.paths.root / "confirmed").unlink(missing_ok=True)


def recover():
    with storage.lock():
        system.owned_service()
        rollback()
    common.note("ok", "已恢复本地模式。")
