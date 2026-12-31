"""Errors, terminal messages and subprocess handling."""

import json
import os
import shutil
import subprocess
import sys
import unicodedata
from pathlib import Path


class Cancel(Exception):
    pass


class Leave(Exception):
    pass


def req(b, msg):
    if not b:
        raise ValueError(msg)


def run(*args, check=True, timeout=18):
    try:
        r = subprocess.run(
            [str(x) for x in args],
            capture_output=True,
            text=True,
            errors="replace",
            timeout=timeout,
        )
    except (OSError, subprocess.TimeoutExpired):
        raise ValueError("系统工具不可用或超时，请检查依赖与服务状态。") from None
    if check and r.returncode:
        tool = Path(str(args[0])).name
        if len(args) > 1 and args[1] == "check":
            raise ValueError("核心未通过配置校验，请检查协议、传输参数及核心版本。")
        hint = {
            "systemctl": "请检查服务状态和 systemd 权限。",
            "ip": "请检查 iproute2 与路由。",
            "ss": "请检查 iproute2 和端口权限。",
            "systemd-run": "无法设置自动回退，请检查 systemd 定时器。",
        }
        raise ValueError(
            f"{tool} 执行失败（退出码 {r.returncode}）。" + hint.get(tool, "请检查依赖和权限。")
        )
    return r


def width(s):
    return sum(
        2 if unicodedata.east_asian_width(c) in ("W", "F") else 1
        for c in s
        if not unicodedata.combining(c)
    )


def clip(s, n):
    s = "".join(c for c in s if c.isprintable())
    if width(s) <= n:
        return s
    v = ""
    for c in s:
        if width(v + c + "~") > n:
            break
        v += c
    return v + "~"


def cols():
    return max(8, min(58, shutil.get_terminal_size((58, 24)).columns))


def colors():
    return (
        sys.stdout.isatty()
        and "NO_COLOR" not in os.environ
        and os.environ.get("TERM", "") != "dumb"
    )


def paint(s, key):
    c = {"accent": "96", "ok": "92", "warn": "93", "bad": "91", "dim": "90",
         "txt": "0", "number": "94", "prompt": "1;96"}[key]
    return "\x1b[" + c + "m" + s + "\x1b[0m" if colors() else s


def note(lev, s):
    prefix = {"warn": "[!] ", "bad": "[×] ", "ok": "[+] "}[lev]
    print(paint(prefix + s, lev))


FAILURES = (
    ValueError,
    RuntimeError,
    OSError,
    subprocess.SubprocessError,
    KeyError,
    TypeError,
    IndexError,
    AttributeError,
    OverflowError,
)


def error(exc):
    if isinstance(
        exc,
        (
            UnicodeError,
            json.JSONDecodeError,
            KeyError,
            TypeError,
            IndexError,
            AttributeError,
            OverflowError,
        ),
    ):
        note("bad", "状态文件或外部命令数据格式异常，请检查配置与系统版本。")
    elif isinstance(exc, FileNotFoundError):
        note("bad", "缺少必要文件，请检查安装目录、服务单元与系统依赖。")
    elif isinstance(exc, PermissionError):
        note("bad", "权限不足，请检查 sudo 和文件权限。")
    elif isinstance(exc, (OSError, subprocess.SubprocessError)):
        note("bad", "系统操作失败，请检查服务、磁盘、依赖和权限。")
    else:
        note("bad", str(exc))
