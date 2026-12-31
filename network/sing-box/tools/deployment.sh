# POSIX bootstrap shared by downloaded bundles and installed managers.
set -eu
release='@VERSION@'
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
