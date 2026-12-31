"""Interactive setup, updates, service commands, history and diagnostics."""

import subprocess
import time
from pathlib import Path

from dzsb import (
    changes,
    common,
    config,
    context,
    diagnostics,
    environment,
    installer,
    node_menu,
    prompts,
    storage,
    system,
)
from dzsb.tun import probe, recovery, trial


def backups():
    changes.local_state()
    snap = (
        storage.safeget(context.paths.root / "snapshot").strip()
        if (context.paths.root / "snapshot").exists()
        else None
    )
    print("本机快照：" + ("已保存" if snap else "无") + "。快照和历史包含节点凭据。")
    k = prompts.choose("配置快照", ("保存快照", "恢复版本", "清理历史", "删除快照"))
    if k == "1":
        if snap:
            prompts.confirm_word("覆盖已有快照", "SAVE")
        with storage.lock():
            changes.local_state()
            storage.genfiles(context.paths.root / storage.current())
            storage.put(context.paths.root / "snapshot", storage.current())
        common.note("ok", "已固定当前配置，卸载时会一并删除。")
    if k == "2":
        old = storage.current()
        paths = [
            p
            for p in storage.history()
            if p.name != old and storage.readstate(p.name)["mode"] == "local"
        ]
        common.req(paths, "暂无其他本地配置。")
        for i, p in enumerate(paths, 1):
            t = storage.readstate(p.name)
            print(
                i,
                time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(p.stat().st_mtime)),
                len(t["nodes"]),
                "个节点",
                t["port"],
                "[快照]" if p.name == snap else "",
            )
        path = paths[prompts.number(len(paths)) - 1]
        prompts.confirm_word("恢复将替换当前节点和端口，必要时重启服务", "RESTORE")
        with storage.lock():
            changes.local_state()
            common.req(old == storage.current(), "配置已变更，请重新选择。")
            storage.genfiles(path)
            target = storage.readstate(path.name)
            common.req(target["mode"] == "local", "仅支持恢复本地模式。")
            changes.apply(target)
        common.note("ok", "已恢复所选配置。")
    if k == "3":
        prompts.confirm_word("清理历史版本，保留当前配置及固定快照", "CLEAN")
        with storage.lock():
            changes.local_state()
            storage.prune_history(0)
    if k == "4":
        common.req(snap, "暂无快照。")
        prompts.confirm_word("取消固定快照，对应版本仍受历史保留规则管理", "DELETE")
        with storage.lock():
            changes.local_state()
            common.req(
                storage.safeget(context.paths.root / "snapshot").strip() == snap, "快照已变化。"
            )
            (context.paths.root / "snapshot").unlink()
        common.note("ok", "已取消固定。")


def test_menu():
    system.owned_service()
    s = storage.readstate()
    common.req(system.active(), "请先启动服务。")
    print("外网测试默认访问 https://example.com/，显示 HTTPS 请求总耗时。")
    k = prompts.choose("代理测试", ("本地监听", "SOCKS5", "HTTP", "自定网址", "综合检查"))
    if k in ("1", "5"):
        config.checkcfg(context.paths.root / storage.current() / "config.json")
        pid = system.running_owned()
        common.req(
            pid
            and f"pid={pid}," in common.run("ss", "-Hlnpt", f"sport = :{s['port']}").stdout
            and Path(f"/proc/{pid}/exe").samefile(context.paths.root / "core"),
            "本机监听进程不匹配。",
        )
        common.note("ok", f"核心配置及本机监听 127.0.0.1:{s['port']} 正常。")
    if k == "4":
        diagnostics.proxy_test(prompts.ask("HTTPS 地址："))
    if k in ("2", "5"):
        diagnostics.proxy_test()
    if k in ("3", "5"):
        diagnostics.proxy_test(scheme="http")


def usage(s):
    p = s["port"]
    print(f"""本机 HTTP    http://127.0.0.1:{p}
本机 SOCKS5  socks5h://127.0.0.1:{p}
本地模式仅影响显式使用代理的应用。一次性测试示例
curl -x socks5h://127.0.0.1:{p} https://example.com/
在自己的电脑上通过 SSH 转发（替换 user@server）
ssh -N -L 127.0.0.1:{p}:127.0.0.1:{p} user@server
再次管理   sudo {str(context.paths.root / "manager")}
查看状态   sudo {str(context.paths.root / "manager")} --status
紧急回退   sudo {str(context.paths.root / "manager")} --local""")


def service_action(action):
    with storage.lock():
        system.service(action)
        enabled = system.ctl("is-enabled", context.paths.unit.name, check=False).stdout.strip()
        live = system.active()
    messages = {
        "start": "本地监听已就绪",
        "restart": "已重启并验证本地监听",
        "stop": "服务已停止",
        "enable": "已开启开机自启",
        "disable": "已关闭开机自启",
    }
    common.note(
        "ok", messages[action] + f"。当前{'运行中' if live else '未运行'}，自启 {enabled}。"
    )
    if action in ("start", "restart"):
        print("本地监听通过，远端连通性请用代理测试确认。")
        usage(storage.readstate())


def setup():
    prompts.heading("【1/5】检查 Debian / Ubuntu 环境")
    print("安装目标", context.paths.root)
    missing = environment.preflight()
    if missing:
        print("以下操作会修改系统软件包，仅在确认后执行。")
        if not prompts.yes("通过 apt-get 安装以上缺失依赖？"):
            raise common.Cancel()
        r = subprocess.run(["/usr/bin/apt-get", "install", *missing])
        common.req(not r.returncode, "安装依赖未完成，请检查 apt 源和系统包状态。")
        environment.verify_tools()
    p = node_menu.pick_port(10808)
    print(f"将安装独立核心、管理器与 systemd 单元，仅监听 127.0.0.1:{p}。不会启用 TUN。")
    if not prompts.yes("继续安装？"):
        raise common.Cancel()
    with storage.lock():
        installer.install(p)
    print("再次管理  sudo " + str(context.paths.root / "manager"))
    prompts.heading("【4/5】添加代理节点")
    if not prompts.yes("立即添加节点？", True):
        return
    node_menu.add_nodes()
    prompts.heading("【5/5】启动与测试")
    if prompts.yes("启动并验证本地监听？", True):
        service_action("start")
    if prompts.yes("开启开机自启？"):
        service_action("enable")
    if system.active() and prompts.yes("通过代理请求 https://example.com/ 进行测试？"):
        diagnostics.proxy_test()
    common.note("ok", "向导完成，可随时从主菜单修改。")


def updates():
    changes.local_state()
    m = installer.checked_meta()
    print(
        f"核心 {m['version']}，管理器 {m.get('manager_version', '旧版')}，当前运行脚本 {context.VERSION}"
    )
    print("核心仅更新至兼容的 1.14.x。管理器从当前运行的本地脚本更新。")
    k = prompts.choose("安装与更新", ("更新核心", "更新管理器", "回退核心", "环境检查"))
    if k == "4":
        environment.preflight()
        return
    if k == "2":
        if storage.digest(context.distribution()) == m["manager"]:
            print("管理器与当前脚本一致。升级时请用 sudo bash 运行可信新版脚本。")
            return
        prompts.confirm_word("使用当前脚本替换已安装管理器", "UPDATE")
        with storage.lock():
            installer.update_manager()
    else:
        if k == "3":
            prompts.confirm_word("切换到上一核心，运行中的服务将重启", "ROLLBACK")
        elif not prompts.yes("下载并验证官方核心，有更新时将重启运行中的服务，继续？"):
            return
        with storage.lock():
            installer.change_core(k == "3")


def tun_menu():
    s = storage.readstate()
    if s["mode"] != "local":
        if prompts.yes("切回本地代理并重启运行中的服务？"):
            recovery.recover()
        return
    print("当前为本地应用代理。TUN 仅适用于有带外控制台的专用客户端主机。")
    m = prompts.choose("代理模式", ("TUN 指定网段", "TUN 全局"), start=2)
    common.req(system.active() and s["selected"], "请先添加节点并启动服务。")
    common.req(
        probe.ssh_session(),
        "无法验证 SSH。请用 sudo --preserve-env=SSH_CONNECTION "
        + str(context.paths.root / "manager")
        + " 登录管理。",
    )
    lst = prompts.field("分流 CIDR，以逗号分隔：", config.cidrs) if m == "2" else []
    common.note(
        "warn",
        "TUN 改变本机路由，可能导致 SSH 断开。公网入站业务、容器、网关和多网卡策略主机请勿启用。",
    )
    print("管理连接、局域网、节点及已识别的 DNS 等会排除。仅本次开机有效。")
    print("需要在 120 秒内从同一来源 IP 新建不复用的 SSH 连接确认，否则回退。")
    print("紧急回退  sudo " + str(context.paths.root / "manager") + " --local")
    prompts.confirm_word("已验证云厂商串行或 VNC 控制台可登录", "CONSOLE")
    key = diagnostics.proxy_test(
        prompts.ask("先经代理验证 HTTPS 地址 [https://example.com/]：") or "https://example.com/"
    )
    expiry = time.monotonic() + 90
    prompts.confirm_word("开始 TUN 试用", "ENABLE TUN")
    with storage.lock():
        common.req(time.monotonic() < expiry, "测试已过期，请重新验证。")
        trial.change_tun("split" if m == "2" else "global", lst, key)


def logs():
    system.owned_service()
    r = common.run(
        "journalctl",
        "--no-pager",
        "--output=short-iso",
        "-n",
        "25",
        "-u",
        context.paths.unit.name,
        "_PID=1",
    )
    print("仅显示 systemd 生命周期记录。核心访问日志已禁用。")
    print(r.stdout.strip() or "暂无记录。")


def remove_menu():
    storage.no_pending()
    old = storage.current()
    print(
        f"将删除专属核心、服务、管理器、{len(storage.readstate()['nodes'])} 个节点及 {len(storage.history())} 个配置版本（含快照）。"
    )
    prompts.confirm_word("卸载后无法恢复", "UNINSTALL")
    with storage.lock():
        common.req(storage.current() == old, "配置已经变更，请重新确认。")
        installer.uninstall()
    raise common.Leave()
