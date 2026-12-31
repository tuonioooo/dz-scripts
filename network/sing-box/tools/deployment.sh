# POSIX bootstrap shared by downloaded bundles and installed managers.
set -eu
release='@VERSION@'
home=/opt/dz-sb-docker
native=/opt/dz-sb-client
mode=native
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
            echo "DZ / SING-BOX v$release"
            echo "1 原生部署 / systemd    2 Docker / 1panel-network    0 退出"
            default=2
            if [ -d "$native" ] || ! command -v docker >/dev/null; then default=1; fi
            printf '请选择部署方式 [%s] > ' "$default"
            read -r answer || exit 0
            case ${answer:-$default} in
                1) ;;
                2) mode=docker ;;
                0) exit 0 ;;
                *) echo "无效的部署方式。" >&2; exit 1 ;;
            esac
        elif [ ! -x /usr/bin/python3 ] && { [ "${1-}" = --help ] || [ "${1-}" = --check ]; }; then
            mode=docker
        fi ;;
esac
if [ "$mode" = docker ]; then
    case ${1-} in
        --help|-h|--preview)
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
    docker_main "${1-}"
    exit 0
fi
