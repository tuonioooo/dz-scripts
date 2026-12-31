"""Run the same isolated behavior suite against the source or the release."""

import base64
import contextlib
import hashlib
import io
import json
import os
import pty
import runpy
import socket
import subprocess
import sys
import tempfile
import unittest
from contextlib import ExitStack
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "dz-singbox.sh"
if os.environ.get("DZSB_TEST_BUNDLE") == "1":
    runpy.run_path(str(SCRIPT))["load_client"]()
else:
    sys.path.insert(0, str(ROOT / "src"))

from dzsb import (
    changes,
    common,
    config,
    context,
    dashboard,
    diagnostics,
    download,
    environment,
    installer,
    node_menu,
    operations,
    prompts,
    protocols,
    storage,
    system,
)
from dzsb.tun import probe, recovery, trial

URL = "vless://00000000-0000-4000-8000-000000000001@demo.example:443?security=tls&type=tcp"


def vmess(**overrides):
    fields = dict(v="2", add="demo.example", id="00000000-0000-4000-8000-000000000001",
                  port="443", aid="0", net="ws", tls="tls", fp="chrome", insecure="0",
                  alpn="h2,http/1.1", ps="香港 01", path="/socket")
    fields.update(overrides)
    return "vmess://" + base64.b64encode(json.dumps(fields).encode()).decode()


class ImportFlow(unittest.TestCase):
    def test_vmess_ws_path_in_docker_config(self):
        from dzsb import docker_ui

        token = "00000000-0000-4000-8000-000000000001-ws"
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp)
            for raw in (token, "/" + token):
                screen = io.StringIO()
                with patch("builtins.input", side_effect=["", "", ""]), \
                        patch.object(prompts, "secret", side_effect=[vmess(path=raw)]), \
                        contextlib.redirect_stdout(screen):
                    docker_ui.prepare(path, "install")
                outbound = json.loads((path / "config.json").read_text())["outbounds"][0]
                self.assertEqual(outbound["transport"]["path"], "/" + token)
                self.assertNotIn(token, screen.getvalue())

    def test_ws_path_errors_explain_the_field_without_echoing_it(self):
        for raw, hint in (("wss://private.example/ws", "网址"), ("https://private.example", "网址"),
                          ("private path", "空白"), ("private\npath", "控制字符"),
                          ("private#fragment", "#"), ("private\\path", "反斜杠"),
                          ("private路径", "ASCII"), ("x" * 2048, "2048"), (123, "字符串")):
            with self.subTest(hint=hint), self.assertRaisesRegex(ValueError, "WebSocket.*" + hint) as err:
                protocols.parse_link(vmess(path=raw))
            self.assertNotIn("private", str(err.exception))
        for raw, expected in (("", "/"), ("/", "/"), ("x" * 2047, "/" + "x" * 2047),
                              ("dir/token?ed=2048", "/dir/token?ed=2048"),
                              ("/a%2Fb/X?x=1&y=2", "/a%2Fb/X?x=1&y=2")):
            self.assertEqual(protocols.parse_link(vmess(path=raw))["transport"]["path"], expected)

    def test_sensitive_remarks_never_become_suggested_names(self):
        for name, extra in (("private-token", {"path": "/private-token"}),
                            ("privateHost", {"host": "privateHost"}),
                            ("00000000", {})):
            node, remark = protocols.parse_named_link(vmess(ps=name, **extra))
            self.assertEqual(node_menu.suggested_name(remark, node, {"VMESS": node}), "VMESS-2")

    def test_bad_link_then_retry_and_rename_without_resetting_port(self):
        from dzsb import docker_ui

        screen = io.StringIO()
        with patch("builtins.input", side_effect=["12345", "", "3", "", "2", "HK", ""]), \
                patch.object(prompts, "secret", side_effect=[vmess(insecure="1"), vmess()]), \
                contextlib.redirect_stdout(screen):
            updated = docker_ui.edit(config.empty(), "install")
        self.assertEqual((updated["port"], updated["selected"]), (12345, "HK"))
        for label in ("insecure", "重新粘贴", "香港_01", "chrome", "HTTP"):
            self.assertIn(label, screen.getvalue())
        for secret in ("demo.example", "00000000", "/socket", vmess()):
            self.assertNotIn(secret, screen.getvalue())

    def test_menu_prints_all_options_together_then_prompts_again(self):
        screen = io.StringIO()
        with patch("builtins.input", side_effect=["bad", ""]) as entry, contextlib.redirect_stdout(screen):
            self.assertEqual(prompts.choose("选择方式", ("分享链接", "手动填写"), "1"), "1")
        self.assertIn("1. 分享链接（默认，回车即可）\n  2. 手动填写\n  0. 返回上一步", screen.getvalue())
        self.assertIn("请选择 [1]", entry.call_args.args[0])

    def test_tls_options_are_applied_without_disabling_verification(self):
        for flag in ("0", False, 0, "false"):
            node = protocols.parse_link(vmess(insecure=flag))
            self.assertEqual(node["tls"], dict(enabled=True, insecure=False,
                             utls=dict(enabled=True, fingerprint="chrome"),
                             alpn=["h2", "http/1.1"]))
        for field, value in (("insecure", "1"), ("insecure", True), ("insecure", 0.0),
                             ("fp", "bad-value"), ("alpn", ["h2", ""]), ("tls", "")):
            with self.assertRaisesRegex(ValueError, field) as err:
                protocols.parse_link(vmess(**{field: value}))
            self.assertNotIn("bad-value", str(err.exception))
        self.assertNotIn("alpn", protocols.parse_link(vmess(alpn=""))["tls"])


class DockerConfig(unittest.TestCase):
    def test_color_and_plain_tty(self):
        for disabled in (False, True):
            env = dict(os.environ, TERM="xterm-256color")
            env.pop("NO_COLOR", None)
            if disabled:
                env["NO_COLOR"] = "1"
            for cmd in (["sh", str(SCRIPT), "--native", "--preview"],
                        ["sh", str(SCRIPT), "--docker", "--preview"]):
                master, slave = pty.openpty()
                try:
                    subprocess.run(cmd, stdout=slave, env=env, check=True, timeout=5)
                    buf = os.read(master, 4096)
                    self.assertEqual(b"\x1b[" in buf, not disabled, cmd)
                finally:
                    os.close(slave)
                    os.close(master)

    def test_image_menu_retries_and_selects_available_default(self):
        shell = SCRIPT.read_text().split('""":"', 1)[1].split("# POSIX bootstrap", 1)[0]
        shell += """
set -eu
py311=python:3.11.12-slim-bookworm
py312=python:3.12.10-slim-bookworm
docker() {
    case "$1" in
        image) [ "$3" = "$py311" ] || [ "$BOTH" = yes ] ;;
        run) return 0 ;;
        *) exit 70 ;;
    esac
}
choose_image
echo "selected=$selected"
"""
        for both, version, default in (("yes", "3.12.10", 2), ("no", "3.11.12", 1)):
            r = subprocess.run(["sh", "-c", shell], text=True, input="99\n\n",
                               env=dict(os.environ, BOTH=both, NO_COLOR="1"), capture_output=True)
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertIn(f"请选择 [{default}]", r.stdout)
            self.assertIn("默认，回车即可", r.stdout)
            self.assertIn("selected=python:" + version, r.stdout)
            self.assertNotIn("\x1b", r.stdout)
        eof = subprocess.run(["sh", "-c", shell], input="", text=True, capture_output=True,
                             env=dict(os.environ, BOTH="yes"), timeout=5)
        self.assertEqual(eof.returncode, 130)

    def test_installed_manager_tracks_its_own_backend(self):
        with tempfile.TemporaryDirectory() as tmp:
            for backend, hint in [("dz-sb-docker", "1panel-network"), ("dz-sb-client", "systemd")]:
                folder = Path(tmp) / backend
                folder.mkdir()
                manager = folder / "manager"
                manager.write_text(SCRIPT.read_text().replace("=/opt/dz-sb-", f"={tmp}/dz-sb-"))
                manager.chmod(0o700)
                out = subprocess.check_output(["./manager", "--help"], cwd=folder, text=True)
                self.assertIn(hint, out)

    def test_docker_files_and_recovery(self):
        # Source just the host adapter. All paths are disposable, the Docker command
        # is a shell function, and the mock never connects to a daemon.
        adapter = (ROOT / "tools/terminal.sh").read_text() + (ROOT / "tools/docker.sh").read_text()
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp) / "client"
            home.mkdir(mode=0o700)
            prefix = adapter.replace("/opt/", tmp + "/")
            prefix += """
set -eu
umask 077
home=$1
admin=$(id -u)
project=dzsb-12345678901234567890123456789012
core=sample
py311=local
py312=other
docker() {
    case "$1" in
        ps) echo container ;;
        inspect) case "$3" in *Labels*) echo "${OWNER:-$project}" ;; *) echo running ;; esac ;;
        network) echo bridge ;;
        compose)
            echo compose >> "$home/operations"
            [ "$(cat "$home/current/port")" != 18080 ] ;;
        run) echo run >> "$home/operations" ;;
        *) exit 42 ;;
    esac
}
"""
            def execute(body, success=True, answer=None):
                r = subprocess.run(["sh", "-c", prefix + body, "test", str(home)],
                                   input=answer, capture_output=True, text=True)
                self.assertEqual(r.returncode == 0, success, r.stderr)
                return r.stderr

            # A setgid /opt propagates its special mode bit to new directories.
            Path(tmp).chmod(0o2700)
            execute("""
begin_stage
test "$(stat -c %a "$stage")" = 700
test "$(stat -c %a "$stage/current")" = 700
""")
            execute("""
echo "$project" > "$home/owner"
echo local > "$home/image"
touch "$home/manager"
compose_file > "$home/docker-compose.yml"
mkdir "$home/previous"
cd "$home/previous"
touch state summary config.json
echo 10808 > port
""")
            execute("owned_docker", False)
            execute("recover_docker")
            self.assertEqual((home / "operations").read_text(), "compose\nrun\n")
            execute("OWNER=other; owned_docker", False)
            execute("owned_docker")
            current = home / "current"
            failed = execute("""
edit_stage() {
    echo new > "$stage/current/config.json"
    echo 18080 > "$stage/current/port"
    echo changed > "$stage/current/summary"
}
docker_action port
""", False, "APPLY\n")
            self.assertIn("已恢复旧配置和容器", failed)
            self.assertEqual((current / "port").read_text().strip(), "10808")
            self.assertEqual((home / "operations").read_text(), "compose\nrun\ncompose\ncompose\nrun\n")
            self.assertFalse((home / "previous").exists())
            self.assertFalse(list(Path(tmp).glob(".dz-sb-stage.*")))
            (current / "unmanaged").touch()
            execute("owned_docker", False)
            (current / "unmanaged").unlink()
            current.rename(home / "outside")
            current.symlink_to(home / "outside")
            execute("owned_docker", False)
            self.assertTrue((current / "config.json").is_file())

    def test_docker_preflight_only_lists_supported_local_images(self):
        with tempfile.TemporaryDirectory() as tmp:
            fake = Path(tmp) / "docker"
            fake.write_text("""#!/bin/sh
case "$1 $2" in
    'info '*|'compose version') exit 0 ;;
    'network inspect') echo "${DRIVER:-bridge}" ;;
    'image inspect') [ "$3" = python:3.11.12-slim-bookworm ] ;;
    *) exit 42 ;;
esac
""")
            fake.chmod(0o700)
            env = dict(os.environ, PATH=tmp + ":/usr/bin:/bin")
            cmd = ["bash", str(SCRIPT), "--docker", "--check"]
            result = subprocess.run(cmd, env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("python:3.11.12-slim-bookworm", result.stdout)
            self.assertNotIn("python:3.12.10-slim-bookworm", result.stdout)
            result = subprocess.run(cmd, env=dict(env, DRIVER="host"), capture_output=True)
            self.assertNotEqual(result.returncode, 0)

    def test_shell_deployment_choice(self):
        def run(*args):
            return subprocess.run(["sh", str(SCRIPT), *args], capture_output=True, text=True)

        self.assertIn("1panel-network", run("--docker", "--help").stdout)
        self.assertIn("systemd", run("--native", "--help").stdout)
        self.assertEqual(run("--docker", "--version").stdout.strip(), context.VERSION)
        self.assertNotEqual(run("--docker", "--local").returncode, 0)

    def test_prepare_docker_install_and_edit(self):
        from dzsb import docker_ui

        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp)
            with patch("builtins.input", side_effect=["", "1", "2", "test1", "1"]), patch.object(
                prompts, "secret", return_value=URL
            ), contextlib.redirect_stdout(io.StringIO()) as screen:
                docker_ui.prepare(path, "install")
            self.assertNotIn("demo.example", screen.getvalue())
            self.assertNotIn("00000000", screen.getvalue())
            state = json.loads((path / "state").read_text())
            self.assertEqual(state["selected"], "test1")
            self.assertEqual(state["nodes"]["test1"], protocols.parse_link(URL))
            with patch("builtins.input", return_value="18080"), contextlib.redirect_stdout(screen):
                docker_ui.prepare(path, "port")
            core = json.loads((path / "config.json").read_text())
            self.assertEqual(core["inbounds"][0]["listen_port"], 18080)
            self.assertEqual(core["outbounds"][0]["server"], "demo.example")
            self.assertEqual((path / "state").stat().st_mode & 0o777, 0o600)
            self.assertNotIn("demo.example", (path / "summary").read_text())

    def test_shared_listener_is_opt_in(self):
        state = config.empty()
        self.assertEqual(config.render(state)["inbounds"][0]["listen"], "127.0.0.1")
        shared = config.render(state, docker=True)
        self.assertEqual(shared["inbounds"], [
            dict(type="mixed", tag="local", listen="0.0.0.0", listen_port=10808)
        ])
        self.assertEqual(shared["route"]["rules"], [{"action": "reject"}])
        with self.assertRaisesRegex(ValueError, "TUN"):
            config.render(dict(state, mode="global"), docker=True)


class PortPreflight(unittest.TestCase):
    """Use real Linux TCP sockets, independently of the systemd test doubles."""

    def test_reuse_after_server_close(self):
        with socket.create_server(("127.0.0.1", 0)) as server:
            address = server.getsockname()
            with socket.create_connection(address, timeout=3) as client:
                conn, _ = server.accept()
                with conn:
                    conn.settimeout(3)
                    conn.shutdown(socket.SHUT_WR)
                    self.assertEqual(client.recv(1), b"")
                    client.shutdown(socket.SHUT_WR)
                    self.assertEqual(conn.recv(1), b"")
        # The server initiated close and can still own a TIME_WAIT connection.
        system.socket_free(address[1])

    def test_live_listener_still_rejected(self):
        with socket.create_server(("127.0.0.1", 0)) as server:
            with self.assertRaisesRegex(ValueError, "无法绑定"):
                system.socket_free(server.getsockname()[1])


class TunReadiness(unittest.TestCase):
    @patch.object(probe.time, "sleep")
    @patch.object(system, "active", return_value=True)
    @patch.object(probe, "verify_tun_path", side_effect=[ValueError("not up"), None])
    def test_listener_before_routes(self, verify, active, sleep):
        probe.wait_tun_path({})
        self.assertEqual(verify.call_count, 2)
        sleep.assert_called_once_with(0.2)

    @patch.object(probe.time, "monotonic", side_effect=[10, 15])
    @patch.object(probe, "verify_tun_path", side_effect=ValueError("wrong route"))
    def test_timeout_preserves_route_error(self, verify, monotonic):
        with self.assertRaisesRegex(ValueError, "wrong route"):
            probe.wait_tun_path({})


class Client(unittest.TestCase):
    def setUp(self):
        td = tempfile.TemporaryDirectory()
        self.addCleanup(td.cleanup)
        root = Path(td.name)
        self.a = root / "app"
        self.unit = root / "test.service"
        self.live = False
        self.enabled = False
        self.resets = []
        self.out = io.StringIO()
        out = contextlib.redirect_stdout(self.out)
        out.__enter__()
        self.addCleanup(out.__exit__, None, None, None)

        def fake_ctl(*a, **kw):
            result = ""
            rc = 0
            if "LoadState" in a:
                result = "not-found"
            elif "FragmentPath" in a:
                result = str(self.unit)
            elif "MainPID" in a:
                result = "42"
            elif "is-active" in a:
                result = "active" if self.live else "inactive"
                rc = 0 if self.live else 3
            elif "is-enabled" in a:
                result = "enabled" if self.enabled else "disabled"
            elif "disable" in a:
                self.enabled = False
            elif "enable" in a:
                self.enabled = True
            elif "stop" in a:
                self.live = False
            return SimpleNamespace(stdout=result, returncode=rc)

        def restart(action="restart"):
            self.live = True
            self.resets.append(action)

        def fetch(p):
            p.write_bytes(b"fake core")
            return "1.14.1"

        self.stack = ExitStack()
        self.addCleanup(self.stack.close)
        self.replace(
            context, "paths", context.AppPaths(self.a, self.unit, root / "lock", os.geteuid())
        )
        self.replace(context, "artifact", SCRIPT)
        self.replace(system, "ctl", fake_ctl)
        self.replace(system, "restart_verify", restart)
        self.replace(system, "socket_free", Mock())
        self.replace(system, "conflicts", Mock())
        self.replace(environment, "verify_tools", Mock())
        self.replace(environment, "preflight", lambda: [])
        self.replace(environment, "deps", Mock())
        self.replace(config, "checkcfg", Mock())
        self.replace(download, "fetch_binary", fetch)
        self.replace(storage, "boot", lambda: "now")
        self.replace(diagnostics, "request_test", lambda *a: (True, "HTTP 200"))
        installer.install()

    def replace(self, module, name, new):
        return self.stack.enter_context(patch.object(module, name, new))

    def answers(self, *values):
        it = iter(values)
        self.stack.enter_context(patch("builtins.input", lambda p: next(it)))
        self.replace(prompts, "secret", lambda p: next(it))

    def start(self):
        self.answers("1", URL, "2", "A", "", "n")
        node_menu.add_nodes()
        system.service("start")

    def trial(self, b="now", expired=False):
        s = storage.readstate()
        old = storage.current()
        s.update(mode="global", lit="192.0.2.1", exclude=["127.0.0.0/8"], fallback=old, boot=b)
        new = config.stage(s)
        storage.select(new)
        storage.put(
            self.a / "pending",
            json.dumps(
                dict(boot=b, old=old, new=new, id="a" * 16, deadline=0 if expired else 1e12)
            ),
        )
        return old

    def test_wizard(self):
        installer.uninstall()
        self.answers("12345", "y", "y", "1", URL + "#first", "", "n", "y", "y", "y")
        operations.setup()
        r = dashboard.status()
        self.assertEqual(
            (r["s"]["port"], r["s"]["selected"], r["state"], r["enabled"], r["health"][1]),
            (12345, "first", "active", "enabled", "ok"),
        )
        self.assertNotIn("demo.example", self.out.getvalue())
        installer.uninstall()
        self.assertFalse(self.unit.exists() or self.a.exists())

    def test_backup_node(self):
        self.start()
        self.answers("1", URL.replace("demo", "other"), "2", "A", "B", "", "n")
        node_menu.add_nodes()
        self.answers("2", "3", "Japan")
        node_menu.nodes_menu()
        self.answers("2", "4", "DELETE")
        node_menu.nodes_menu()
        self.answers("1", "1")
        node_menu.nodes_menu()
        self.assertEqual(self.resets, ["start"])
        self.assertEqual(list(storage.readstate()["nodes"]), ["A"])

    def test_switch(self):
        self.start()
        self.answers("1", URL.replace("demo", "other") + "#B", "", "n")
        node_menu.add_nodes()
        self.answers("2", "1", "y")
        node_menu.nodes_menu()
        self.assertEqual(self.resets, ["start", "restart"])
        self.assertEqual(storage.readstate()["selected"], "B")

    def test_edit_and_cancel(self):
        self.start()
        self.answers("1", "2", "y", "1", "0", "0")
        with self.assertRaises(common.Cancel):
            node_menu.nodes_menu()
        self.assertEqual(self.resets, ["start"])
        self.answers("1", "2", "y", "1", URL.replace("demo", "new"), "1")
        node_menu.nodes_menu()
        self.assertEqual(storage.readstate()["nodes"]["A"]["server"], "new.example")

    def test_manual(self):
        self.answers(
            "x",
            "1",
            "invalid host",
            "demo.example",
            "70000",
            "443",
            "invalid",
            "00000000-0000-4000-8000-000000000001",
            "2",
            "/ws",
            "",
            "y",
            "",
        )
        self.assertEqual(node_menu.manual()["transport"]["path"], "/ws")

    def test_back_on_second_node_can_save_first(self):
        self.answers("", URL + "#first", "", "y", "0", "1")
        node_menu.add_nodes()
        self.assertEqual(list(storage.readstate()["nodes"]), ["first"])

    def test_manual_back_keeps_previous_fields(self):
        self.answers("2", "demo.example", "443", "00000000-0000-4000-8000-000000000001",
                     "1", "0", "2", "1", "y", "")
        node = node_menu.manual()
        self.assertEqual(node["security"], "aes-128-gcm")
        self.assertEqual(node["server"], "demo.example")

    def test_bad_link(self):
        with self.assertRaisesRegex(ValueError, "fp"):
            protocols.parse_link(URL + "&fp=chrome")
        with self.assertRaises(ValueError):
            protocols.parse_link(URL + "&flow=xtls-rprx-vision")

    def test_restore_and_prune(self):
        self.start()
        self.answers("1")
        operations.backups()
        for i in range(12):
            changes.apply(dict(storage.readstate(), port=23000 + i))
        self.assertLessEqual(len(storage.history()), 7)
        self.answers("3", "CLEAN")
        operations.backups()
        self.assertEqual(len(storage.history()), 2)
        self.answers("2", "1", "RESTORE")
        operations.backups()
        self.assertEqual(storage.readstate()["port"], 10808)

    def test_rollback_bad_restart(self):
        self.start()
        old = storage.current()
        self.replace(system, "restart_verify", Mock(side_effect=[ValueError("failure"), None]))
        with self.assertRaises(ValueError):
            changes.apply(dict(storage.readstate(), port=20000))
        self.assertEqual(old, storage.current())
        self.assertEqual(system.restart_verify.call_count, 2)

    def test_tun_old_boot(self):
        self.start()
        old = self.trial("previous")
        recovery.reconcile()
        self.assertEqual(old, storage.current())
        self.assertFalse(storage.pending())
        self.assertEqual(self.resets, ["start"])

    def test_expiry(self):
        self.start()
        old = self.trial(expired=True)
        recovery.reconcile()
        self.assertEqual(old, storage.current())
        self.assertFalse(storage.pending())
        self.assertEqual(self.resets, ["start", "restart"])

    def test_trial_blocks_writes(self):
        self.start()
        self.trial()
        with self.assertRaises(ValueError):
            node_menu.add_nodes()
        with self.assertRaises(ValueError):
            installer.uninstall()
        recovery.rollback("b" * 16)
        self.assertTrue(storage.pending())
        recovery.recover()
        self.assertFalse(storage.pending())

    def test_tun_validation_failure(self):
        self.start()
        self.replace(probe, "ssh_session", lambda: {"peer": "192.0.2.1"})
        self.replace(diagnostics, "request_test", lambda *a: (False, "timeout"))
        self.replace(trial, "change_tun", Mock())
        self.answers("3", "CONSOLE", "")
        with self.assertRaises(ValueError):
            operations.tun_menu()
        trial.change_tun.assert_not_called()

    def test_core_update_revert(self):
        self.start()

        def new(p):
            p.write_bytes(b"new")
            return "1.14.2"

        self.replace(download, "fetch_binary", new)
        installer.change_core()
        self.assertEqual((self.a / "core").read_bytes(), b"new")
        installer.change_core(True)
        self.assertEqual((self.a / "core").read_bytes(), b"fake core")
        installer.checked_meta()
        installer.uninstall()

    def test_core_failed_update(self):
        self.start()

        def new(p):
            p.write_bytes(b"new")
            return "1.14.2"

        self.replace(download, "fetch_binary", new)
        self.replace(system, "restart_verify", Mock(side_effect=[ValueError("test"), None]))
        with self.assertRaises(ValueError):
            installer.change_core()
        self.assertEqual((self.a / "core").read_bytes(), b"fake core")
        installer.checked_meta()

    def test_manager_update_old_format(self):
        m = installer.checked_meta()
        (self.a / "manager").write_text("fake old")
        m.pop("manager_version")
        m["manager"] = storage.digest(self.a / "manager")
        storage.put(self.a / "meta", json.dumps(m))
        installer.update_manager()
        self.assertEqual((self.a / "manager").read_bytes(), SCRIPT.read_bytes())
        installer.checked_meta()

    def test_bundle(self):
        import base64

        self.start()
        sub = self.a.parent / "nodes"
        sub.write_bytes(base64.b64encode((URL + "\n" + URL.replace("demo", "alt")).encode()))
        sub.chmod(0o600)
        self.answers(str(sub), "Group", "IMPORT")
        node_menu.import_bundle()
        self.assertEqual(list(storage.readstate()["nodes"]), ["A", "Group-01", "Group-02"])
        self.answers("2,3", "DELETE")
        node_menu.bulk_remove()
        self.assertEqual(list(storage.readstate()["nodes"]), ["A"])
        self.assertEqual(self.resets, ["start"])
        with self.assertRaisesRegex(ValueError, "第 2"):
            protocols.parse_bundle((URL + "\ntrojan://invalid").encode())

    def test_no_stale_status(self):
        self.start()
        self.trial("previous")
        result = dashboard.status()
        self.assertIsNone(result["trial"])
        self.assertEqual(result["s"]["mode"], "local")

    def test_menu_entries(self):
        dashboard.panel(dashboard.status())
        self.assertIn("12. 订阅文件", self.out.getvalue())
        self.assertLessEqual(len(self.out.getvalue().splitlines()), 23)

    def test_uninstalled_menu(self):
        installer.uninstall()
        dashboard.dispatch("8", None)
        self.assertIn("请先选择", self.out.getvalue())

    def test_port_conflict(self):
        self.replace(system, "socket_free", Mock(side_effect=[ValueError("occupied"), None]))
        self.answers("10808", "12345")
        self.assertEqual(node_menu.pick_port(10808), 12345)

    def test_unknown_file(self):
        (self.a / "untracked").write_text("preserve")
        with self.assertRaises(ValueError):
            installer.uninstall()
        self.assertTrue(self.unit.exists())

    def test_corrupt(self):
        storage.put(self.a / "meta", "invalid")
        self.answers("0")
        with self.assertRaises(common.Leave):
            dashboard.interactive()
        self.assertIn("未能正常读取", self.out.getvalue())

    def test_v2_service_identity(self):
        # Existing installations compare exact unit bytes before any mutation.
        self.assertEqual(
            hashlib.sha256(self.unit.read_bytes()).hexdigest(),
            "12f4582cbbfd0377adcd95d7cfe7d6fafe3be495e28a9d164efa1c151a5a8271",
        )
        self.assertEqual(storage.safeget(self.a / "owner"), "dz-sb-client format 1\n")

    def test_reboot_launch_uses_local_fallback(self):
        self.start()
        old = self.trial("previous")
        with patch.object(os, "execv") as launch:
            recovery.serve()
            self.assertEqual(launch.call_args.args[1][-1], str(self.a / old / "config.json"))

    def test_expired_trial_cannot_serve(self):
        self.start()
        self.trial(expired=True)
        with patch.object(os, "execv") as launch:
            with self.assertRaisesRegex(ValueError, "TUN 未获有效授权"):
                recovery.serve()
            launch.assert_not_called()

    def test_invalid_recovery_target(self):
        self.start()
        self.trial()
        record = storage.pending()
        record["old"] = storage.current()
        storage.put(self.a / "pending", storage.js(record))
        with self.assertRaisesRegex(ValueError, "回退版本异常"):
            recovery.recover()
        self.assertEqual(self.resets, ["start"])
        self.assertIsNotNone(storage.pending())

    def test_copied_manager(self):
        p = self.a / "manager"
        self.assertEqual(p.read_bytes(), SCRIPT.read_bytes())
        for arg, expected in [
            ("--version", context.VERSION),
            ("--preview", "DZ / SING-BOX"),
            ("--help", "--local"),
        ]:
            result = subprocess.run(
                [str(p), arg], cwd=self.a, capture_output=True, text=True, check=True
            )
            self.assertIn(expected, result.stdout)

    def test_no_download_or_ui_for_recovery(self):
        code = """import sys,runpy
boot=runpy.run_path(sys.argv[1])['load_client']()
from dzsb import environment
from dzsb.tun import recovery
environment.deps=lambda: None
recovery.serve=lambda: None
recovery.recover=lambda: None
from dzsb import context
import dataclasses,pathlib
context.paths=dataclasses.replace(context.paths,root=pathlib.Path.cwd())
for command in ('--serve','--local'):
    sys.argv=['manager',command]
    boot.main()
assert not {'dzsb.installer','dzsb.dashboard','dzsb.download','dzsb.tun.trial','dzsb.operations'} & sys.modules.keys()
"""
        subprocess.run([sys.executable, "-I", "-c", code, str(SCRIPT)], cwd=self.a, check=True)

    def test_stale_edit_rejected(self):
        before = storage.readstate()
        changes.apply(dict(before, port=12000))
        with self.assertRaisesRegex(ValueError, "另一会话"):
            changes.commit_nodes(before, dict(before, port=12001))
        self.assertEqual(storage.readstate()["port"], 12000)

    def test_guard_failure_restores_local(self):
        self.start()
        old = storage.current()
        self.replace(
            probe, "tun_probe", lambda node: ({"peer": "192.0.2.1"}, "eth0", "192.0.2.2", [])
        )
        self.replace(probe, "tun_targets", lambda s: [])
        self.replace(trial, "system_guard", Mock(side_effect=ValueError("timer failed")))
        with self.assertRaisesRegex(ValueError, "timer failed"):
            trial.change_tun("global", [], system.instance())
        self.assertEqual(storage.current(), old)
        self.assertIsNone(storage.pending())

    def test_trial_requires_new_session(self):
        self.start()
        session = dict(
            peer="192.0.2.1", host="192.0.2.2", port=2000, ssh=22, existing=[["192.0.2.1", 2000]]
        )
        self.replace(probe, "tun_probe", lambda node: (session, "eth0", "192.0.2.3", []))
        self.replace(probe, "tun_targets", lambda s: [])
        self.replace(trial, "system_guard", Mock())
        self.replace(probe, "verify_tun_path", Mock())
        self.replace(probe, "ipj", lambda *a: [{"dev": "eth0"}])
        self.replace(probe, "ssh_session", lambda: session)
        trial.change_tun("global", [], system.instance())
        with self.assertRaisesRegex(ValueError, "独立 SSH"):
            trial.confirm()
        self.replace(probe, "ssh_session", lambda: dict(session, port=2001))
        trial.confirm()
        self.assertFalse(storage.pending())
        self.assertEqual(storage.safeget(self.a / "confirmed"), storage.current())
        recovery.recover()
        self.assertEqual(storage.readstate()["mode"], "local")


if __name__ == "__main__":
    unittest.main()
