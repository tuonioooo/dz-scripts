#!/bin/sh
""":"
# POSIX terminal primitives. Keep prompts readable on plain SSH and redirected output.
ui_text() {
    if [ -t 1 ] && [ "${TERM-}" != dumb ] && [ -z "${NO_COLOR+x}" ]; then
        printf '\033[%sm%s\033[0m' "$1" "$2"
    else
        printf '%s' "$2"
    fi
}

ui_line() {
    ui_text "$1" "$2"
    echo
}

title() {
    echo
    ui_line 96 "$1"
}

item() {
    ui_text 94 "  $1. "
    if [ "$1" = "${3-}" ]; then
        ui_line 92 "$2 ★ 推荐（默认，回车即可）"
    elif [ "$1" = 0 ]; then
        ui_line 90 "$2"
    elif [ "$1" = 9 ]; then
        ui_line 91 "$2"
    else
        echo "$2"
    fi
}

choice_prompt() {
    ui_text '1;96' "请选择${1:+ [$1]}："
}

read_choice() {
    choice_prompt "${1-}"
    read -r choice || exit 130
    choice=${choice:-${1-}}
}

report() {
    if [ "$2" = yes ]; then
        ui_line 92 "  [✓] $1 可用"
    else
        ui_line 93 "  [!] $1 不可用"
    fi
}

deployment_menu() {
    title "DZ / SING-BOX v$release · 选择部署方式"
    engine=no; compose_ready=no; network=no; python_ready=no; systemd_ready=no
    if command -v docker >/dev/null; then
        docker info --format '{{.ServerVersion}}' >/dev/null 2>&1 && engine=yes
        docker compose version >/dev/null 2>&1 && compose_ready=yes
        if [ "$engine" = yes ] &&
            [ "$(docker network inspect 1panel-network --format '{{.Driver}}' 2>/dev/null)" = bridge ]; then
            network=yes
        fi
    fi
    if [ -x /usr/bin/python3 ] &&
        /usr/bin/python3 -I -c 'import sys;sys.exit(sys.version_info < (3,9))'; then
        python_ready=yes
    fi
    if [ -d /run/systemd/system ]; then systemd_ready=yes; fi
    report "Docker Engine" "$engine"
    report "Docker Compose" "$compose_ready"
    report "1panel-network" "$network"
    report "宿主机 Python 3.9+" "$python_ready"
    report "systemd" "$systemd_ready"
    default=
    if [ "$python_ready" = yes ] && [ "$systemd_ready" = yes ]; then default=1; fi
    if [ "$network" = yes ] && [ "$compose_ready" = yes ] &&
        { [ ! -d "$native" ] || [ -d "$home" ] || [ -z "$default" ]; } &&
        { docker image inspect "$py312" >/dev/null 2>&1 || docker image inspect "$py311" >/dev/null 2>&1; }; then
        default=2
    fi
    echo
    item 1 "原生部署 · 供宿主机程序使用" "$default"
    item 2 "Docker 部署 · 供同网容器使用" "$default"
    item 0 "退出"
    while :; do
        read_choice "$default"
        case $choice in
            1) mode=native; return ;;
            2) mode=docker; return ;;
            0) exit 0 ;;
            *) ui_line 93 "请输入 1、2 或 0。" ;;
        esac
    done
}

# Host-side Docker adapter. Never forward the daemon socket to a container.
fail() { ui_line 91 "[!] $*" >&2; exit 1; }

check_network() {
    driver=$(docker network inspect 1panel-network --format '{{.Driver}}') ||
        fail "请先在 1Panel 检查外部网络 1panel-network。"
    [ "$driver" = bridge ] || fail "1panel-network 必须是 bridge 网络。"
}

images() {
    first=; second=
    for tag in "$py311" "$py312"; do
        if docker image inspect "$tag" >/dev/null 2>&1; then
            if [ -z "$first" ]; then first=$tag; else second=$tag; fi
        fi
    done
    [ -n "$first" ] || fail "请先在 1Panel 准备 $py311 或 $py312。"
    image_options
}

image_options() {
    recommended=1
    if [ -n "$second" ]; then recommended=2; fi
    item 1 "$first" "$recommended"
    if [ -n "$second" ]; then item 2 "$second" "$recommended"; fi
}

image_menu() {
    title "${1-}选择 Python 运行环境"
    echo "只列出本机镜像。宿主机无需 Python。"
    echo "临时管理容器用完即删除，代理继续独立运行。"
    echo
    if [ "${3-}" = preview ]; then
        first=$py311; second=$py312
        image_options
    else
        images
    fi
    item 0 "${2:-返回上一步}"
}

choose_image() {
    image_menu "${1-}" "${2-}"
    while :; do
        read_choice "$recommended"
        case "$choice" in
            1) selected=$first; break ;;
            2) if [ -n "$second" ]; then selected=$second; break; fi ;;
            0) exit "${3:-2}" ;;
        esac
        ui_line 93 "请输入上方镜像编号，0 返回。"
    done
    docker run --rm --pull never --network none --read-only --cap-drop ALL \
        --entrypoint python3 "$selected" -I -c 'import sys; print("Python", sys.version.split()[0])' ||
        fail "无法启动所选 Python 镜像。"
}

# Compose configuration contains no credentials. Only the selected core config is mounted.
compose_file() {
    cat <<EOF
services:
  dz-singbox:
    image: $core
    container_name: dz-singbox
    command: ["run", "-c", "/etc/dz-client.json"]
    restart: unless-stopped
    read_only: true
    cap_drop: [ALL]
    security_opt: ["no-new-privileges:true"]
    volumes:
      - ./current/config.json:/etc/dz-client.json:ro
    networks: [1panel-network]
networks:
  1panel-network:
    external: true
EOF
}

compose() {
    docker compose --env-file /dev/null -p "$project" -f "$home/docker-compose.yml" "$@"
}

# Restrict cleanup to files created in a private staging directory or an owned generation.
remove_generation() {
    [ ! -L "$1" ] && [ -d "$1" ] || fail "拒绝清理异常目录。"
    rm -f -- "$1/state" "$1/summary" "$1/config.json" "$1/port"
    rmdir -- "$1"
}

clean_stage() {
    if [ -d "$stage" ]; then
        rm -f -- "$stage/manager" "$stage/docker-compose.yml" "$stage/owner" "$stage/image"
        if [ -d "$stage/current" ]; then remove_generation "$stage/current"; fi
        rmdir -- "$stage"
    fi
}

begin_stage() {
    stage=$(mktemp -d /opt/.dz-sb-stage.XXXXXXXX)
    trap clean_stage EXIT
    trap 'exit 130' INT TERM HUP
    # Both setgid and a default ACL on /opt may override umask inheritance.
    chmod 00700 "$stage"
    mkdir -m 700 "$stage/current"
}

lock_docker() {
    exec 9>/opt/.dz-sb-docker.lock
    flock -n 9 || fail "另一管理操作正在执行，请稍后重试。"
}

inspect_client() {
    cid=$(docker ps -aq --no-trunc --filter 'name=^/dz-singbox$')
    status=missing
    if [ -n "$cid" ]; then
        owner=$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project"}}' "$cid")
        [ "$owner" = "$project" ] || fail "同名容器属于其他项目，未改动。"
        status=$(docker inspect -f '{{.State.Status}}' "$cid")
    fi
}

check_generation() {
    [ -d "$1" ] && [ ! -L "$1" ] &&
        [ "$(stat -c %u:%a "$1")" = "$admin:700" ] ||
        fail "配置目录权限或类型异常，要求 $admin:700，检测到 $(stat -c %u:%a "$1")。"
    for file in state summary port config.json; do
        [ -f "$1/$file" ] && [ ! -L "$1/$file" ] &&
            [ "$(stat -c %u:%a "$1/$file")" = "$admin:600" ] || fail "配置文件归属或权限异常。"
    done
    [ "$(find "$1" -mindepth 1 -maxdepth 1 -printf x)" = xxxx ] ||
        fail "配置目录中含有其他文件，请移走后重试。"
}

owned_docker() {
    [ ! -L "$home" ] && [ "$(stat -c %u:%a "$home")" = "$admin:700" ] ||
        fail "Docker 目录归属异常。"
    for file in manager image owner docker-compose.yml; do
        [ -f "$home/$file" ] && [ ! -L "$home/$file" ] &&
            [ "$(stat -c %u "$home/$file")" = "$admin" ] || fail "管理文件归属或类型异常。"
    done
    project=$(cat "$home/owner")
    echo "$project" | grep -Eq '^dzsb-[a-f0-9]{32}$' || fail "无法识别本工具的 Docker 安装。"
    image=$(cat "$home/image")
    case "$image" in "$py311"|"$py312") ;; *) fail "Python 镜像记录异常。" ;; esac
    compose_file | cmp -s - "$home/docker-compose.yml" || fail "Compose 文件已变更，请先核实。"
    inspect_client
    if [ "${1-}" != recover ]; then
        if [ -e "$home/previous" ] || [ -L "$home/previous" ]; then
            fail "更新中断，请执行 sudo $home/manager --recover 恢复上次配置。"
        fi
        check_generation "$home/current"
    fi
}

edit_stage() {
    install -m 700 "$bundle" "$stage/manager"
    docker run --rm -it --pull never --read-only --cap-drop ALL --network none \
        -e NO_COLOR -e "TERM=${TERM:-xterm}" \
        --security-opt no-new-privileges --entrypoint python3 \
        -v "$stage/manager:/manager:ro" -v "$stage/current:/edit" \
        "$image" -I -X utf8 /manager --container-edit "$1"
    if [ "$1" = install ]; then
        title "【5/6】校验配置并准备核心"
        if ! docker image inspect "$core" >/dev/null 2>&1; then docker pull "$core"; fi
    fi
    check_generation "$stage/current"
    docker run --rm --pull never --read-only --cap-drop ALL --network none \
        -v "$stage/current/config.json:/config.json:ro" "$core" check -c /config.json \
        >/dev/null 2>&1 || fail "核心配置校验失败，未应用。"
}

probe_client() {
    docker run --rm --pull never --network 1panel-network --read-only --cap-drop ALL \
        --entrypoint python3 "$image" -I -c '
import http.client, socket, sys, time
port = int(sys.argv[1])
for i in range(12):
    try:
        with socket.create_connection(("dz-singbox", port), 2):
            break
    except OSError:
        time.sleep(.25)
else:
    sys.exit("未能通过 1panel-network 连接代理。")
if sys.argv[2] == "test":
    try:
        c = http.client.HTTPSConnection("dz-singbox", port, timeout=12)
        c.set_tunnel("example.com", 443)
        c.request("GET", "/")
        code = c.getresponse().status
        if not 200 <= code < 400:
            sys.exit("目标站响应异常。")
        print("HTTPS 代理请求成功", code)
    except (OSError, http.client.HTTPException):
        sys.exit("代理请求失败，请检查节点及目标站。")
' "$(cat "$home/current/port")" "$1"
}

start_client() {
    compose up -d --pull never --force-recreate dz-singbox &&
        probe_client ready &&
        [ "$(docker inspect -f '{{.State.Status}}' dz-singbox)" = running ]
}

install_docker() {
    while :; do
        choose_image "【2/6】" "$back_label" 20
        image=$selected
        echo "将写入 $home，按需下载官方 sing-box v1.14.12。"
        echo "容器 dz-singbox 默认自启，不发布宿主端口，不更改宿主路由。"
        ui_line 93 "1panel-network 全部成员均可无密码使用代理，请确认同网容器可信。"
        ui_text '1;96' '输入 INSTALL 确认，输入 0 重选镜像：'
        read -r answer || exit 20
        [ "$answer" = INSTALL ] && break
        ui_line 93 "尚未安装，请重新选择镜像。"
    done
    begin_stage
    edit_stage install
    project=dzsb-$(tr -d '-' < /proc/sys/kernel/random/uuid)
    echo "$project" > "$stage/owner"
    echo "$image" > "$stage/image"
    compose_file > "$stage/docker-compose.yml"
    chmod 600 "$stage/owner" "$stage/image" "$stage/docker-compose.yml"
    lock_docker
    check_network
    inspect_client
    [ ! -e "$home" ] && [ ! -L "$home" ] || fail "安装目录已存在，未覆盖。"
    mv -T "$stage" "$home"
    title "【6/6】启动代理并检查容器间连接"
    if ! start_client; then
        echo "未就绪，保留配置供 --start 重试或菜单 9 卸载。" >&2
        exit 1
    fi
    ui_line 92 "已安装，代理端口可用。选择 7 可测试远端连通性。"
    echo "再次管理请运行 sudo $home/manager"
}

revision() {
    sha256sum "$home/owner" "$home/image" "$home/current/state"
    echo "$cid $status"
}

recheck() {
    lock_docker
    owned_docker
    [ "$before" = "$(revision)" ] || fail "另一会话已变更部署，请重试。"
}

edit_docker() {
    begin_stage
    cp "$home/current/state" "$stage/current/state"
    edit_stage "$1"
    if cmp -s "$stage/current/config.json" "$home/current/config.json"; then
        recheck
        mv -f "$stage/current/state" "$stage/current/summary" "$home/current/"
        return
    fi
    echo "当前配置将变更，运行中的容器将重建。"
    printf '输入 APPLY 确认 > '
    read -r answer && [ "$answer" = APPLY ] || exit 2
    recheck
    check_network
    [ ! -e "$home/previous" ] || fail "发现未完成的更新，请检查 previous。"
    mv -T "$home/current" "$home/previous"
    if ! mv -T "$stage/current" "$home/current"; then
        mv -T "$home/previous" "$home/current"
        fail "写入失败，已恢复配置。"
    fi
    if [ "$status" = running ]; then
        if ! start_client; then
            mv -T "$home/current" "$stage/current"
            mv -T "$home/previous" "$home/current"
            inspect_client
            start_client || fail "旧配置已恢复，但容器未就绪，请检查 Docker 并执行 --start。"
            fail "新配置启动失败，已恢复旧配置和容器。"
        fi
    elif [ -n "$cid" ]; then
        docker rm "$cid" >/dev/null
    fi
    mv -T "$home/previous" "$stage/current"
}

recover_docker() {
    lock_docker
    owned_docker recover
    check_generation "$home/previous"
    begin_stage
    rmdir "$stage/current"
    if [ -e "$home/current" ] || [ -L "$home/current" ]; then
        check_generation "$home/current"
        mv -T "$home/current" "$stage/current"
    fi
    mv -T "$home/previous" "$home/current"
    if [ "$status" = running ] || [ "$status" = restarting ]; then
        start_client || fail "旧配置已恢复，请检查 Docker 并执行 --start。"
    elif [ -n "$cid" ]; then
        docker rm "$cid" >/dev/null
    fi
    echo "已恢复上次配置。"
}

uninstall_docker() {
    echo "删除本工具的 dz-singbox 容器、管理器和节点。保留镜像、共享网络及其他容器。"
    printf '输入 UNINSTALL 确认 > '
    read -r answer && [ "$answer" = UNINSTALL ] || exit 2
    recheck
    [ "$(find "$home" -mindepth 1 -maxdepth 1 -printf x)" = xxxxx ] ||
        fail "目录中含有其他文件，请移走后再卸载。"
    if [ -n "$cid" ]; then docker rm -f "$cid"; fi
    remove_generation "$home/current"
    rm -- "$home/manager" "$home/docker-compose.yml" "$home/image" "$home/owner"
    rmdir "$home" || echo "目录中另有文件，已保留。"
    echo "Docker 客户端已卸载。"
}

show_status() {
    title "DZ / SING-BOX v$release · Docker"
    case "$status" in
        running) ui_line 92 "服务 运行中 (running)" ;;
        exited) ui_line 93 "服务 已停止 (exited)" ;;
        missing) ui_line 93 "容器不存在，请选择 5 重建并启动。" ;;
        *) ui_line 93 "服务状态 $status" ;;
    esac
    echo "管理镜像 $image"
    cat "$home/current/summary"
}

docker_action() {
    owned_docker
    before=$(revision)
    case "$1" in
        --status) show_status ;;
        --image)
            choose_image
            recheck
            echo "$selected" > "$home/image.new"
            mv -f "$home/image.new" "$home/image" ;;
        --stop)
            recheck
            if [ -n "$cid" ]; then docker stop "$cid"; fi ;;
        --start|--restart)
            recheck
            check_network
            if [ "$1" = --start ] && [ "$status" = running ]; then
                probe_client ready
            else
                start_client || fail "服务未就绪，请检查镜像、容器和网络。"
            fi ;;
        --test) [ "$status" = running ] || fail "请先启动服务。"; probe_client test ;;
        add|nodes|port) edit_docker "$1" ;;
        uninstall) uninstall_docker ;;
        *) fail "无效选项。" ;;
    esac
}

docker_dispatch() {
    umask 077
    bundle=$(realpath "$0")
    command -v flock >/dev/null || fail "请先安装 util-linux。"
    case $(uname -m) in
        x86_64) digest=c02ec2b7fce0d15b2b5d3e43eb0237efab7d3c4ddc5d3ae9c7ae13e02f1a644a ;;
        aarch64) digest=1c4468d6657114b4f629498b12a7e5037111e7ee078ecd13892bd4d634667e03 ;;
        *) fail "仅支持 Linux amd64 / arm64。" ;;
    esac
    core=ghcr.io/sagernet/sing-box:v1.14.12@sha256:$digest
    if [ -n "$1" ]; then
        [ -d "$home" ] || fail "尚未安装 Docker 客户端。"
        if [ "$1" = --recover ]; then recover_docker; else docker_action "$1"; fi
        return
    fi
    [ -t 0 ] || fail "请从交互终端运行。"
    if [ ! -e "$home" ]; then
        title "【1/6】检查 Docker 和共享网络"
        check_network
        ui_line 92 "Docker、Compose 和 1panel-network 可用。"
        back_label="取消安装"
        if [ "$from_menu" = yes ]; then back_label="返回部署方式"; fi
        while :; do
            set +e
            (set -e; install_docker)
            result=$?
            set -e
            case "$result" in
                0) break ;;
                2) continue ;;
                20) if [ "$from_menu" = yes ]; then exit 20; fi; return 0 ;;
                *) exit "$result" ;;
            esac
        done
    fi
    while :; do
        owned_docker
        show_status
        echo
        item 1 "更换 Python 管理镜像"
        item 2 "添加节点"
        item 3 "管理与切换节点"
        item 4 "修改代理端口"
        item 5 "启动服务"
        item 6 "停止服务"
        item 7 "测试 HTTPS 代理"
        item 8 "重启服务"
        item 9 "卸载 Docker 客户端"
        item 0 "退出菜单"
        read_choice
        case "$choice" in
            1) action=--image ;; 2) action=add ;; 3) action=nodes ;;
            4) action=port ;; 5) action=--start ;; 6) action=--stop ;;
            7) action=--test ;; 8) action=--restart ;; 9) action=uninstall ;;
            0) return 0 ;; *) echo "请选择有效编号。"; continue ;;
        esac
        set +e
        (set -e; docker_action "$action")
        result=$?
        set -e
        if [ "$result" = 2 ]; then echo "已取消。"
        elif [ "$result" != 0 ]; then echo "操作失败，请核实部署状态。"
        elif [ "$action" = uninstall ]; then return 0
        fi
    done
}

docker_main() {
    docker info --format '{{.ServerVersion}}' >/dev/null || fail "需要本机 Docker Engine 和访问权限。"
    docker compose version >/dev/null || fail "需要 Docker Compose 插件。"
    if [ "$1" = --check ]; then
        check_network
        images
        echo "Docker Compose 和外部网络 1panel-network 可用。"
        return
    fi
    admin=$(id -u)
    [ "$admin" = 0 ] || fail "请用 sudo 管理 Docker 部署。"
    docker_dispatch "$1"
}

# POSIX bootstrap shared by downloaded bundles and installed managers.
set -eu
release='2.3.1'
home=/opt/dz-sb-docker
native=/opt/dz-sb-client
mode=native
from_menu=no
py311=python:3.11.12-slim-bookworm
py312=python:3.12.10-slim-bookworm
case ${1-} in
    --native) shift ;;
    --docker) mode=docker; shift ;;
    --version) [ "$#" != 1 ] || { echo "$release"; exit 0; } ;;
    *)
        entry=$(realpath "$0")
        if [ "$entry" = "$home/manager" ]; then
            mode=docker
        elif [ "$entry" = "$native/manager" ]; then
            mode=native
        elif [ "$#" = 0 ] && [ -t 0 ]; then
            from_menu=yes
            deployment_menu
        elif [ ! -x /usr/bin/python3 ] && { [ "${1-}" = --help ] || [ "${1-}" = --check ] || [ "${1-}" = --preview ]; }; then
            mode=docker
        fi ;;
esac
if [ "$mode" = docker ]; then
    case ${1-} in
        --preview)
            echo "DZ / SING-BOX v$release · Docker · 1panel-network（示例，未检测本机）"
            image_menu "【2/6】" "返回部署方式" preview
            choice_prompt "$recommended"
            echo
            exit 0 ;;
        --help|-h)
            echo "DZ / SING-BOX v$release · Docker Compose · 外部桥接网络 1panel-network"
            echo "sudo bash dz-singbox.sh --docker  安装或管理"
            echo "sudo $home/manager  --status / --start / --stop / --restart / --test"
            echo "--check 检查环境  --image 重选本地 Python  --recover 恢复中断更新"
            echo "--version  --native 原生部署"
            echo "仅容器内代理 dz-singbox:10808，无宿主端口映射，不支持 TUN / --local。"
            exit 0 ;;
        --version) echo "$release"; exit 0 ;;
        ''|--check|--status|--start|--stop|--restart|--test|--image|--recover) ;;
        *) echo "Docker 参数无效，见 --docker --help。" >&2; exit 1 ;;
    esac
    [ "$#" -le 1 ] || exit 1
    if [ "$from_menu" = yes ]; then
        set +e
        (set -e; docker_main "")
        result=$?
        set -e
        case "$result" in
            0) exit 0 ;;
            20) exec sh "$0" ;;
            2) exit 0 ;;
            *) exit "$result" ;;
        esac
    fi
    docker_main "${1-}"
    exit 0
fi

if [ ! -x /usr/bin/python3 ]; then
    echo '原生部署需要 /usr/bin/python3 (>= 3.9)，Docker 部署请使用 --docker。' >&2
    exit 1
fi
exec /usr/bin/python3 -I -X utf8 "$0" "$@"
":"""
# Generated by tools/build.py from src/dzsb. Edit the modules and rebuild.
import importlib.abc
import importlib.util
import sys
from pathlib import Path


class EmbeddedModules(importlib.abc.MetaPathFinder, importlib.abc.InspectLoader):
    """Load only the packaged dzsb modules, with normal Python import semantics."""

    def find_spec(self, fullname, path=None, target=None):
        if fullname in SOURCES:
            return importlib.util.spec_from_loader(fullname, self)
        return None

    def is_package(self, fullname):
        return fullname in PACKAGES

    def get_source(self, fullname):
        return SOURCES[fullname]

    def get_code(self, fullname):
        return compile(self.get_source(fullname), "<" + fullname + ">", "exec")


PACKAGES = ['dzsb', 'dzsb.tun']
SOURCES = {}

SOURCES['dzsb'] = r'''"""DZ sing-box client manager."""
'''

SOURCES['dzsb.changes'] = r'''"""Guarded edits and rollback on service restart failure."""

from dzsb import common, config, context, storage, system


def apply(s):
    storage.owned()
    old = storage.current()
    storage.genfiles(context.paths.root / old)
    before = storage.readstate(old)
    if before == s:
        return old
    changed = config.render(config.effective(before)) != config.render(s)
    was = changed and system.active()
    if was:
        system.conflicts()
        if before["port"] != s["port"]:
            system.socket_free(s["port"])
    new = config.stage(s)
    switched = False
    try:
        storage.select(new)
        switched = True
        if was:
            system.restart_verify()
    except BaseException as exc:
        try:
            storage.select(old)
            if was and switched:
                system.restart_verify()
        except Exception:
            raise ValueError("应用失败，旧服务未能恢复。请检查端口与服务日志。") from None
        if isinstance(exc, KeyboardInterrupt):
            raise
        detail = str(exc) if type(exc) is ValueError else ""
        raise ValueError("应用失败，已恢复之前的配置。" + detail) from None
    storage.prune_history()
    return new


def local_state():
    system.owned_service()
    storage.no_pending()
    s = config.effective(storage.readstate())
    config.local_required(s)
    return s


def commit_nodes(before, after):
    with storage.lock():
        common.req(local_state() == before, "另一会话已修改配置，请重新操作。")
        if (
            before["selected"]
            and before["selected"] not in after["nodes"]
            and len(after["nodes"]) < len(before["nodes"])
        ):
            common.req(not system.active(), "服务已启动，请先切换或停止当前节点。")
        apply(after)
'''

SOURCES['dzsb.common'] = r'''"""Errors, terminal messages and subprocess handling."""

import json
import os
import shutil
import subprocess
import sys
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
'''

SOURCES['dzsb.config'] = r'''"""Configuration rendering, validation and private staging."""

import copy
import hashlib
import ipaddress
import re
import secrets

from dzsb import common, context, storage


def empty():
    return dict(nodes={}, selected=None, port=10808, mode="local")


def label(s):
    common.req(
        isinstance(s, str) and re.fullmatch(r"[\w-]{1,20}", s),
        "节点别名限 1–20 个字母、汉字、数字、下划线或短横线。",
    )
    return s


def port(s):
    common.req(
        re.fullmatch(r"[0-9]{1,5}", str(s)) and 1024 <= int(s) <= 65535,
        "Mixed 端口范围是 1024–65535。",
    )
    return int(s)


def cidrs(s):
    a = s.split(",")
    common.req(0 < len(a) <= 16, "请输入 1–16 个 CIDR。")
    try:
        v = [ipaddress.ip_network(x.strip(), strict=True) for x in a]
    except ValueError:
        raise ValueError("CIDR 无效或没有按网段对齐。") from None
    common.req(
        all("/" in x and n.prefixlen >= (8 if n.version == 4 else 16) for x, n in zip(a, v)),
        "分流请使用明确的 CIDR，不能覆盖默认路由。",
    )
    return [str(n) for n in v]


def localize(s):
    t = {k: copy.deepcopy(s[k]) for k in ("nodes", "selected", "port")}
    t["mode"] = "local"
    return t


def render(s, *, docker=False):
    common.req(not docker or s["mode"] == "local", "Docker 模式不支持 TUN。")
    address = "0.0.0.0" if docker else "127.0.0.1"
    ib = [dict(type="mixed", tag="local", listen=address, listen_port=port(s["port"]))]
    route = {}
    out = copy.deepcopy(s["nodes"][s["selected"]]) if s["selected"] else None
    if s["mode"] != "local":
        common.req(out is not None, "TUN 需要已选节点。")
        old = out["server"]
        if out.get("tls", {}).get("enabled") and not out["tls"].get("server_name"):
            out["tls"]["server_name"] = old
        if out.get("transport", {}).get("type") == "ws" and "Host" not in out["transport"].get(
            "headers", {}
        ):
            out["transport"].setdefault("headers", {})["Host"] = old
        out["server"] = s["lit"]
        tun = dict(
            type="tun",
            tag="captured",
            interface_name="dzsb0",
            address=["198.18.75.1/30", "fd57:7a9e:1133::1/126"],
            auto_route=True,
            auto_redirect=False,
            dns_mode="disabled",
            strict_route=False,
            route_exclude_address=s["exclude"],
            iproute2_table_index=21322,
            iproute2_rule_index=18220,
        )
        if s["mode"] == "split":
            tun["route_address"] = s["include"]
        ib.append(tun)
        route["auto_detect_interface"] = True
    if out:
        route["final"] = "proxy"
    else:
        route["rules"] = [{"action": "reject"}]
    conf = dict(log={"disabled": True}, inbounds=ib, outbounds=[out] if out else [], route=route)
    if out and not is_ip(out["server"]):
        conf["dns"] = {"servers": [{"type": "local", "tag": "host-dns"}]}
        route["default_domain_resolver"] = "host-dns"
    return conf


def is_ip(x):
    try:
        ipaddress.ip_address(x)
        return True
    except ValueError:
        return False


def checkcfg(p, bin=None):
    common.run(bin or context.paths.root / "core", "check", "-c", p)


def stage(s, bin=None, *, root=None):
    g = "g-" + secrets.token_hex(8)
    p = (root or context.paths.root) / g
    p.mkdir(mode=0o700)
    try:
        storage.put(p / "state", storage.js(s))
        storage.put(p / "config.json", storage.js(render(s)))
        checkcfg(p / "config.json", bin)
        storage.put(
            p / "seal",
            hashlib.sha256(
                (p / "state").read_bytes() + (p / "config.json").read_bytes()
            ).hexdigest(),
        )
    except BaseException:
        for q in ("seal", "state", "config.json"):
            (p / q).unlink(missing_ok=True)
        p.rmdir()
        raise
    return g


def effective(s):
    return s if s["mode"] == "local" or s.get("boot") == storage.boot() else localize(s)


def fixed_network(s):
    return s["mode"] == "local" or s.get("boot") != storage.boot()


def local_required(s):
    common.req(fixed_network(s), "请先切回本地模式，再改节点/端口、重启或升级。")
'''

SOURCES['dzsb.context'] = r'''"""Runtime locations and the complete distributable used for installation."""

from dataclasses import dataclass
from pathlib import Path
from typing import Optional

VERSION = "2.3.1"


@dataclass(frozen=True)
class AppPaths:
    root: Path = Path("/opt/dz-sb-client")
    unit: Path = Path("/etc/systemd/system/dz-sb-client.service")
    lock: Path = Path("/run/lock/dz-sb-client-v1.lock")
    owner: int = 0


paths = AppPaths()
# Set by the single-file launcher only, never by a remote source or environment variable.
artifact: Optional[Path] = None


def distribution() -> Path:
    if artifact is None:
        raise ValueError("请使用构建后的 dz-singbox.sh 安装或更新管理器。")
    return artifact
'''

SOURCES['dzsb.dashboard'] = r'''"""Status, menu routing and terminal refresh."""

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
'''

SOURCES['dzsb.diagnostics'] = r'''"""Proxy checks and health record scoped to the running generation."""

import json
import re
import time
from urllib.parse import urlsplit

from dzsb import common, context, storage, system


def request_test(portnum, url, scheme):
    try:
        u = urlsplit(url)
        common.req(
            u.scheme == "https"
            and u.hostname
            and not u.username
            and not u.password
            and not u.query
            and not u.fragment
            and not any(ord(c) <= 32 for c in url)
            and u.port != 0,
            "无效地址",
        )
    except ValueError:
        raise ValueError("仅接受不含凭据、查询参数和片段的 HTTPS 地址。") from None
    start = time.monotonic()
    r = common.run(
        "curl",
        "--disable",
        "--silent",
        "--fail",
        "--max-time",
        "12",
        "--noproxy",
        "",
        "--proxy",
        f"{scheme}://127.0.0.1:{portnum}",
        "--proto",
        "=https",
        "-o",
        "/dev/null",
        "-w",
        "%{http_code}",
        "--",
        url,
        check=False,
    )
    ms = int(1000 * (time.monotonic() - start))
    code = r.stdout.strip()
    if r.returncode or not re.fullmatch("[23][0-9]{2}", code):
        reason = {
            5: "代理地址解析失败",
            6: "域名解析失败",
            7: "连接失败，请检查监听端口",
            22: "目标站 HTTP 错误",
            28: "请求超时",
            35: "TLS 握手失败",
            60: "证书校验失败，请检查时钟和 CA",
            97: "代理握手失败",
        }.get(r.returncode, "请检查节点和目标站")
        return False, f"{reason} (curl {r.returncode})"
    return True, f"HTTP {code} · {ms} ms"


def proxy_test(url="https://example.com/", scheme="socks5h"):
    system.owned_service()
    key = system.instance()
    s = storage.readstate()
    common.req(key[2] and s["selected"], "请先启动代理服务。")
    print(f"经 {scheme} 代理发起 HTTPS 请求…", flush=True)
    ok, result = request_test(s["port"], url, scheme)
    with storage.lock():
        common.req(system.instance() == key, "测试期间配置或进程已变化，请重试。")
        storage.put(
            context.paths.root / "health",
            storage.js(dict(key=key, ok=ok, result=result, scheme=scheme, when=int(time.time()))),
        )
    common.req(ok, "代理请求未通过，" + result)
    common.note("ok", "代理请求成功，" + result)
    return key


def last_test():
    try:
        if (context.paths.root / "health").exists():
            h = json.loads(storage.safeget(context.paths.root / "health"))
            if h["key"] == system.instance() and h["key"][2]:
                return (
                    time.strftime("%m-%d %H:%M", time.localtime(h["when"]))
                    + " "
                    + h["scheme"]
                    + " "
                    + h["result"],
                    "ok" if h["ok"] else "bad",
                )
    except (OSError, ValueError, KeyError, TypeError, OverflowError):
        pass
    return "本次配置未测试", "dim"
'''

SOURCES['dzsb.docker_ui'] = r'''"""Short-lived offline editor. The host alone runs Docker commands."""

import json
import sys
from pathlib import Path

from dzsb import common, config, node_menu, nodes, prompts, storage


def edit(state, action):
    if action in ("install", "port", "add"):
        while True:
            if action != "add":
                old = state["port"]
                if action == "install":
                    prompts.heading("【3/6】设置代理端口")
                print("HTTP 与 SOCKS5 共用此端口，范围 1024–65535。")
                port = prompts.field(f"Mixed 端口 [{old}]，回车使用默认值，0 返回：", config.port, str(old))
                state = dict(state, port=port)
                if action == "port":
                    return state
                prompts.heading("【4/6】添加代理节点")
            common.req(len(state["nodes"]) < nodes.LIMIT, "节点已达上限。")
            try:
                name, node = node_menu.node_input(state["nodes"])
                return nodes.merge(state, {name: node})
            except common.Cancel:
                if action != "install":
                    raise

    common.req(action == "nodes", "无效操作。")
    names = list(state["nodes"])
    for i, name in enumerate(names, 1):
        current = " [当前]" if name == state["selected"] else ""
        print(i, name, node_menu.protocol(state["nodes"][name]) + current)
    name = names[prompts.number(len(names)) - 1]
    choice = prompts.choose("节点操作", ("切换", "重填配置", "重命名", "删除"), back="返回主菜单")
    if choice == "1":
        return nodes.select(state, name)
    if choice == "2":
        _, node = node_menu.node_input(state["nodes"], replace=name)
        return nodes.merge(state, {name: node}, replace=True)
    if choice == "3":
        return nodes.rename(state, name, node_menu.new_alias(state["nodes"]))
    common.req(name != state["selected"], "请先选中另一个节点再删除。")
    prompts.confirm_word(f"删除节点 {name}", "DELETE")
    return nodes.remove(state, {name}, active=True)


def prepare(path, action):
    state = config.empty() if action == "install" else json.loads((path / "state").read_text())
    updated = edit(state, action)
    conf = config.render(updated, docker=True)
    name = config.label(updated["selected"])
    summary = f"节点 {name} / 共 {len(updated['nodes'])} 个 · HTTP / SOCKS5 dz-singbox:{updated['port']}"
    storage.put(path / "state", storage.js(updated))
    storage.put(path / "config.json", storage.js(conf))
    storage.put(path / "port", str(updated["port"]))
    storage.put(path / "summary", summary + "\n")
    print(summary)


def run(action):
    common.req(sys.stdin.isatty(), "请在交互终端编辑。")
    try:
        prepare(Path("/edit"), action)
    except common.Cancel:
        raise SystemExit(2) from None
    except EOFError:
        raise SystemExit(130) from None
'''

SOURCES['dzsb.download'] = r'''"""Signed SagerNet package acquisition and extraction."""

import hashlib
import http.client
import os
import pathlib
import re
import shutil
import socket
import ssl
import stat
import subprocess
import sys
import tarfile
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from email.utils import parsedate_to_datetime

_SB_PIN = "2C317FBD5D886B4E89BAE8DA6D9152172A2B2F0C"
_SB_REPO = "https://packages.sagernet.org/deb/"
_SB_KEY = "https://packages.sagernet.org/gpg.key"
_SB_HOSTS = {
    "packages.sagernet.org",
    "github.com",
    "release-assets.githubusercontent.com",
    "objects.githubusercontent.com",
}


def package_arch():
    values = dict(
        line.rstrip().split("=", 1)
        for line in pathlib.Path("/etc/os-release").read_text().splitlines()
        if "=" in line
    )
    if values.get("ID", "").strip('"') not in ("debian", "ubuntu"):
        raise RuntimeError("自动安装仅支持 Debian / Ubuntu；未更改系统。")
    arch = subprocess.check_output(
        ["/usr/bin/dpkg", "--print-architecture"], text=True, timeout=10
    ).strip()
    if arch not in ("amd64", "arm64"):
        raise RuntimeError("自动安装仅支持 amd64 / arm64。")
    return arch


def _sb_display(n):
    if n < 1024:
        return f"{n} B"
    return f"{n / 1024:.1f} KiB" if n < 1024**2 else f"{n / 1024**2:.1f} MiB"


def _sb_interactive():
    return sys.stderr.isatty() and "NO_COLOR" not in os.environ and os.environ.get("TERM") != "dumb"


def _sb_progress(label, done, total, final=False):
    interactive = _sb_interactive()
    if total:
        pct = min(100, done * 100 // total)
        bar = ("[" + "#" * (pct // 5) + "-" * (20 - pct // 5) + "] ") if interactive else ""
        msg = f"{label}  {bar}{pct}%  {_sb_display(done)} / {_sb_display(total)}"
    else:
        msg = f"{label}  已下载 {_sb_display(done)}（总量未知）"
    print(
        ("\r" if interactive else "") + msg,
        file=sys.stderr,
        end=("" if interactive and not final else "\n"),
        flush=True,
    )


def _sb_url_ok(url):
    p = urllib.parse.urlsplit(url)
    if (
        p.scheme != "https"
        or p.hostname not in _SB_HOSTS
        or p.port not in (None, 443)
        or p.username
        or p.password
    ):
        raise RuntimeError("软件源重定向到了未授权的地址。")


class _SBRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        _sb_url_ok(newurl)
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def _sb_get(url, out, label, cap, size=None, digest=None):
    _sb_url_ok(url)
    if size is not None and not 0 < size <= cap:
        raise RuntimeError("软件源文件大小超出限制。")
    h, done, last = hashlib.sha256(), 0, time.monotonic()
    op = urllib.request.build_opener(_SBRedirect())
    req = urllib.request.Request(
        url, headers={"User-Agent": "dz-notes-sing-box/1", "Accept-Encoding": "identity"}
    )
    print(f"连接官方软件源，获取{label}…", file=sys.stderr, flush=True)
    try:
        response = op.open(req, timeout=45)
    except urllib.error.HTTPError as err:
        raise RuntimeError(f"{label}下载失败，软件源返回 HTTP {err.code}。") from None
    except (urllib.error.URLError, OSError) as err:
        reason = getattr(err, "reason", err)
        if isinstance(reason, socket.gaierror):
            detail = "域名解析失败，请检查 DNS"
        elif isinstance(reason, TimeoutError):
            detail = "连接超时，请检查服务器外网访问"
        elif isinstance(reason, ssl.SSLCertVerificationError):
            detail = "证书校验失败，请检查 CA 和系统时间"
        else:
            detail = "请检查外网连接与 HTTPS 代理"
        raise RuntimeError(f"{label}下载失败，{detail}。") from None
    with response as res, out.open("xb") as f:
        header = res.headers.get("Content-Length")
        total = size if size is not None else (int(header) if header is not None else None)
        if total is not None and not 0 < total <= cap:
            raise RuntimeError("软件源文件大小异常。")
        if header is not None and int(header) != total:
            raise RuntimeError("软件源长度与签名索引不符。")
        if _sb_interactive():
            _sb_progress(label, 0, total)
        while True:
            block = res.read(128 * 1024)
            if not block:
                break
            done += len(block)
            if done > (total or cap):
                raise RuntimeError("软件源传输的内容过长。")
            f.write(block)
            h.update(block)
            now = time.monotonic()
            if now - last >= (0.15 if _sb_interactive() else 5):
                _sb_progress(label, done, total)
                last = now
        if not done or total is not None and done != total:
            raise RuntimeError("软件源传输不完整。")
        if digest is not None and h.hexdigest() != digest:
            raise RuntimeError("软件源 SHA-256 校验失败。")
        _sb_progress(label, done, total, True)


def _sb_release(w):
    home = w / "gpg"
    home.mkdir(0o700)
    base = [
        "/usr/bin/gpg",
        "--batch",
        "--no-options",
        "--no-autostart",
        "--homedir",
        str(home),
        "--no-auto-key-retrieve",
    ]

    def run(*args):
        p = subprocess.run(
            base + list(args),
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            timeout=30,
        )
        if p.returncode:
            raise RuntimeError("官方软件源签名验证失败；未安装。")
        return p.stdout.decode("utf-8", "replace")

    run("--dearmor", "--output", str(w / "vendor.gpg"), str(w / "key"))
    base.extend(
        ["--no-default-keyring", "--keyring", str(w / "vendor.gpg"), "--trust-model", "always"]
    )
    status = run("--status-fd", "1", "--output", str(w / "release"), "--decrypt", str(w / "signed"))
    good = [line.split() for line in status.splitlines() if line.startswith("[GNUPG:] VALIDSIG ")]
    bad = {"BADSIG", "ERRSIG", "EXPSIG", "EXPKEYSIG", "REVKEYSIG", "NO_PUBKEY", "KEYREVOKED"}
    if (
        len(good) != 1
        or len(good[0]) < 12
        or good[0][-1] != _SB_PIN
        or good[0][9] not in ("8", "9", "10", "11")
        or any(
            s.split()[1] in bad
            for s in status.splitlines()
            if s.startswith("[GNUPG:] ") and len(s.split()) > 1
        )
    ):
        raise RuntimeError("签名无效，或签名者与固定的官方密钥不符。")
    return (w / "release").read_text()


def _sb_index(release, name):
    # Honor the repository's expiry when present; do not silently use expired metadata.
    dates = re.findall(r"^Valid-Until: (.+)$", release, re.M)
    if dates and parsedate_to_datetime(dates[0]).timestamp() < time.time():
        raise RuntimeError("软件源签名索引已过期。")
    sec = re.search(r"^SHA256:\n((?: [^\n]+(?:\n|$))+)", release, re.M)
    rows = [l.split() for l in (sec[1].splitlines() if sec else [])]
    rows = [
        r
        for r in rows
        if len(r) == 3 and r[2] == name and re.fullmatch("[0-9a-f]{64}", r[0]) and r[1].isdecimal()
    ]
    if len(rows) != 1:
        raise RuntimeError("签名索引缺少架构或摘要不唯一。")
    return int(rows[0][1]), rows[0][0]


def _sb_package(idx, arch):
    candidates = []
    for paragraph in re.split(r"\n\s*\n", idx.strip()):
        fields = {}
        for line in paragraph.splitlines():
            if line.startswith((" ", "\t")) or ": " not in line:
                continue
            key, val = line.split(": ", 1)
            if key in fields:
                raise RuntimeError("软件包索引字段重复。")
            fields[key] = val
        v = fields.get("Version", "")
        m = re.fullmatch(r"1\.14\.(0|[1-9][0-9]{0,5})", v)
        if fields.get("Package") == "sing-box" and fields.get("Architecture") == arch and m:
            fn = fields.get("Filename", "")
            if (
                fn != f"pool/v{v}/sing-box_{v}_linux_{arch}.deb"
                or not re.fullmatch("[0-9a-f]{64}", fields.get("SHA256", ""))
                or not fields.get("Size", "").isdecimal()
            ):
                raise RuntimeError("正式版软件包路径或摘要不符合预期。")
            candidates.append((int(m[1]), v, fn, int(fields["Size"]), fields["SHA256"]))
    if not candidates:
        raise RuntimeError("官方索引没有兼容的 1.14.x 稳定版；未安装。")
    candidates.sort(reverse=True)
    if len(candidates) > 1 and candidates[0][0] == candidates[1][0]:
        raise RuntimeError("软件包版本重复。")
    return candidates[0][1:]


def _sb_untar(stream, target, arch):
    # Never extract a pathname supplied by the tar. Only copy raw bytes of a single regular file.
    seen = False
    unpacked = 0
    count = 0
    with tarfile.open(fileobj=stream, mode="r|") as archive:
        for info in archive:
            count += 1
            unpacked += info.size
            path = pathlib.PurePosixPath(info.name)
            if path.is_absolute() or ".." in path.parts or count > 8192 or unpacked > 512 * 1024**2:
                raise RuntimeError("软件包包含不安全的路径或超出解包限制。")
            if str(path) != "usr/bin/sing-box":
                continue
            if seen or not info.isreg() or not 64 <= info.size <= 256 * 1024**2:
                raise RuntimeError("软件包的可执行文件不安全。")
            with archive.extractfile(info) as src, target.open("xb") as wb:
                head = src.read(64)
                machine = 62 if arch == "amd64" else 183
                if (
                    head[:6] != b"\x7fELF\x02\x01"
                    or int.from_bytes(head[18:20], "little") != machine
                ):
                    raise RuntimeError("软件包中的程序架构不匹配。")
                wb.write(head)
                shutil.copyfileobj(src, wb, length=128 * 1024)
            if target.stat().st_size != info.size:
                raise RuntimeError("可执行文件不完整。")
            seen = True
    if not seen:
        raise RuntimeError("官方软件包内没有预期的程序。")


def _sb_extract(w, arch):
    with subprocess.Popen(
        ["/usr/bin/dpkg-deb", "--fsys-tarfile", str(w / "payload.deb")],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
    ) as proc:
        try:
            _sb_untar(proc.stdout, w / "binary", arch)
            # Consume the trailing TAR padding; never parse or execute a maintainer script.
            while proc.stdout.read(64 * 1024):
                pass
            if proc.wait(timeout=30):
                raise RuntimeError("软件包无法解包。")
        finally:
            proc.stdout.close()
            if proc.poll() is None:
                proc.kill()


def fetch_binary(dest: pathlib.Path) -> str:
    """Verify and publish one executable inside caller-owned private staging dir; return version."""
    dest = pathlib.Path(dest)
    published = None
    completed = False
    try:
        st = dest.parent.lstat()
        if (
            not stat.S_ISDIR(st.st_mode)
            or st.st_uid != os.geteuid()
            or st.st_mode & 0o077
            or os.path.lexists(dest)
        ):
            raise RuntimeError("目标必须是当前用户独占临时目录中尚不存在的文件。")
        arch = package_arch()
        with tempfile.TemporaryDirectory(prefix="sb-download-", dir=dest.parent) as td:
            w = pathlib.Path(td)
            dist = _SB_REPO + "dists/*/"
            name = f"*/binary-{arch}/Packages"
            _sb_get(_SB_KEY, w / "key", "发布公钥", 128 * 1024)
            _sb_get(dist + "InRelease", w / "signed", "签名清单", 1024**2)
            n, h = _sb_index(_sb_release(w), name)
            _sb_get(dist + name, w / "idx", "软件包索引", 8 * 1024**2, n, h)
            v, fn, n, h = _sb_package((w / "idx").read_text(), arch)
            _sb_get(_SB_REPO + fn, w / "payload.deb", "下载 sing-box", 192 * 1024**2, n, h)
            _sb_extract(w, arch)
            (w / "binary").chmod(0o755)
            ready = (w / "binary").stat()
            os.link(w / "binary", dest)
            published = (ready.st_dev, ready.st_ino)
        completed = True
        return v
    except RuntimeError:
        raise
    except TimeoutError:
        raise RuntimeError("官方包传输超时，请检查网络后重试。") from None
    except (
        ValueError,
        KeyError,
        UnicodeError,
        OSError,
        subprocess.SubprocessError,
        tarfile.TarError,
        EOFError,
        http.client.HTTPException,
    ):
        raise RuntimeError(
            "未能完成官方软件包的下载或校验。请检查网络及 gpg、dpkg-deb 是否可用。"
        ) from None
    finally:
        # Even a staging-cleanup failure must not leave a new executable on a reported error.
        if published is not None and not completed:
            try:
                st = dest.lstat()
                if (st.st_dev, st.st_ino) == published:
                    dest.unlink()
            except FileNotFoundError:
                pass
'''

SOURCES['dzsb.environment'] = r'''"""Supported platforms, dependency and privilege checks."""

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
'''

SOURCES['dzsb.installer'] = r'''"""Installation, program replacement, ownership checks and removal."""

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
'''

SOURCES['dzsb.main'] = r'''"""Command-line entry and exit codes."""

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
'''

SOURCES['dzsb.node_menu'] = r'''"""Node editor, offline imports and local port prompts."""

import re
from pathlib import Path

from dzsb import (
    changes,
    common,
    config,
    diagnostics,
    nodes,
    prompts,
    protocols,
    storage,
    system,
)


def new_alias(nodes):
    def validate(v):
        config.label(v)
        common.req(v not in nodes, "节点别名重复，请换一个。")
        return v

    return prompts.field("节点别名（请勿填写凭据、域名或账户）：", validate)


def protocol(n):
    return " + ".join(
        [n["type"].upper(), n.get("transport", {}).get("type", "tcp").upper()]
        + (["TLS"] if n.get("tls", {}).get("enabled") else [])
    )


def manual():
    print("每一步输入 0 返回上一项，隐藏字段不会回显。")
    fields = {}

    def read(key):
        if key == "type":
            return {"1": "vless", "2": "vmess"}[prompts.choose("协议", ("VLESS", "VMess"))]
        if key == "server":
            return prompts.field("节点主机（隐藏）：", protocols.validate_server, hidden=True)
        if key == "server_port":
            return prompts.field("节点端口：", lambda v: protocols.number_in_range(
                v, 1, 65535, "端口范围 1–65535。"))
        if key == "uuid":
            return prompts.field("UUID（隐藏）：", lambda v: protocols.manual_node(
                dict(fields, uuid=v))["uuid"], hidden=True)
        if key == "security":
            choice = prompts.choose("加密", ("auto", "AES-GCM", "ChaCha20"), "1")
            return {"1": "auto", "2": "aes-128-gcm", "3": "chacha20-poly1305"}[choice]
        if key == "transport":
            return "ws" if prompts.choose("传输", ("TCP", "WebSocket"), "1") == "2" else "tcp"
        if key == "tls":
            return prompts.yes("启用 TLS 并校验证书？", True)
        prompt = {"path": "WS 路径（隐藏，默认 /）：", "host": "WS Host（隐藏，可空）：",
                  "server_name": "SNI（隐藏，可空）："}[key]

        def check(value):
            if value:
                protocols.manual_node(dict(fields, **{key: value}))
            return value

        return prompts.field(prompt, check, "/" if key == "path" else "", True)

    # Recompute the remaining steps after a change of protocol, transport or TLS.
    history = []
    while True:
        steps = ["type", "server", "server_port", "uuid"]
        if fields.get("type") == "vmess":
            steps.append("security")
        steps.append("transport")
        if fields.get("transport") == "ws":
            steps.extend(["path", "host"])
        steps.append("tls")
        if fields.get("tls"):
            steps.append("server_name")
        if len(history) == len(steps):
            if not fields["tls"]:
                common.note("warn", "未启用 TLS，请确认与服务端配置一致。")
            return protocols.manual_node(fields)
        key = steps[len(history)]
        try:
            value = read(key)
        except common.Cancel:
            if not history:
                raise
            fields.pop(history.pop(), None)
            continue
        if value != "":
            fields[key] = value
        history.append(key)


def suggested_name(remark, node, existing):
    # Never derive a public label from a server, UUID or URL.
    name = re.sub(r"\s+", "_", remark.strip())
    transport = node.get("transport", {})
    private = [node["server"], node["uuid"], node.get("tls", {}).get("server_name", ""),
               transport.get("headers", {}).get("Host", ""), transport.get("path", "")]
    if (not re.fullmatch(r"[\w-]{1,20}", name) or name == "0"
            or any(name.casefold() in field.casefold() for field in private)
            or re.fullmatch(r"[0-9a-fA-F]{12,}", name)):
        name = node["type"].upper()
    result = name
    i = 1
    while result in existing:
        i += 1
        result = f"{name[:17]}-{i}"
    return result


def preview(node, name):
    tls = node.get("tls", {})
    prompts.heading("节点预览 · 尚未保存")
    print("  节点名称  ", name)
    print("  协议与传输", protocol(node))
    print("  远端端口  ", node["server_port"])
    print("  服务器地址、UUID 和路径已隐藏")
    print("  TLS       ", "校验证书" if tls else "未启用")
    if "utls" in tls:
        print("  浏览器指纹", tls["utls"]["fingerprint"])
    if "alpn" in tls:
        print("  ALPN      ", ", ".join(tls["alpn"]))


def link_input():
    print("请粘贴单个 vmess:// 或 vless:// 节点，不支持在线订阅网址。")
    print("粘贴时不回显，按回车解析。输入 0 返回录入方式。")
    while True:
        text = prompts.ask("节点分享链接（隐藏）：", True)
        try:
            return protocols.parse_named_link(text)
        except ValueError as exc:
            common.note("bad", str(exc))
        while True:
            action = prompts.choose("没有保存此节点", ("重新粘贴", "手动填写", "查看支持的格式"), "1")
            if action == "1":
                break
            if action == "2":
                return manual(), ""
            print("VMess 使用 vmess:// 加 Base64 编码的 JSON，要求 aid=0。")
            print("VLESS 示例 vless://UUID@服务器:443?security=tls&type=tcp")
            print("支持 TCP、WebSocket 和普通 TLS，不支持 REALITY、Vision、gRPC。")


def node_input(existing, replace=None):
    print("需要已有的远程节点。名称会显示在菜单中，请勿用凭据作名称。")
    while True:
        method = prompts.choose("选择节点录入方式 · 先选编号，下一步再粘贴链接",
                                ("导入节点分享链接", "手动填写节点参数"), "1")
        try:
            node, remark = link_input() if method == "1" else (manual(), "")
        except common.Cancel:
            continue
        name = replace or suggested_name(remark, node, existing)
        while True:
            preview(node, name)
            choices = ("确认替换当前配置", "重新录入") if replace else (
                "确认使用此节点", "修改节点名称", "重新录入")
            try:
                choice = prompts.choose("", choices, "" if replace else "1", back="返回录入方式")
            except common.Cancel:
                break
            if choice == "1":
                return name, node
            if choice == "2" and not replace:
                try:
                    name = new_alias(existing)
                except common.Cancel:
                    continue
            else:
                break


def add_nodes():
    before = changes.local_state()
    s = before
    while True:
        common.req(len(s["nodes"]) < nodes.LIMIT, "节点已达 64 个。")
        try:
            name, obj = node_input(s["nodes"])
        except common.Cancel:
            if s is before:
                raise
            action = prompts.choose("还有已确认的节点未保存", ("保存已确认节点", "继续添加"),
                                    back="放弃本批并返回主菜单")
            if action == "1":
                break
            continue
        s = nodes.merge(s, {name: obj})
        print("待保存", name, protocol(obj))
        if len(s["nodes"]) == nodes.LIMIT or not prompts.yes("继续添加并一次保存？"):
            break
    changes.commit_nodes(before, s)
    common.note(
        "ok", f"已保存 {len(s['nodes']) - len(before['nodes'])} 个节点，当前选中 {s['selected']}。"
    )
    if not system.active():
        common.note("warn", "服务尚未启动，可进入「服务 / 开机自启」启动。")


def nodes_menu():
    s = config.effective(storage.readstate())
    if not s["nodes"]:
        if prompts.yes("暂无节点，立即添加？", True):
            add_nodes()
        return
    names = list(s["nodes"])
    for i, n in enumerate(names, 1):
        print(f"{i:2d}.", n, protocol(s["nodes"][n]), "[当前]" if n == s["selected"] else "")
    n = names[prompts.number(len(names)) - 1]
    node = s["nodes"][n]
    print(f"{n}   {protocol(node)}   远端端口 {node['server_port']}   主机及凭据已隐藏")
    if s["mode"] != "local":
        common.note("warn", "TUN 运行时仅可查看，修改前请切回本地模式。")
        return
    k = prompts.choose("节点操作", ("切换", "重填配置", "重命名", "删除", "测试当前节点"), back="返回主菜单")
    if k == "5":
        common.req(n == s["selected"], "仅测试正在使用的节点，请先切换。")
        if prompts.yes("通过当前节点访问 https://example.com/？"):
            diagnostics.proxy_test()
        return
    before = s
    if k == "1":
        if n == s["selected"]:
            common.note("ok", "已经选中该节点。")
            return
        if system.active() and not prompts.yes("切换会重启服务，继续？"):
            raise common.Cancel()
        s = nodes.select(s, n)
    elif k == "2":
        if (
            n == s["selected"]
            and system.active()
            and not prompts.yes("更改当前节点将重启服务，继续？")
        ):
            raise common.Cancel()
        _, obj = node_input(s["nodes"], replace=n)
        s = nodes.merge(s, {n: obj}, replace=True)
    elif k == "3":
        name = new_alias(s["nodes"])
        s = nodes.rename(s, n, name)
    else:
        s = nodes.remove(s, {n}, active=system.active())
        prompts.confirm_word(f"从当前配置删除 {n}，历史与快照可能仍保留凭据", "DELETE")

    changes.commit_nodes(before, s)
    common.note("ok", "已保存。当前节点 " + (s["selected"] or "无"))


def pick_port(old, live=False):
    def validate(v):
        p = config.port(v)
        if p != old or not live:
            system.socket_free(p)
        return p

    return prompts.field(f"Mixed 端口 1024–65535，回车使用 {old}，0 返回：", validate, str(old))


def port_menu():
    s = changes.local_state()
    live = system.active()
    p = pick_port(s["port"], live)
    if p == s["port"]:
        return
    if live and not prompts.yes("修改端口将重启服务，继续？"):
        raise common.Cancel()
    changes.commit_nodes(s, dict(s, port=p))
    common.note("ok", f"监听地址已设为 127.0.0.1:{p}，请同步修改应用设置。")


def import_bundle():
    before = changes.local_state()
    print("从本机导入多行 VLESS / VMess 分享链接或 Base64 订阅文件。")
    print("文件应为 root 所有、权限 600。使用相同前缀可按编号更新已有节点。")
    path = Path(prompts.ask("文件绝对路径（隐藏）：", True))
    common.req(path.is_absolute(), "请指定绝对路径。")
    storage.trusted(path)
    common.req(not path.stat().st_mode & 0o077, "请将订阅文件权限设置为 600。")
    with path.open("rb") as f:
        items = protocols.parse_bundle(f.read(1024 * 1024 + 1))
    prefix = config.label(prompts.ask("节点前缀（最多 17 个字符）："))
    common.req(len(prefix) <= 17, "前缀过长。")
    incoming = {f"{prefix}-{i:02d}": n for i, n in enumerate(items, 1)}
    duplicates = incoming.keys() & before["nodes"].keys()
    s = nodes.merge(before, incoming, replace=True)
    print(f"共 {len(items)} 个节点，按文件顺序命名。未列出的已有节点不会被删除。")
    if duplicates:
        print("将覆盖同名节点：", ", ".join(sorted(duplicates)))
    if config.render(before) != config.render(s) and system.active():
        common.note("warn", "当前节点配置将改变，服务会重启。")
    prompts.confirm_word("确认本次导入", "IMPORT")
    changes.commit_nodes(before, s)
    common.note("ok", "已导入。原始文件仍由你保管。")


def bulk_remove():
    before = changes.local_state()
    names = list(before["nodes"])
    common.req(names, "暂无节点。")
    for i, n in enumerate(names, 1):
        print(i, n, "[当前]" if n == before["selected"] else "")
    ids = prompts.ask("待删除的节点编号（以逗号分隔）：").split(",")
    chosen = {
        names[protocols.number_in_range(v.strip(), 1, len(names), "无效编号。") - 1] for v in ids
    }
    s = nodes.remove(before, chosen, active=system.active())
    print("即将删除", ", ".join(sorted(chosen)))
    prompts.confirm_word("从当前配置中删除，历史和快照可能仍保留凭据", "DELETE")

    changes.commit_nodes(before, s)
    common.note("ok", "已保存节点列表。")
'''

SOURCES['dzsb.nodes'] = r'''"""Pure edits for validated node definitions. Callers commit after confirmation."""

from dzsb import common, config

LIMIT = 64


def merge(state, incoming, *, replace=False):
    common.req(incoming, "节点清单为空。")
    for name in incoming:
        config.label(name)
    common.req(replace or not state["nodes"].keys() & incoming.keys(), "节点别名重复。")
    updated = {**state["nodes"], **incoming}
    common.req(len(updated) <= LIMIT, "最多支持 64 个节点，未保存。")
    return dict(state, nodes=updated, selected=state["selected"] or next(iter(updated)))


def select(state, name):
    common.req(name in state["nodes"], "没有这个节点。")
    return dict(state, selected=name)


def rename(state, old, new):
    current = state["nodes"]
    config.label(new)
    common.req(old in current and new not in current, "节点不存在或别名重复。")
    updated = {new if key == old else key: value for key, value in current.items()}
    selected = new if state["selected"] == old else state["selected"]
    return dict(state, nodes=updated, selected=selected)


def remove(state, names, *, active):
    common.req(names and names <= state["nodes"].keys(), "没有这个节点。")
    selected = state["selected"]
    common.req(not active or selected not in names, "请先切换或停止当前节点。")
    updated = {k: v for k, v in state["nodes"].items() if k not in names}
    if selected in names:
        selected = next(iter(updated), None)
    return dict(state, nodes=updated, selected=selected)
'''

SOURCES['dzsb.operations'] = r'''"""Interactive setup, updates, service commands, history and diagnostics."""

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
'''

SOURCES['dzsb.prompts'] = r'''"""Interactive input with explicit cancellation and non-echoed secrets."""

import getpass
import sys

from dzsb import common, protocols


def secret(p):
    common.req(sys.stdin.isatty(), "含节点资料的操作只接受交互终端，无回显；不接受管道。")
    import warnings

    with warnings.catch_warnings():
        warnings.simplefilter("error", getpass.GetPassWarning)
        try:
            return getpass.getpass(p)
        except getpass.GetPassWarning:
            raise ValueError("终端无法关闭回显，已拒绝录入。") from None


def ask(prompt, hidden=False):
    prompt = common.paint(prompt, "prompt")
    value = (secret(prompt) if hidden else input(prompt)).strip()
    if value == "0":
        raise common.Cancel()
    return value


def field(prompt, validate, default="", hidden=False):
    while True:
        try:
            return validate(ask(prompt, hidden) or default)
        except ValueError as exc:
            common.note("bad", str(exc))


def heading(title):
    print(common.paint("\n" + title, "accent"))


def option(key, label, default="", danger=False):
    color = "bad" if danger else "ok" if key == default else "dim" if key == "0" else "txt"
    suffix = "（默认，回车即可）" if key == default else ""
    prefix = "  " + common.paint(key + ".", "number") + " "
    print(prefix + common.paint(label + suffix, color))


def choose(title, labels, default="", *, start=1, back="返回上一步"):
    keys = [str(i) for i in range(start, start + len(labels))]
    if title:
        heading(title)
    for key, label in zip(keys, labels):
        option(key, label, default, label.startswith(("删除", "清理")))
    option("0", back)

    def valid(v):
        common.req(v in keys, "请输入上方选项编号。")
        return v

    return field("请选择" + (f" [{default}]" if default else "") + "：", valid, default)


def number(n):
    option("0", "返回上一步")
    return field(
        "请选择：", lambda v: protocols.number_in_range(v, 1, n, "编号超出范围。")
    )


def yes(title, default=False):
    while True:
        value = ask(title + (" [Y/n] 回车选是：" if default else " [y/N] 回车选否：")).lower()
        if not value:
            return default
        if value in ("y", "yes", "n", "no"):
            return value.startswith("y")
        common.note("warn", "请输入 y 或 n，0 取消。")


def confirm_word(title, word):
    if ask(f"{title}。输入 {word} 确认：") != word:
        raise common.Cancel()
'''

SOURCES['dzsb.protocols'] = r'''"""Offline validation and decoding for VMess, VLESS and subscription files."""

import base64
import binascii
import ipaddress
import json
import re
import unicodedata
import urllib.parse

from dzsb import common


class _NodeError(ValueError):
    pass


def _n_fail(message):
    raise _NodeError(message)


def _n_text(s, cap, message, space=False):
    if (
        not isinstance(s, str)
        or not (0 < len(s) <= cap)
        or any(unicodedata.category(c)[0] == "C" or (not space and c.isspace()) for c in s)
    ):
        _n_fail(message)
    return s


def validate_server(s):
    _n_text(s, 253, "服务器地址或主机名格式不正确。")
    if "%" not in s:
        try:
            return str(ipaddress.ip_address(s))
        except ValueError:
            pass
    if (
        not s.isascii()
        or re.fullmatch(r"[\d.]+", s)
        or not all(
            re.fullmatch(r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?", label)
            for label in s.split(".")
        )
    ):
        _n_fail("服务器地址或主机名格式不正确。")
    return s.lower()


def number_in_range(v, lo, hi, err):
    if type(v) is str and re.fullmatch(r"[0-9]{1,5}", v):
        v = int(v)
    if type(v) is not int or not lo <= v <= hi:
        _n_fail(err)
    return v


def _ws_path(path):
    if not isinstance(path, str) or not path:
        _n_fail("WebSocket 路径应为字符串，例如 /ws。")
    if re.match(r"[A-Za-z][A-Za-z0-9+.-]*:", path):
        _n_fail("WebSocket 路径只需填写 /ws 这样的路径，请勿填写完整网址。")
    # v2rayN may export a WS path without its leading slash.
    if not path.startswith("/"):
        path = "/" + path
    if len(path) > 2048:
        _n_fail("WebSocket 路径连同开头的 / 不能超过 2048 个字符。")
    if not path.isascii():
        _n_fail("WebSocket 路径只支持 ASCII，非 ASCII 字符请先做 URL 编码。")
    if not path.isprintable() or " " in path:
        _n_fail("WebSocket 路径不能含空白或控制字符，请检查空格和换行。")
    if "\\" in path or "#" in path:
        _n_fail("WebSocket 路径不能包含反斜杠或 #，请核对路径。")
    return path


def manual_node(fields: dict) -> dict:
    if type(fields) is not dict or fields.keys() - {
        "type",
        "server",
        "server_port",
        "uuid",
        "transport",
        "tls",
        "server_name",
        "host",
        "path",
        "security",
        "alter_id",
    }:
        _n_fail("节点字段不合法或含不支持的选项。")
    kind = fields.get("type")
    if kind not in ("vless", "vmess"):
        _n_fail("仅支持 VLESS 和 VMess 节点。")
    ident = fields.get("uuid")
    if not isinstance(ident, str) or not re.fullmatch(
        r"[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}", ident
    ):
        _n_fail("节点 UUID 格式不正确。")
    out = dict(
        type=kind,
        tag="proxy",
        server=validate_server(fields.get("server")),
        server_port=number_in_range(
            fields.get("server_port"), 1, 65535, "端口应为 1 到 65535 的整数。"
        ),
        uuid=ident.lower(),
    )
    if kind == "vmess":
        cipher = fields.get("security", "auto")
        if cipher not in ("auto", "aes-128-gcm", "chacha20-poly1305"):
            _n_fail("不支持此 VMess 加密选项。")
        out.update(
            security=cipher,
            alter_id=number_in_range(
                fields.get("alter_id", 0), 0, 0, "仅支持 AEAD VMess（alter_id 为零）。"
            ),
        )
    elif "security" in fields or "alter_id" in fields:
        _n_fail("VLESS 不能使用 VMess 专属字段。")
    tls = fields.get("tls", False)
    if type(tls) is not bool or not tls and "server_name" in fields:
        _n_fail("TLS 或 SNI 选项无效。")
    if tls:
        out["tls"] = {"enabled": True, "insecure": False}
        if "server_name" in fields:
            out["tls"]["server_name"] = validate_server(fields["server_name"])
    transport = fields.get("transport", "tcp")
    if transport not in ("ws", "tcp"):
        _n_fail("仅支持普通 TCP 和 WebSocket。")
    if transport == "ws":
        tr = dict(type="ws", path=_ws_path(fields.get("path", "/")))
        if "host" in fields:
            # WS Host header: single DNS/IP authority, no credentials, ports optional.
            h = _n_text(fields["host"], 260, "WebSocket Host 不合法。")
            m = re.fullmatch(r"(?:\[([A-Fa-f0-9:./]+)\]|([A-Za-z0-9.-]+))(?::([0-9]{1,5}))?", h)
            if not m or (m[1] and ":" not in m[1]):
                _n_fail("WebSocket Host 不合法。")
            validate_server(m[1] or m[2])
            if m[3]:
                number_in_range(m[3], 1, 65535, "WebSocket Host 端口不合法。")
            tr["headers"] = {"Host": h}
        out["transport"] = tr
    elif "path" in fields or "host" in fields:
        _n_fail("只有 WebSocket 模式可以设置 Host 和路径。")
    return out


def _n_unique(items):
    d = {}
    for key, value in items:
        if key in d:
            _n_fail("节点包含重复字段。")
        d[key] = value
    return d


def _n_ws_tls(f, path, host, sni):
    for k, v in (("path", path), ("host", host), ("server_name", sni)):
        if v != "":
            f[k] = v
    return manual_node(f)


def _n_parse_vless(text):
    u = urllib.parse.urlsplit(text)
    if u.path or u.netloc.count("@") != 1 or u.password is not None or not u.port or not u.hostname:
        _n_fail("VLESS 节点地址格式不正确。")
    authority = u.netloc.split("@", 1)[1]
    if not re.fullmatch(r"(?:\[[0-9A-Fa-f:.]+\]|[A-Za-z0-9.-]+):[0-9]{1,5}", authority):
        _n_fail("VLESS 地址应显式包含主机与端口。")
    if re.search(r"%(?![0-9A-Fa-f]{2})", text):
        _n_fail("链接的百分号编码不正确。")
    remark = ""
    if u.fragment:
        remark = _n_text(
            urllib.parse.unquote(u.fragment, errors="strict"), 256, "节点备注格式不正确。", True
        )
    q = _n_unique(
        urllib.parse.parse_qsl(
            u.query, keep_blank_values=True, strict_parsing=True, max_num_fields=16, errors="strict"
        )
    )
    if q.keys() - {"type", "security", "encryption", "path", "host", "sni", "headerType", "flow"}:
        known = {
            "fp",
            "alpn",
            "pbk",
            "sid",
            "spx",
            "serviceName",
            "allowInsecure",
            "packetEncoding",
        }
        unsupported = sorted(q.keys() & known)
        _n_fail(
            "VLESS 链接含不支持的字段"
            + (" " + ", ".join(unsupported) if unsupported else "")
            + "。"
        )
    if (
        q.get("security", "none") not in ("tls", "none")
        or q.get("encryption", "none") != "none"
        or q.get("flow", "") != ""
        or q.get("headerType", "none") not in ("none", "")
    ):
        _n_fail("不支持该 VLESS 安全、传输伪装或流控选项。")
    f = dict(
        type="vless",
        uuid=u.username,
        server=u.hostname,
        server_port=u.port,
        transport=q.get("type", "tcp"),
        tls=q.get("security") == "tls",
    )
    return _n_ws_tls(f, q.get("path", ""), q.get("host", ""), q.get("sni", "")), remark


def _vmess_tls(node, data):
    # Never turn a share link into permission to bypass certificate verification.
    flag = data.get("insecure", False)
    if not (flag is False or type(flag) is int and flag == 0 or flag in ("0", "false")):
        _n_fail("VMess insecure 仅接受 0 或 false，请使用启用证书校验的节点。")
    fp = data.get("fp", "")
    alpn = data.get("alpn", "")
    if fp == "" and alpn in ("", []):
        return
    if "tls" not in node:
        _n_fail("VMess fp 和 alpn 需要 tls=tls，请核实节点的 TLS 设置。")
    if fp != "":
        if fp not in ("chrome", "firefox", "safari", "edge", "ios", "android",
                      "360", "qq", "random", "randomized"):
            _n_fail("VMess fp 不受支持，请检查浏览器指纹（如 chrome、firefox、safari）。")
        node["tls"]["utls"] = dict(enabled=True, fingerprint=fp)
    if alpn not in ("", []):
        if isinstance(alpn, str):
            alpn = [part.strip() for part in alpn.split(",")]
        if (not isinstance(alpn, list) or len(alpn) > 3
                or any(p not in ("h2", "http/1.1", "h3") for p in alpn)
                or len(set(alpn)) != len(alpn)):
            _n_fail("VMess alpn 请使用不重复的 h2、http/1.1 或 h3，以逗号分隔或使用数组。")
        node["tls"]["alpn"] = alpn


def _n_parse_vmess(text):
    raw = text[len("vmess://") :]
    if not re.fullmatch(r"[a-zA-Z0-9+/_-]+={0,2}", raw) or ("=" in raw and len(raw) % 4):
        _n_fail("VMess 链接 Base64 格式不正确。")
    if any(c in raw for c in "-_") and any(c in raw for c in "+/"):
        _n_fail("VMess 链接 Base64 字符集混用。")
    data = base64.b64decode(raw + "=" * (-len(raw) % 4), altchars=b"-_", validate=True)
    v = json.loads(data.decode("utf-8"), object_pairs_hook=_n_unique)
    if type(v) is not dict:
        _n_fail("VMess 内容应为单个 JSON 对象。")
    unknown = v.keys() - {
        "v",
        "ps",
        "add",
        "port",
        "id",
        "aid",
        "scy",
        "net",
        "type",
        "host",
        "path",
        "tls",
        "sni",
        "alpn",
        "fp",
        "insecure",
    }
    if unknown:
        known = unknown & {"allowInsecure", "serviceName", "packetEncoding", "flow", "pbk", "sid"}
        hint = "、".join(sorted(known)) if known else "未知字段（内容已隐藏）"
        _n_fail(f"VMess 含不支持的参数 {hint}，请检查分享格式。")
    if v.get("v", "2") not in ("2", 2):
        _n_fail("VMess v 仅支持版本 2。")
    if v.get("type", "none") not in ("none", ""):
        _n_fail("VMess type 不支持传输伪装。")
    if v.get("tls", "") not in ("tls", "none", ""):
        _n_fail("VMess tls 仅支持普通 TLS 或不启用。")
    if v.get("ps", "") != "":
        _n_text(v["ps"], 256, "节点备注格式不正确。", True)
    f = dict(
        type="vmess",
        uuid=v.get("id"),
        server=v.get("add"),
        server_port=v.get("port"),
        transport=v.get("net", "tcp"),
        security=v.get("scy", "auto"),
        alter_id=v.get("aid", 0),
        tls=v.get("tls") == "tls",
    )
    node = _n_ws_tls(f, v.get("path", ""), v.get("host", ""), v.get("sni", ""))
    _vmess_tls(node, v)
    return node, v.get("ps", "")


def parse_named_link(text: str):
    _n_text(text, 16384, "节点链接有空格、控制字符、过长或为空。")
    try:
        if text.startswith("vless://"):
            return _n_parse_vless(text)
        if text.startswith("vmess://"):
            return _n_parse_vmess(text)
        if text.startswith(("http://", "https://")):
            _n_fail("这里需要单个节点，不能导入在线订阅网址。请从客户端复制节点分享链接。")
        _n_fail("仅支持 vless:// 和 vmess:// 节点链接。")
    except _NodeError:
        raise
    except (ValueError, TypeError, OverflowError, RecursionError, binascii.Error):
        pass
    # Raise outside exception handler; traceback never contains decoder input.
    _n_fail("节点链接解码失败，请检查编码或字段。")


def parse_link(text: str) -> dict:
    return parse_named_link(text)[0]


def parse_bundle(raw):
    # Accept only lines of already supported share links or a single Base64 wrapper.
    common.req(0 < len(raw) <= 1024 * 1024, "订阅文件为空或超过 1 MiB。")
    raw = raw.strip()
    if not raw.startswith((b"vless://", b"vmess://")):
        try:
            block = b"".join(raw.split())
            raw = base64.b64decode(block + b"=" * (-len(block) % 4), altchars=b"-_", validate=True)
        except ValueError:
            raise ValueError("订阅格式应为多行分享链接或其 Base64 编码。") from None
    try:
        lines = [v.strip() for v in raw.decode("utf-8").splitlines() if v.strip()]
    except UnicodeError:
        raise ValueError("订阅文件必须采用 UTF-8 编码。") from None
    common.req(0 < len(lines) <= 64, "每次可导入 1–64 个节点。")
    result = []
    for i, line in enumerate(lines, 1):
        try:
            result.append(parse_link(line))
        except _NodeError as exc:
            raise ValueError(f"第 {i} 个节点无效，未导入。{exc}") from None
    return result
'''

SOURCES['dzsb.storage'] = r'''"""Owned files, version pointers and validated configuration history."""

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
'''

SOURCES['dzsb.system'] = r'''"""Systemd integration, process identity and listener verification."""

import re
import socket
import time
from pathlib import Path

from dzsb import common, config, context, storage


def ctl(*args, **k):
    return common.run("systemctl", *args, **k)


def active():
    return ctl("is-active", "--quiet", context.paths.unit.name, check=False).returncode == 0


def running_owned():
    if not active():
        return 0
    return int(ctl("show", "-p", "MainPID", "--value", context.paths.unit.name).stdout.strip())


def conflicts():
    result = common.run("pgrep", "-x", "sing-box", check=False)
    common.req(result.returncode in (0, 1), "无法可靠检测其他 sing-box 实例。")
    own = running_owned()
    common.req(
        all(int(p) == own for p in result.stdout.split()), "检测到其他 sing-box 实例，拒绝接管。"
    )
    entries = (
        ctl("list-units", "--type=service", "--state=active,activating", "--no-legend", "--plain")
        .stdout.lower()
        .splitlines()
    )
    common.req(
        not any(
            re.search(
                r"\b(?:sing-box|singbox|xray|v2ray|mihomo|clash|tailscale|zerotier|warp-svc|wg-quick|openvpn)",
                x.split()[0],
            )
            for x in entries
            if x.split() and x.split()[0] != context.paths.unit.name
        ),
        "存在其他代理/VPN 服务，拒绝自动共存。",
    )


def socket_free(p):
    with socket.socket() as so:
        try:
            # Match the Linux TCP listener after a server-initiated close.
            # SO_REUSEADDR tolerates TIME_WAIT without sharing an active listener.
            so.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            so.bind(("127.0.0.1", p))
        except OSError:
            raise ValueError(f"127.0.0.1:{p} 无法绑定，请检查占用或修改本地端口。") from None


def restart_verify(action="restart"):
    ctl(action, context.paths.unit.name)
    p = storage.readstate()["port"]
    for _ in range(20):
        if active():
            try:
                with socket.create_connection(("127.0.0.1", p), timeout=0.3):
                    pass
                pid = running_owned()
                listeners = common.run("ss", "-Hlnpt", f"sport = :{p}").stdout
                if (
                    pid
                    and f"pid={pid}," in listeners
                    and Path(f"/proc/{pid}/exe").samefile(context.paths.root / "core")
                ):
                    return
            except OSError:
                pass
        time.sleep(0.2)
    raise ValueError("服务未就绪：检查本地端口、服务状态或 TUN 权限。")


def owned_service():
    storage.owned()
    path = ctl("show", "-p", "FragmentPath", "--value", context.paths.unit.name).stdout.strip()
    drop = ctl("show", "-p", "DropInPaths", "--value", context.paths.unit.name).stdout.strip()
    common.req(path == str(context.paths.unit) and not drop, "服务单元路径/覆盖异常；拒绝接管。")


def service(action):
    owned_service()
    storage.no_pending()
    s = storage.readstate()
    if action == "stop":
        if active():
            ctl("stop", context.paths.unit.name)
        if s["mode"] != "local":
            storage.select(s["fallback"])
            (context.paths.root / "confirmed").unlink(missing_ok=True)
        return
    if action == "disable":
        ctl("disable", context.paths.unit.name)
        return
    config.local_required(s)
    common.req(s["selected"], "先添加节点。")
    conflicts()
    if action == "enable":
        ctl("enable", context.paths.unit.name)
        return
    common.req(action in ("start", "restart"), "无效服务动作。")
    if not active():
        socket_free(s["port"])
    restart_verify(action)


def instance():
    return [storage.boot(), storage.current(), running_owned()]
'''

SOURCES['dzsb.tun'] = r'''"""TUN network checks, time-limited trial and independent recovery."""
'''

SOURCES['dzsb.tun.probe'] = r'''"""Network preflight, SSH sessions and kernel route verification."""

import ipaddress
import json
import os
import socket
import time
from pathlib import Path

from dzsb import common, config, system


def tun_targets(s):
    nets = (
        config.cidrs(",".join(s["include"]))
        if s["mode"] == "split"
        else ["192.0.2.0/24", "2001:db8::/32"]
    )
    excludes = list(map(ipaddress.ip_network, s["exclude"]))
    ans = []
    for item in nets:
        net = ipaddress.ip_network(item)
        size = net.num_addresses
        # Only ask the kernel to look up a route; no packet goes to the probe address.
        choices = [
            net.network_address + min(i, size - 1) for i in (1, 17, size // 2, max(0, size - 2), 0)
        ]
        addr = next(
            (p for p in choices if not any(p.version == e.version and p in e for e in excludes)),
            None,
        )
        common.req(addr is not None, "找不到未被排除的路由验证地址，拒绝试用。")
        probe = str(addr)
        r = common.run("ip", "-j", "-" + str(addr.version), "route", "get", probe, check=False)
        reachable = r.returncode == 0 and bool(json.loads(r.stdout)[0].get("dev"))
        if not reachable:
            common.req(
                s["mode"] == "global" and r.returncode != 0 and "unreachable" in r.stderr.lower(),
                "无法确认切换前基础路由。",
            )
        ans.append(dict(ip=probe, required=reachable))
    common.req(any(x["required"] for x in ans), "没有可验证的出站地址族。")
    return ans


def wait_tun_path(s):
    """The Mixed listener can accept connections before the kernel installs TUN routes."""
    deadline = time.monotonic() + 4
    while True:
        try:
            verify_tun_path(s)
            return
        except ValueError:
            if time.monotonic() >= deadline or not system.active():
                raise
            time.sleep(0.2)


def verify_tun_path(s):
    r = common.run("ip", "-j", "-d", "link", "show", "dev", "dzsb0")
    links = json.loads(r.stdout)
    common.req(
        len(links) == 1
        and links[0].get("ifname") == "dzsb0"
        and "UP" in links[0].get("flags", [])
        and links[0].get("linkinfo", {}).get("info_kind") == "tun",
        "TUN 接口未正确建立。",
    )
    count = 0
    for p in s["probes"]:
        addr = ipaddress.ip_address(p["ip"])
        rr = common.run("ip", "-j", "-" + str(addr.version), "route", "get", str(addr), check=False)
        if rr.returncode != 0 and not p["required"] and "unreachable" in rr.stderr.lower():
            continue
        common.req(rr.returncode == 0 and bool(rr.stdout.strip()), "TUN 目的路由不可达。")
        routes = json.loads(rr.stdout)
        common.req(
            len(routes) == 1 and routes[0].get("dev") == "dzsb0",
            "目的路由未经过 dzsb0，拒绝保留 TUN。",
        )
        count += 1
    common.req(count > 0, "未能验证任何 TUN 路由。")


def ssh_end(x):
    host, pt = x.rsplit(":", 1)
    host = host.strip("[]")
    addr = ipaddress.ip_address(host)
    if isinstance(addr, ipaddress.IPv6Address) and addr.ipv4_mapped:
        addr = addr.ipv4_mapped
    return str(addr), int(pt)


def ssh_session():
    # SSH_CONNECTION alone can be stale; match it to established kernel sockets.
    try:
        a, b, c, d = os.environ.get("SSH_CONNECTION", "").split()
        peer = (str(ipaddress.ip_address(a)), int(b))
        local = (str(ipaddress.ip_address(c)), int(d))
        common.req(1 <= peer[1] <= 65535 and 1 <= local[1] <= 65535, "SSH 元信息异常。")
        matches = []
        for line in common.run("ss", "-Hnt", "state", "established").stdout.splitlines():
            w = line.split()
            if len(w) < 4:
                continue
            l = ssh_end(w[-2])
            r = ssh_end(w[-1])
            if l == local:
                matches.append(list(r))
        if list(peer) in matches:
            return dict(peer=peer[0], port=peer[1], host=local[0], ssh=local[1], existing=matches)
    except (ValueError, OSError):
        pass
    return None


def ipj(f, *args):
    return json.loads(common.run("ip", "-j", "-" + f, *args).stdout)


def tun_probe(node):
    sess = ssh_session()
    common.req(
        sess, "未验证当前 SSH TCP 连接；保留 SSH_CONNECTION，且从有备用控制台的 SSH 会话操作。"
    )
    common.req(Path("/dev/net/tun").is_char_device(), "无 /dev/net/tun。")
    system.conflicts()
    links = json.loads(common.run("ip", "-j", "-d", "link", "show").stdout)
    forbidden = {
        "tun",
        "wireguard",
        "vrf",
        "veth",
        "bridge",
        "vxlan",
        "gre",
        "ipip",
        "sit",
        "xfrm",
        "macvlan",
        "ipvlan",
    }
    common.req(
        not any(
            x.get("ifname") == "dzsb0" or x.get("linkinfo", {}).get("info_kind") in forbidden
            for x in links
        ),
        "现有 TUN/VPN/容器网络或桥接拓扑，不自动切换。",
    )
    # This manager supports a simple single-host network, not a router or a VM host.
    for path in ("/proc/sys/net/ipv4/ip_forward", "/proc/sys/net/ipv6/conf/all/forwarding"):
        common.req(
            not Path(path).exists() or Path(path).read_text().strip() == "0",
            "检测到转发/网关用途，不启用 TUN。",
        )
    reserved = [
        "0.0.0.0/8",
        "10.0.0.0/8",
        "100.64.0.0/10",
        "127.0.0.0/8",
        "169.254.0.0/16",
        "172.16.0.0/12",
        "192.168.0.0/16",
        "224.0.0.0/4",
        "240.0.0.0/4",
        "::/128",
        "::1/128",
        "fc00::/7",
        "fe80::/10",
        "ff00::/8",
    ]
    reserved += [str(ipaddress.ip_network(x[0])) for x in sess["existing"]]
    lots = [ipaddress.ip_network("198.18.75.0/30"), ipaddress.ip_network("fd57:7a9e:1133::/126")]
    # Refuse custom policies, active routing-table collisions and overlapping local links.
    for fam in ("4", "6"):
        rules = ipj(fam, "rule", "show")
        common.req(
            all(
                str(x.get("table")) in ("main", "local", "default", "253", "254", "255")
                and int(x.get("priority", -1)) in (0, 32766, 32767)
                and x.get("src", "all") == "all"
                for x in rules
            ),
            "已有自定义策略路由，不启用 TUN。",
        )
        routes = ipj(fam, "route", "show", "table", "all")
        for r in routes:
            common.req(
                str(r.get("table", "main")) in ("main", "default", "local", "253", "254", "255"),
                "已有非标准路由表，不启用 TUN。",
            )
            dest = r.get("dst", "default")
            if dest == "default":
                continue
            try:
                n = ipaddress.ip_network(dest, strict=False)
            except ValueError:
                raise ValueError("无法识别已有系统路由。") from None
            common.req(
                not any(n.version == q.version and n.overlaps(q) for q in lots),
                "TUN 地址与已有网段重叠。",
            )
            reserved.append(str(n))
    dns = [
        x.split()[1]
        for x in Path("/etc/resolv.conf").read_text().splitlines()
        if len(x.split()) >= 2 and x.split()[0] == "nameserver"
    ]
    # systemd-resolved's stub does not identify the real upstreams: don't promise DNS-direct unless known.
    if any(ipaddress.ip_address(x.split("%")[0]).is_loopback for x in dns):
        rr = common.run("resolvectl", "dns").stdout
        extra = [
            w
            for line in rr.splitlines()
            for w in line.partition(": ")[2].split()
            if config.is_ip(w.split("%")[0])
        ]
        common.req(extra, "无法识别本机 DNS 上游；拒绝 TUN。")
        dns += extra
    common.req(dns, "无可验证的 DNS 上游。")
    reserved += [str(ipaddress.ip_network(x.split("%")[0])) for x in dns]
    try:
        ips = list(
            dict.fromkeys(
                x[4][0].split("%")[0]
                for x in socket.getaddrinfo(
                    node["server"], node["server_port"], type=socket.SOCK_STREAM
                )
            )
        )
    except OSError:
        raise ValueError("无法在切换前解析节点。") from None
    common.req(bool(ips), "无法解析节点。")
    viable = []
    for addr in ips:
        x = common.run("ip", "-j", "route", "get", addr, check=False)
        if x.returncode == 0 and json.loads(x.stdout)[0].get("dev") not in ("lo", "dzsb0", None):
            viable.append(addr)
    common.req(viable, "节点没有可验证的外发路由。")
    reserved += [str(ipaddress.ip_network(x)) for x in ips]
    dev = ipj(str(ipaddress.ip_address(sess["peer"]).version), "route", "get", sess["peer"])[0].get(
        "dev"
    )
    common.req(dev and dev not in ("lo", "dzsb0"), "管理连接不是可保护的直连路由。")
    # Also exempt remote IPs currently connected to other services; new Internet-facing
    # inbound clients cannot be predicted. Operator must not use this mode on a public server.
    for line in common.run("ss", "-Hnt", "state", "established").stdout.splitlines():
        w = line.split()
        if len(w) >= 4:
            try:
                reserved.append(str(ipaddress.ip_network(ssh_end(w[-1])[0])))
            except ValueError:
                raise ValueError("无法保护已有连接，拒绝 TUN。") from None
    return sess, dev, viable[0], sorted(set(reserved))


def check_split(include, excluded):
    for dest in include:
        n = ipaddress.ip_network(dest)
        common.req(
            not any(
                n.version == x.version and n.subnet_of(x)
                for x in map(ipaddress.ip_network, excluded)
            ),
            "分流清单中的网段完全在直连保护范围内。",
        )
'''

SOURCES['dzsb.tun.recovery'] = r'''"""Boot-time routing decision and recovery independent of menus and downloads."""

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
'''

SOURCES['dzsb.tun.trial'] = r'''"""Time-limited TUN activation and second-session confirmation."""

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
        probe.wait_tun_path(s)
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
'''


def load_client():
    sys.meta_path.insert(0, EmbeddedModules())
    from dzsb import context, main

    context.artifact = Path(__file__).resolve()
    return main


if __name__ == "__main__":
    load_client().entry()
