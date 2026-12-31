# Docker 与 1Panel 安装 · v2.3.1

[返回下载与校验](../README.md#下载与校验) · [原生 systemd 教程](native.md)

如果宿主机只有 Docker，Python 装在镜像中，直接用本页。最终只有 `dz-singbox` 代理容器常驻。管理器按需运行临时 Python 容器，退出后自动删除临时容器。其他业务容器无需安装 Python 或 sing-box。

## 第一步　确认本机环境

使用 SSH 登录 Linux 宿主机，在 **宿主机终端** 执行命令。需要 amd64 或 arm64、常规 rootful Docker、Compose 插件、GNU 基础工具及 flock。脚本依赖宿主机目录挂载，请不要切换到远程 Docker 上下文。

```bash
uname -m
sudo docker version
sudo docker compose version
sudo docker network inspect 1panel-network --format '{{.Driver}}'
sudo docker image ls python --format '{{.Repository}}:{{.Tag}}'
```

网络检查应返回 `bridge`。脚本只使用已存在的 `1panel-network`，不会创建、替换或删除它。无需固定地址或子网。若缺失，先在 1Panel 确认网络名称和驱动。

| 本机 Python 镜像 | 可用方式 |
| --- | --- |
| `python:3.11.12-slim-bookworm` | 已有此标签即可选择 |
| `python:3.12.10-slim-bookworm` | 已有此标签即可选择 |

两者任选一个即可。只显示本机已有的标签，按显示的编号选择。若两者都没有，可以在 1Panel 拉取其一，或手动执行以下命令。已有镜像请跳过。

```bash
sudo docker pull python:3.12.10-slim-bookworm
```

**共享范围**　容器内监听 `0.0.0.0:10808`，未映射到宿主端口。宿主机及同一网络中的所有容器均可无密码使用代理。不要在有不可信容器的网络上安装。Docker 版只提供显式代理，不启用 TUN，不授予 NET_ADMIN，也不挂载 Docker 套接字。

## 第二步　安装客户端

执行 [自动下载与校验](../README.md#下载与校验) 中的一组命令。看到 `dz-singbox.sh: OK` 后，在同一目录执行预检，确认输出包含预期镜像及网络后再安装。

```bash
sudo bash dz-singbox.sh --docker --check
sudo bash dz-singbox.sh --docker
```

也可执行 `sudo bash dz-singbox.sh`，选 **2 Docker**。两种入口使用相同向导，只需安装一次。

想先看看菜单，可运行 `bash dz-singbox.sh --docker --preview`。预览使用示例数据，不需要启动 Docker。实际安装时若两个镜像都可用，直接进入 `--docker` 会看到以下选项。

```text
【2/6】选择 Python 运行环境
只列出本机镜像。宿主机无需 Python。
临时管理容器用完即删除，代理继续独立运行。

  1. python:3.11.12-slim-bookworm
  2. python:3.12.10-slim-bookworm ★ 推荐（默认，回车即可）
  0. 取消安装
请选择 [2]：
```

1. 回车选推荐镜像，或输入编号。只有一个可用时，它会成为默认选项 1。脚本会启动一次离线容器检查 Python。通过部署方式菜单进入时，`0` 返回部署方式。
2. 核对安装目录、核心镜像和共享范围。确认后输入大写 `INSTALL`。本机缺少核心时自动从 [官方镜像仓库](https://github.com/SagerNet/sing-box/pkgs/container/sing-box) 获取按平台摘要固定的 v1.14.12。
3. Mixed 端口回车使用 10808。按[节点录入说明](../README.md#添加第一个节点)粘贴单条链接或手动填写，在预览中确认名称和协议。粘贴时不会显示字符。
4. 安装完成后核对菜单显示 `running` 和 `dz-singbox:10808`。选择 **7 HTTPS 测试**，或用下方命令验证。启动检查只确认端口可连接，HTTPS 测试才会请求外部网站。

```bash
sudo /opt/dz-sb-docker/manager --status
sudo /opt/dz-sb-docker/manager --test
```

## 第三步　让其他容器使用代理

在业务容器内，`127.0.0.1` 指向该业务容器自己。共享代理使用容器名 `dz-singbox`。若修改过端口，请同步替换示例中的 10808。

### 方式 A　通过 1Panel 或 Docker Compose 持久接入

在其他应用的 Compose 文件中保留原有网络并加入共享网络。例如以下片段适用于原本连接默认网络的应用，服务名请替换为实际名称。

```yaml
services:
  app:
    networks: [default, 1panel-network]
    environment:
      HTTP_PROXY: http://dz-singbox:10808
      HTTPS_PROXY: http://dz-singbox:10808
      NO_PROXY: localhost,127.0.0.1
networks:
  1panel-network:
    external: true
```

如已有 `networks` 或 `environment`，合并到原配置中，避免重复声明。应用若只支持小写变量，请设置同值的 `http_proxy`、`https_proxy` 和 `no_proxy`，并将需要直连的内部服务名加入例外列表。在 1Panel 保存并重新部署该应用，或在该业务项目目录执行 `sudo docker compose config --quiet` 检查，再用 `sudo docker compose up -d app` 应用配置。替换实际服务名，注意服务可能短暂重启。

### 方式 B　接入已运行的容器

仅在业务容器还未加入共享网络时执行。将 `my-app` 替换为实际容器名。

```bash
sudo docker network connect 1panel-network my-app
```

这一步只让容器互通。还需在应用设置中填写代理地址。容器重建后，手动网络连接可能丢失，长期使用建议写入 Compose。

| 应用中的代理类型 | 地址 |
| --- | --- |
| HTTP 或 HTTPS 请求使用的 HTTP 代理 | `http://dz-singbox:10808` |
| SOCKS5，支持代理端解析域名时 | `socks5h://dz-singbox:10808` |
| 分开填写主机与端口 | 主机 `dz-singbox`，端口 `10808` |

### 从业务容器验证

在宿主机执行，要求业务容器中有 curl。两条命令应返回示例网页。若应用镜像没有 curl，不必安装到业务容器，可通过管理器 `--test` 从临时容器测试，再检查应用自己的请求。

```bash
sudo docker exec my-app curl -fsS --noproxy "" -x http://dz-singbox:10808 https://example.com/
sudo docker exec my-app curl -fsS --noproxy "" -x socks5h://dz-singbox:10808 https://example.com/
```

## 日常管理

```bash
sudo /opt/dz-sb-docker/manager
```

| 菜单 | 命令参数 | 功能 |
| --- | --- | --- |
| 1 | `--image` | 重选本机 Python 镜像，保留节点和服务 |
| 2、3 | 交互操作 | 添加、切换、重填、改名或删除节点 |
| 4 | 交互操作 | 修改 Mixed 端口 |
| 5、6、8 | `--start`、`--stop`、`--restart` | 启动、停止、重建并启动 |
| 7 | `--test` | 经代理请求 https://example.com/ |
| 9 | 交互操作 | 卸载 |
| 0 |  | 退出菜单，继续运行代理 |

**已安装 Docker 版 2.2.0 或 2.3.0** 的用户可下载并校验 v2.3.1，运行 `sudo bash dz-singbox.sh --docker`，选 **2 添加节点** 后重新导入，无需卸载。此操作不会替换原有的 `/opt/dz-sb-docker/manager`。请保留新版脚本，后续需要新版菜单和链接解析时继续从它启动。

修改生效配置需输入 `APPLY`，运行中的容器会重建。只改别名或添加备用节点不会触发重建。删除当前节点前先切换到另一个节点。重启策略为 `unless-stopped`，手动停止后用 `--start` 恢复。

## 故障处理与卸载

| 现象 | 处理方法 |
| --- | --- |
| 找不到 Python 镜像 | 使用 `sudo docker image ls python` 核对完整标签。镜像被清理后，重新拉取或用 `--image` 选择另一镜像 |
| 粘贴后提示「请输入上方选项编号」 | 先按回车选择导入，出现「节点分享链接（隐藏）」后再粘贴 |
| 旧版提示「WebSocket 路径不合法」 | 使用 v2.3.1 的脚本重新导入，缺少的开头 `/` 会自动补齐。若仍有报错，按提示检查 Path 字段，详见[节点录入说明](../README.md#添加第一个节点) |
| 安装后未就绪 | 核对 Compose 插件、外部 bridge 和核心镜像，执行 `sudo /opt/dz-sb-docker/manager --start` |
| 无法解析 dz-singbox | 检查两个容器是否加入同一 `1panel-network`，确认应用未使用 host 网络 |
| 代理测试通过，应用仍直连 | 检查应用支持的代理设置、大小写、例外列表和修改后的容器是否已重建 |
| 同名容器或目录冲突 | 核实原服务归属，不要删除其他项目的数据 |
| 提示更新中断且存在 previous | 执行 `sudo /opt/dz-sb-docker/manager --recover`，再用 `--status` 和 `--test` 检查 |

管理目录为 `/opt/dz-sb-docker/`。其中的 `docker-compose.yml` 由管理器生成，请勿在 1Panel 中再启动一套同名服务。`current/` 含节点凭据，备份请限制权限。核心校验失败时不会应用新配置，运行中的容器重建失败会尝试恢复旧配置和服务。

Docker 版暂未提供原生版的核心升级、快照、离线订阅和 TUN 菜单。换版或卸载前先安全保存节点，移除业务应用的代理设置。菜单 9 输入 `UNINSTALL` 删除受管容器、管理器和节点文件，保留镜像、共享网络及其他容器。需要重装时使用已校验的版本重新执行安装向导。
