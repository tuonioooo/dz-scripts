# Host-side Docker adapter. Never forward the daemon socket to a container.
fail() { echo "[!] $*" >&2; exit 1; }

check_network() {
    driver=$(docker network inspect 1panel-network --format '{{.Driver}}') ||
        fail "请先在 1Panel 检查外部网络 1panel-network。"
    [ "$driver" = bridge ] || fail "1panel-network 必须是 bridge 网络。"
}

images() {
    count=0
    for tag in "$py311" "$py312"; do
        if docker image inspect "$tag" >/dev/null 2>&1; then
            count=$((count+1))
            if [ "$count" = 1 ]; then first=$tag; fi
            echo "$count  $tag"
        fi
    done
    [ "$count" != 0 ] || fail "请预先准备 $py311 或 $py312。"
}

choose_image() {
    echo "选择本机已有的 Python 镜像（不拉取）"
    images
    printf '镜像编号 [1]，0 取消 > '
    read -r choice || exit 2
    case ${choice:-1} in
        1) selected=$first ;;
        2) [ "$count" = 2 ] || fail "无效编号。"; selected=$py312 ;;
        0) exit 2 ;;
        *) fail "无效编号。" ;;
    esac
    docker run --rm --pull never --network none --read-only --cap-drop ALL \
        --entrypoint python3 "$selected" -I -c 'import sys; print(sys.version.split()[0])' ||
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
        --security-opt no-new-privileges --entrypoint python3 \
        -v "$stage/manager:/manager:ro" -v "$stage/current:/edit" \
        "$image" -I -X utf8 /manager --container-edit "$1"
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
    check_network
    choose_image
    image=$selected
    echo "将写入 $home，使用 $image 和官方核心 $core。"
    echo "容器 dz-singbox 默认自启。1panel-network 全部成员均可无密码使用代理。"
    echo "不发布宿主端口，不更改宿主路由。请确认共享网络中的容器均可信。"
    printf '输入 INSTALL 确认，其他取消 > '
    read -r answer && [ "$answer" = INSTALL ] || exit 2
    if ! docker image inspect "$core" >/dev/null 2>&1; then docker pull "$core"; fi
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
    if ! start_client; then
        echo "未就绪，保留配置供 --start 重试或菜单 9 卸载。" >&2
        exit 1
    fi
    echo "已安装。再次管理请运行 sudo $home/manager"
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
    echo "DZ / SING-BOX v$release · Docker $status · $image"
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
    if [ ! -e "$home" ]; then (install_docker); fi
    while :; do
        owned_docker
        show_status
        echo "1 Python 镜像  2 添加节点  3 管理节点  4 端口  5 启动"
        echo "6 停止  7 HTTPS 测试  8 重启  9 卸载  0 退出"
        printf '操作 > '
        read -r choice || return 0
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
    py311=python:3.11.12-slim-bookworm
    py312=python:3.12.10-slim-bookworm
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
