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
