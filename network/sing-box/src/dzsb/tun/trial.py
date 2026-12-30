"""Time-limited TUN activation and second-session confirmation."""

import ipaddress
import secrets
import time

from dzsb import common, config, context, storage, system
from dzsb.tun import probe, recovery


def system_guard(name):
    return common.run(
        "systemd-run",
        "--quiet",
        "--collect",
        "--unit=dz-sb-rb-" + name,
        "--on-active=120s",
        "--timer-property=AccuracySec=1s",
        str(context.paths.root / "manager"),
        "--rollback",
        name,
    )


def change_tun(mode, include, verified):
    system.owned_service()
    storage.no_pending()
    s = storage.readstate()
    config.local_required(s)
    common.req(system.active() and s["selected"], "须先启动并验证本地代理。")
    common.req(system.instance() == verified, "测试后服务或配置发生变化，请重新验证。")
    sess, dev, lit, exc = probe.tun_probe(s["nodes"][s["selected"]])
    probe.check_split(include, exc)
    old = storage.current()
    if s["mode"] != "local":
        old = config.stage(config.localize(s))
        storage.select(old)
    s.update(mode=mode, include=include, exclude=exc, lit=lit, boot=storage.boot(), fallback=old)
    s["probes"] = probe.tun_targets(s)
    new = config.stage(s)
    ident = secrets.token_hex(8)
    rec = dict(
        old=old,
        new=new,
        id=ident,
        deadline=time.monotonic() + 120,
        boot=storage.boot(),
        session=sess,
        dev=dev,
    )
    storage.put(context.paths.root / "pending", storage.js(rec))
    try:
        system_guard(ident)
        common.req(
            system.ctl(
                "is-active", "--quiet", "dz-sb-rb-" + ident + ".timer", check=False
            ).returncode
            == 0,
            "独立回退定时器未生效。",
        )
        storage.select(new)
        system.restart_verify()
        probe.verify_tun_path(s)
        common.req(
            probe.ipj(
                str(ipaddress.ip_address(sess["peer"]).version), "route", "get", sess["peer"]
            )[0].get("dev")
            == dev,
            "管理路由已变化。",
        )
    except BaseException:
        recovery.rollback(ident)
        raise
    common.note(
        "warn",
        f"试用已开启。剩余约 {max(0, int(rec['deadline'] - time.monotonic()))} 秒。请从同一管理 IP 新开 SSH 连接（关闭连接复用）执行：",
    )
    print("sudo --preserve-env=SSH_CONNECTION /opt/dz-sb-client/manager --confirm")


def confirm():
    system.owned_service()
    r = storage.pending()
    common.req(
        r
        and r["boot"] == storage.boot()
        and time.monotonic() < r["deadline"]
        and storage.current() == r["new"]
        and system.active(),
        "没有有效的 TUN 试用，或已经回退。",
    )
    sess = probe.ssh_session()
    a = r["session"]
    common.req(
        sess
        and all(sess[k] == a[k] for k in ("host", "ssh", "peer"))
        and [sess["peer"], sess["port"]] not in a["existing"],
        "必须从试用后新建的独立 SSH 连接确认。",
    )
    common.req(
        probe.ipj(str(ipaddress.ip_address(sess["peer"]).version), "route", "get", sess["peer"])[
            0
        ].get("dev")
        == r["dev"],
        "管理路由不符合直连预期。",
    )
    try:
        probe.verify_tun_path(storage.readstate())
    except BaseException:
        recovery.rollback(r["id"])
        raise
    storage.put(context.paths.root / "confirmed", r["new"])
    (context.paths.root / "pending").unlink()
    storage.prune_history()
    common.note("ok", "已确认。重启主机仍回到本地代理；可随时 --local。")
