"""Owned files, version pointers and validated configuration history."""

import contextlib
import fcntl
import hashlib
import json
import os
import re
import stat
import tempfile
from pathlib import Path

from dzsb import common, context

MARK = "dz-sb-client format 1\n"
GEN = r"g-[0-9a-f]{16}"

HISTORY_LIMIT = 5


def trusted(p, kind="file"):
    st = p.lstat()
    common.req(
        st.st_uid == context.paths.owner
        and not st.st_mode & 0o022
        and (stat.S_ISREG(st.st_mode) if kind == "file" else stat.S_ISDIR(st.st_mode)),
        "文件归属、权限或类型异常，拒绝操作。",
    )


def safeget(p):
    trusted(p)
    return p.read_text()


def syncdir(p):
    fd = os.open(p, os.O_RDONLY | os.O_DIRECTORY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def put(p, v, mode=0o600):
    fd, path = tempfile.mkstemp(prefix=".write-", dir=p.parent)
    try:
        with os.fdopen(fd, "wb") as f:
            os.fchmod(f.fileno(), mode)
            f.write(v.encode() if isinstance(v, str) else v)
            f.flush()
            os.fsync(f.fileno())
        os.replace(path, p)
        syncdir(p.parent)
    finally:
        Path(path).unlink(missing_ok=True)


def js(v):
    return json.dumps(v, ensure_ascii=False, indent=2) + "\n"


def unit():
    return "[Unit]\nDescription=DZ managed sing-box client\nAfter=network-online.target\nWants=network-online.target\n[Service]\nType=simple\nExecStart=/opt/dz-sb-client/manager --serve\nUser=root\nUMask=0077\nNoNewPrivileges=yes\nCapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_RAW\nProtectSystem=strict\nProtectHome=yes\nPrivateTmp=yes\nProtectKernelTunables=yes\nProtectControlGroups=yes\nStandardOutput=null\nStandardError=null\nRestart=no\n[Install]\nWantedBy=multi-user.target\n"


def owned():
    trusted(context.paths.root, "dir")
    common.req(
        context.paths.root.stat().st_mode & 0o077 == 0
        and safeget(context.paths.root / "owner") == MARK
        and safeget(context.paths.unit) == unit(),
        "未安装、服务已被修改或非本工具所有。",
    )


def validgen(g):
    common.req(re.fullmatch(GEN, g), "无效配置版本。")
    return g


def current():
    return validgen(safeget(context.paths.root / "current").strip())


def select(g):
    put(context.paths.root / "current", validgen(g))


def readstate(g=None):
    p = context.paths.root / (g or current())
    trusted(p, "dir")
    return json.loads(safeget(p / "state"))


def boot():
    return Path("/proc/sys/kernel/random/boot_id").read_text().strip()


def pending():
    return (
        json.loads(safeget(context.paths.root / "pending"))
        if (context.paths.root / "pending").exists()
        else None
    )


def no_pending():
    common.req(not pending(), "TUN 试用中，请从新 SSH 连接确认或执行 --local。")


def digest(p):
    h = hashlib.sha256()
    with p.open("rb") as f:
        while True:
            b = f.read(1048576)
            if not b:
                break
            h.update(b)
    return h.hexdigest()


def genfiles(g):
    trusted(g, "dir")
    expected = {"state", "config.json", "seal"}
    common.req(set(x.name for x in g.iterdir()) == expected, "配置版本内有非管理文件。")
    for x in expected:
        trusted(g / x)
    common.req(
        safeget(g / "seal")
        == hashlib.sha256(
            (g / "state").read_bytes() + (g / "config.json").read_bytes()
        ).hexdigest(),
        "发现手工编辑的配置版本，不删除。",
    )
    return [g / x for x in expected]


@contextlib.contextmanager
def lock():
    f = context.paths.lock
    fd = os.open(f, os.O_NOFOLLOW | os.O_CREAT | os.O_RDWR, 0o600)
    try:
        s = os.fstat(fd)
        common.req(
            stat.S_ISREG(s.st_mode) and s.st_uid == context.paths.owner and not s.st_mode & 0o077,
            "管理锁归属异常。",
        )
        # Do not prompt while holding this lock: the rollback timer needs it too.
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        os.close(fd)


def history():
    return sorted(
        (p for p in context.paths.root.iterdir() if re.fullmatch(GEN, p.name)),
        key=lambda p: p.lstat().st_mtime_ns,
        reverse=True,
    )


def prune_history(limit=HISTORY_LIMIT):
    # A pinned snapshot, the live generation and its recovery targets always win.
    try:
        keep = {current()}
        if (context.paths.root / "snapshot").exists():
            keep.add(validgen(safeget(context.paths.root / "snapshot").strip()))
        r = pending()
        if r:
            keep.update((r["old"], r["new"]))
        s = readstate()
        if s["mode"] != "local":
            keep.add(validgen(s["fallback"]))
        others = [p for p in history() if p.name not in keep]
        for p in others[limit:]:
            for f in genfiles(p):
                f.unlink()
            p.rmdir()
    except (OSError, ValueError, KeyError):
        common.note("warn", "历史清理未完成，已跳过异常文件。请检查安装目录。")
