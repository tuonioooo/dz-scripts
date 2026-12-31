"""Status, menu routing and terminal refresh."""

import json
import os
import sys
import time

from dzsb import (
    changes,
    common,
    config,
    context,
    diagnostics,
    environment,
    node_menu,
    operations,
    prompts,
    storage,
    system,
)
from dzsb.tun import recovery


def status():
    system.owned_service()
    s = config.effective(storage.readstate())
    meta = json.loads(storage.safeget(context.paths.root / "meta"))
    state = system.ctl("is-active", context.paths.unit.name, check=False).stdout.strip()
    enabled = system.ctl("is-enabled", context.paths.unit.name, check=False).stdout.strip()
    r = storage.pending()
    if r and r["boot"] != storage.boot():
        r = None
    return dict(
        s=s,
        v=meta["version"],
        mgr=meta.get("manager_version", "旧版"),
        state=state,
        enabled=enabled,
        health=diagnostics.last_test(),
        trial=r,
    )


def panel(data=None, options=True):
    w = common.cols()
    rule = "─" * w

    def line(t, k="txt"):
        print(common.paint(t, k))

    line("DZ / SING-BOX v" + context.VERSION + " · 原生部署", "accent")
    if not data:
        line("未安装   ·   本机应用代理优先", "warn")
        if options:
            print(rule)
            for key, label in (("1", "安装客户端"), ("2", "环境检查"), ("3", "使用说明"), ("0", "退出")):
                prompts.option(key, label, "1")
        return
    s = data["s"]
    ev = data["state"]
    enabled = {"enabled": "已开启", "disabled": "已关闭"}.get(
        data["enabled"], data["enabled"] or "未知"
    )
    service_text = {
        "active": "运行中",
        "inactive": "已停止",
        "failed": "启动失败",
        "activating": "启动中",
        "deactivating": "停止中",
    }.get(ev, ev or "未知")
    line(f"核心 {data['v']}    已安装管理器 {data['mgr']}")
    line(
        f"服务 {service_text}    开机自启 {enabled}",
        "ok" if ev == "active" else ("bad" if ev == "failed" else "warn"),
    )
    mode = {"local": "本地应用代理", "split": "TUN 指定网段", "global": "TUN 全局"}[s["mode"]]
    line(f"节点 {s['selected'] or '未选中'}  /  共 {len(s['nodes'])} 个")
    if s["selected"]:
        line("协议 " + node_menu.protocol(s["nodes"][s["selected"]]))
    line(f"{mode} · HTTP / SOCKS5 127.0.0.1:{s['port']}")
    msg, key = data["health"]
    line("最近测试  " + msg, key)
    print(rule)
    if data["trial"]:
        r = data["trial"]
        left = max(0, int(r["deadline"] - time.monotonic())) if r["boot"] == storage.boot() else 0
        line(f"TUN 等待独立 SSH 确认，剩余约 {left} 秒", "warn")
        print("请关闭 SSH 连接复用，新建同一来源 IP 的连接执行")
        print(
            "sudo --preserve-env=SSH_CONNECTION "
            + str(context.paths.root / "manager")
            + " --confirm"
        )
        if options:
            prompts.option("1", "刷新")
            prompts.option("2", "立即回退")
            prompts.option("0", "退出（定时器继续）")
    elif options:
        labels = ("安装与更新", "添加节点", "节点管理 / 切换", "本地代理端口",
                  "代理模式 / TUN", "服务 / 开机自启", "代理测试与诊断", "服务日志",
                  "卸载客户端", "配置快照与恢复", "使用说明", "订阅文件 / 批量操作")
        for index, label in enumerate(labels, 1):
            prompts.option(str(index), label, danger=index == 9)
        prompts.option("0", "退出菜单")


def dispatch(k, data):
    if not data:
        if k == "1":
            operations.setup()
        elif k == "2":
            environment.preflight()
        elif k == "3":
            operations.usage(config.empty())
        else:
            common.note("warn", "请先选择 1 安装客户端。")
        return
    if data["trial"]:
        if k == "2":
            recovery.recover()
        return
    if k == "12":
        changes.local_state()
        if prompts.choose("订阅与批量操作", ("本地订阅文件", "批量删除")) == "1":
            node_menu.import_bundle()
        else:
            node_menu.bulk_remove()
        return
    if k == "6":
        a = prompts.choose("服务管理", ("启动", "停止", "重启", "开机自启", "取消自启"))
        operations.service_action(
            {"1": "start", "2": "stop", "3": "restart", "4": "enable", "5": "disable"}[a]
        )
        return
    actions = {
        "1": operations.updates,
        "2": node_menu.add_nodes,
        "3": node_menu.nodes_menu,
        "4": node_menu.port_menu,
        "5": operations.tun_menu,
        "7": operations.test_menu,
        "8": operations.logs,
        "9": operations.remove_menu,
        "10": operations.backups,
        "11": lambda: operations.usage(data["s"]),
    }
    common.req(k in actions, "请输入菜单上的数字。")
    actions[k]()


def recovery_menu():
    print(
        "未能正常读取安装状态。保留原文件，请检查 "
        + str(context.paths.root)
        + " 与 "
        + str(context.paths.unit)
    )
    try:
        k = prompts.choose("恢复操作", ("重试", "环境检查", "系统服务日志", "紧急回退"), back="退出")
    except common.Cancel:
        raise common.Leave() from None
    if k == "2":
        environment.preflight()
    if k == "3":
        operations.logs()
    if k == "4":
        recovery.recover()
    return k == "1"


def interactive():
    import select as io_select

    while True:
        try:
            if sys.stdout.isatty() and os.environ.get("TERM", "dumb") != "dumb":
                print("\033[2J\033[H", end="")
            try:
                data = None
                if os.path.lexists(context.paths.root):
                    storage.owned()
                    r = storage.pending()
                    stale = r and (r["boot"] != storage.boot() or time.monotonic() >= r["deadline"])
                    configured = storage.readstate()
                    if stale or (
                        not r
                        and configured["mode"] != "local"
                        and configured.get("boot") != storage.boot()
                    ):
                        with storage.lock():
                            system.owned_service()
                            recovery.reconcile()
                    data = status()
                panel(data)
            except common.FAILURES as exc:
                common.error(exc)
                if recovery_menu():
                    continue
            else:
                if data and data["trial"]:
                    print(common.paint("请选择：", "prompt"), end="", flush=True)
                    if not io_select.select([sys.stdin], [], [], 1)[0]:
                        continue
                    k = input().strip()
                else:
                    k = input(common.paint("请选择：" if data else "请选择 [1]：", "prompt")).strip()
                    if not data and not k:
                        k = "1"
                if k == "0":
                    return
                if not k:
                    continue
                try:
                    dispatch(k, data)
                except common.Cancel:
                    continue
                except KeyboardInterrupt:
                    common.note("warn", "操作中断，请核对当前状态。")
                if (data and data["trial"]) or (context.paths.root / "pending").exists():
                    continue
        except common.FAILURES as exc:
            common.error(exc)
        except common.Cancel:
            continue
        try:
            input("\n按回车返回菜单…")
        except KeyboardInterrupt:
            pass
