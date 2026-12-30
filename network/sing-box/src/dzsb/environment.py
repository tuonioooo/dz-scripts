"""Supported platforms, dependency and privilege checks."""

import os
import re
import shutil
import sys
from pathlib import Path

from dzsb import common, context, system

PACKAGES = {
    "curl": "curl",
    "gpg": "gnupg",
    "dpkg": "dpkg",
    "dpkg-deb": "dpkg",
    "systemctl": "systemd",
    "systemd-run": "systemd",
    "journalctl": "systemd",
    "pgrep": "procps",
    "ip": "iproute2",
    "ss": "iproute2",
}


def missing_packages():
    missing = {pkg for name, pkg in PACKAGES.items() if not shutil.which(name)}
    if not Path("/etc/ssl/certs/ca-certificates.crt").is_file():
        missing.add("ca-certificates")
    return sorted(missing)


def verify_tools():
    missing = missing_packages()
    common.req(not missing, "缺少依赖，请执行 sudo apt-get install " + " ".join(missing))


def deps():
    common.req(sys.version_info >= (3, 9), "需要 Python 3.9 或更高版本。")
    common.req(os.geteuid() == 0, "请使用 sudo bash dz-singbox.sh，预览可免 sudo。")
    raw = Path("/etc/os-release").read_text()
    common.req(
        re.search(r'^ID=["\']?(debian|ubuntu)["\']?$', raw, re.M)
        and Path("/run/systemd/system").is_dir(),
        "仅支持使用 systemd 的 Debian/Ubuntu 主机。",
    )


def preflight():
    from dzsb import download

    osinfo = Path("/etc/os-release").read_text().splitlines()
    name = next(
        (line.split("=", 1)[1].strip('"') for line in osinfo if line.startswith("PRETTY_NAME=")),
        "Linux",
    )
    print(f"{name} · {os.uname().machine} · Python {sys.version.split()[0]}")
    print(
        "权限",
        "root" if os.geteuid() == 0 else "需 sudo",
        " / systemd",
        "可用" if Path("/run/systemd/system").is_dir() else "未发现",
    )
    missing = missing_packages()
    if missing:
        common.note("warn", "缺少依赖，建议 sudo apt-get install " + " ".join(missing))
    else:
        common.note("ok", "安装工具齐全。")
    if shutil.which("dpkg"):
        common.note("ok", "软件包架构 " + download.package_arch())
    if not os.path.lexists(context.paths.root):
        try:
            system.socket_free(10808)
        except ValueError as e:
            common.note("warn", str(e))
        else:
            common.note("ok", "默认端口 10808 当前可用。")
    if not missing and Path("/run/systemd/system").is_dir():
        system.conflicts()
        common.note("ok", "未检测到脚本所列的代理服务冲突。")
    print("网络与签名在下载时校验。TUN 需要可用的独立控制台及 SSH_CONNECTION。")
    return missing
