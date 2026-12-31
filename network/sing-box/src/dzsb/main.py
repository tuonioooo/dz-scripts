"""Command-line entry and exit codes."""

import os
import re
import sys
from pathlib import Path

from dzsb import common, config, context, environment, storage, system
from dzsb.tun import recovery


def main():
    os.environ["PATH"] = "/usr/sbin:/usr/bin:/sbin:/bin"
    os.umask(0o077)
    os.environ["LC_ALL"] = "C"
    args = sys.argv[1:]
    if len(args) == 2 and args[0] == "--container-edit":
        from dzsb import docker_ui

        return docker_ui.run(args[1])
    if args == ["--version"]:
        print(context.VERSION)
        return
    if args == ["--preview"]:
        from dzsb import dashboard

        s = config.empty()
        s.update(
            selected="示例节点", nodes={"示例节点": {"type": "vless", "tls": {"enabled": True}}}
        )
        dashboard.panel(
            dict(
                s=s,
                v="1.14.x (示例)",
                mgr=context.VERSION,
                state="active",
                enabled="disabled",
                health=("未测试", "dim"),
                trial=None,
            )
        )
        return
    if args in (["--help"], ["-h"]):
        print(f"""原生部署 --native · Debian / Ubuntu · systemd · amd64 / arm64 · Python 3.9+
Docker 部署  sudo bash dz-singbox.sh --docker --help
首次安装或从本地新版脚本升级管理器   sudo bash dz-singbox.sh
交互管理   sudo {str(context.paths.root / "manager")}
SSH 下使用 TUN   sudo --preserve-env=SSH_CONNECTION {str(context.paths.root / "manager")}
免安装   --preview  --version  --help  --check
管理     --status  --start  --stop  --restart  --enable  --disable
测试     --test（经本地 SOCKS5 请求 https://example.com/）
回退     --local    新 SSH 确认试用   --confirm
菜单输入 0 返回。节点资料仅接受交互终端输入。""")
        return
    if args == ["--serve"]:
        recovery.serve()
        return
    if args == ["--check"]:
        missing = environment.preflight()
        common.req(
            not missing and sys.version_info >= (3, 9) and Path("/run/systemd/system").is_dir(),
            "安装条件未满足。",
        )
        return
    if not args:
        common.req(sys.stdin.isatty(), "请从交互终端运行。无人值守查询请使用 --status。")
    environment.deps()
    if not args:
        from dzsb import dashboard

        dashboard.interactive()
        return
    if len(args) == 2 and args[0] == "--rollback" and re.fullmatch("[0-9a-f]{16}", args[1]):
        with storage.lock():
            recovery.rollback(args[1])
        return
    common.req(len(args) == 1, "无效参数，见 --help。")
    if args == ["--status"]:
        from dzsb import dashboard
    if not os.path.lexists(context.paths.root):
        if args == ["--status"]:
            dashboard.panel(None, False)
        raise ValueError("未安装，请先执行 sudo bash dz-singbox.sh。")
    cmd = args[0]
    if cmd == "--status":
        dashboard.panel(dashboard.status(), False)
    elif cmd == "--local":
        recovery.recover()
    elif cmd == "--confirm":
        from dzsb.tun import trial

        with storage.lock():
            trial.confirm()
    elif cmd == "--test":
        from dzsb import diagnostics

        diagnostics.proxy_test()
    elif cmd in ("--start", "--stop", "--restart", "--enable", "--disable"):
        with storage.lock():
            system.owned_service()
            recovery.reconcile()
        from dzsb import operations

        operations.service_action(cmd[2:])
    else:
        raise ValueError("无效参数，见 --help。")


def entry():
    try:
        main()
    except common.Leave:
        pass
    except EOFError:
        print("\n已退出。")
    except KeyboardInterrupt:
        print("\n已中断，请核对当前状态。")
        sys.exit(130)
    except common.FAILURES as exc:
        common.error(exc)
        sys.exit(1)


if __name__ == "__main__":
    entry()
