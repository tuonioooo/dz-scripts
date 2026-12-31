"""Installation, program replacement, ownership checks and removal."""

import hashlib
import json
import os
import re
import tempfile
from pathlib import Path

from dzsb import (
    changes,
    common,
    config,
    context,
    download,
    environment,
    storage,
    system,
)


def checked_meta():
    meta = json.loads(storage.safeget(context.paths.root / "meta"))
    for name in ("core", "manager"):
        storage.trusted(context.paths.root / name)
        common.req(
            storage.digest(context.paths.root / name) == meta[name],
            "核心或管理脚本被修改，拒绝覆盖。",
        )
    if (context.paths.root / "core.prev").exists():
        storage.trusted(context.paths.root / "core.prev")
        common.req(
            storage.digest(context.paths.root / "core.prev") == meta.get("prev"),
            "历史核心校验失败。",
        )
    return meta


def replace_program(name, source, meta):
    # Keep the old inode and metadata until the new version passes verification.
    target = context.paths.root / name
    with tempfile.TemporaryDirectory(prefix=".swap-", dir=context.paths.root) as td:
        tmp = Path(td)
        os.link(target, tmp / "old")
        os.link(context.paths.root / "meta", tmp / "meta")
        previous = context.paths.root / "core.prev"
        backed = previous.exists()
        if backed and name == "core":
            os.link(previous, tmp / "previous")
        was = name == "core" and system.active()
        try:
            if name == "core":
                os.link(target, tmp / "backup")
                os.replace(tmp / "backup", previous)
            os.replace(source, target)
            storage.syncdir(context.paths.root)
            if was:
                system.restart_verify()
            storage.put(context.paths.root / "meta", storage.js(meta))
        except BaseException:
            os.replace(tmp / "old", target)
            if name == "core":
                if backed:
                    os.replace(tmp / "previous", previous)
                else:
                    previous.unlink(missing_ok=True)
            os.replace(tmp / "meta", context.paths.root / "meta")
            storage.syncdir(context.paths.root)
            if was:
                system.restart_verify()
            raise


def update_manager():
    changes.local_state()
    m = checked_meta()
    data = context.distribution().read_bytes()
    h = hashlib.sha256(data).hexdigest()
    if h == m["manager"]:
        common.note("ok", "管理脚本与本次运行的文件一致。")
        return
    with tempfile.TemporaryDirectory(prefix=".mgr-", dir=context.paths.root) as td:
        p = Path(td) / "manager"
        storage.put(p, data, 0o700)
        common.req(
            common.run(str(p), "--version").stdout.strip() == context.VERSION, "管理脚本自检失败。"
        )
        m.update(manager=h, manager_version=context.VERSION)
        replace_program("manager", p, m)
    common.note("ok", "已更新管理脚本至 " + context.VERSION + "，无需重启服务。")


def change_core(revert=False):
    changes.local_state()
    system.conflicts()
    m = checked_meta()
    with tempfile.TemporaryDirectory(prefix=".fetch-", dir=context.paths.root) as d:
        p = Path(d) / "binary"
        if revert:
            common.req(
                "prev" in m and (context.paths.root / "core.prev").exists(), "没有可回退的核心。"
            )
            os.link(context.paths.root / "core.prev", p)
            ver = m.get("prev_version")
            if not ver:
                match = re.search(
                    r"sing-box version (1\.14\.\d+)\b", common.run(p, "version").stdout
                )
                common.req(match, "无法识别旧核心版本。")
                ver = match[1]
        else:
            environment.verify_tools()
            ver = download.fetch_binary(p)
            common.req(
                tuple(map(int, ver.split(".")))
                >= tuple(map(int, m["version"].lstrip("v").split("."))),
                "拒绝自动降级。",
            )
        h = storage.digest(p)
        if h == m["core"]:
            common.note("ok", "核心已经是该版本 " + ver)
            return
        config.checkcfg(context.paths.root / storage.current() / "config.json", p)
        m.update(prev=m["core"], prev_version=m["version"], version=ver, core=h)
        replace_program("core", p, m)
    common.note("ok", "当前核心版本 " + ver)


def regmeta(ver, root):
    return dict(
        version=ver,
        manager_version=context.VERSION,
        core=storage.digest(root / "core"),
        manager=storage.digest(root / "manager"),
    )


def install(local_port=10808):
    environment.verify_tools()
    system.conflicts()
    system.socket_free(local_port)
    common.req(not os.path.lexists(context.paths.root), "已安装或目录已存在，未覆盖。")
    common.req(not os.path.lexists(context.paths.unit), "同名 systemd 单元已存在，未改动。")
    u = system.ctl("show", "-p", "LoadState", "--value", context.paths.unit.name, check=False)
    common.req(u.stdout.strip() == "not-found", "已存在同名单元或无法判断归属。")
    storage.trusted(context.paths.root.parent, "dir")
    with tempfile.TemporaryDirectory(prefix=".dz-sb-install-", dir=context.paths.root.parent) as d:
        work = Path(d) / "app"
        work.mkdir(mode=0o700)
        print(common.paint("【2/5】下载并校验官方 1.14.x 核心…", "accent"), flush=True)
        p = work / "core"
        ver = download.fetch_binary(p)
        print(common.paint("【3/5】校验初始配置并注册 systemd 服务…", "accent"), flush=True)
        storage.put(work / "manager", context.distribution().read_bytes(), 0o700)
        storage.put(work / "owner", storage.MARK)
        generation = config.stage(dict(config.empty(), port=local_port), p, root=work)
        storage.put(work / "current", generation)
        storage.put(work / "meta", storage.js(regmeta(ver, work)))
        common.req(not os.path.lexists(context.paths.root), "安装目录被并发占用。")
        work.rename(context.paths.root)
        storage.syncdir(context.paths.root.parent)
        created = None
        try:
            fd = os.open(
                context.paths.unit, os.O_EXCL | os.O_CREAT | os.O_WRONLY | os.O_NOFOLLOW, 0o644
            )
            created = os.fstat(fd)
            with os.fdopen(fd, "w") as f:
                f.write(storage.unit())
                f.flush()
                os.fsync(f.fileno())
            storage.syncdir(context.paths.unit.parent)
            system.ctl("daemon-reload")
            system.owned_service()
        except BaseException:
            # Only undo files whose current content identifies this exact unit.
            if (
                created
                and context.paths.unit.is_file()
                and os.path.samestat(created, context.paths.unit.lstat())
                and context.paths.unit.read_text() == storage.unit()
            ):
                context.paths.unit.unlink()
                system.ctl("daemon-reload", check=False)
            context.paths.root.rename(work)
            raise
    common.note("ok", "核心 " + ver + " 已安装。尚未启动；下一步添加节点。")


def inventory():
    storage.owned()
    files = []
    dirs = []
    allow = {
        "core",
        "core.prev",
        "manager",
        "meta",
        "owner",
        "current",
        "confirmed",
        "pending",
        "health",
        "snapshot",
    }
    for x in context.paths.root.iterdir():
        if x.name in allow:
            storage.trusted(x)
            files.append(x)
        elif re.fullmatch(storage.GEN, x.name):
            files += storage.genfiles(x)
            dirs.append(x)
        else:
            raise ValueError("存在未知文件；未删除。请先人工核对目录。")
    meta = json.loads(storage.safeget(context.paths.root / "meta"))
    common.req(
        meta["core"] == storage.digest(context.paths.root / "core")
        and meta["manager"] == storage.digest(context.paths.root / "manager")
        and (
            not (context.paths.root / "core.prev").exists()
            or meta.get("prev") == storage.digest(context.paths.root / "core.prev")
        ),
        "发现非管理核心/脚本文件，拒绝删除。",
    )
    return files, dirs


def uninstall():
    files, dirs = inventory()
    system.owned_service()
    storage.no_pending()
    stat0 = system.ctl("is-enabled", context.paths.unit.name, check=False).stdout.strip()
    common.req(stat0 in ("enabled", "disabled"), "单元的启用状态异常，未删除。")
    if system.active():
        system.ctl("stop", context.paths.unit.name)
    common.req(not system.active(), "服务未停止，未删除。")
    if stat0 == "enabled":
        system.ctl("disable", context.paths.unit.name)
    context.paths.unit.unlink()
    storage.syncdir(context.paths.unit.parent)
    system.ctl("daemon-reload")
    for x in files:
        x.unlink()
    for d in dirs:
        d.rmdir()
    context.paths.root.rmdir()
    common.note(
        "ok", "已卸载专属单元、核心、节点和本工具备份；未删除系统 sing-box、APT 源或防火墙规则。"
    )
