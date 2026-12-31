# sing-box Linux 客户端管理脚本 · v2.3.1

通过 SSH 在 Linux 无头服务器上管理 sing-box 客户端。只需下载一个 [dz-singbox.sh](https://raw.githubusercontent.com/tuonioooo/dz-scripts/main/network/sing-box/dz-singbox.sh)，无需手工构建。请先准备可用的远端节点。支持 VLESS、VMess AEAD（alterId 为 0）、TCP、WebSocket 和普通 TLS，暂不支持 REALITY、Vision 和 gRPC。

## 选择部署方式

| 使用场景 | 安装教程 | 默认代理地址 | 日常管理入口 |
| --- | --- | --- | --- |
| Python 只在镜像中，多个容器共享代理 | [Docker 与 1Panel](docs/docker.md) | `dz-singbox:10808` | `sudo /opt/dz-sb-docker/manager` |
| Debian 或 Ubuntu 本机程序使用代理，需要 systemd 管理 | [原生安装与升级](docs/native.md) | `127.0.0.1:10808` | `sudo /opt/dz-sb-client/manager` |

**Docker 用户**可以选择已有的 `python:3.11.12-slim-bookworm` 或 `python:3.12.10-slim-bookworm`，宿主机无需 Python。代理只加入现有外部桥接网络 `1panel-network`，不发布宿主端口。所有同网容器均可无密码访问，请先确认它们可信。

**原生用户**需要 systemd 和 `/usr/bin/python3` 3.9 或更高版本。原生版还提供离线订阅、快照、核心更新和 TUN。运行 Docker 的主机请勿启用 TUN。两种部署分别保存节点和配置，切换安装方式不会自动迁移。

## 下载与校验

在 **Linux 宿主机** 上任选一种方式，完整复制对应的命令块。默认从 `main` 获取脚本，命令会自动核对 SHA-256，无需自己选择提交或比对版本号。请在可写的空目录中执行，避免覆盖旧文件。

### 方式一　curl 单文件下载（推荐）

```bash
curl --fail --location --progress-bar -o dz-singbox.sh \
  https://raw.githubusercontent.com/tuonioooo/dz-scripts/main/network/sing-box/dz-singbox.sh &&
  echo '37a15239bf92571d323d5c3857d6eabd7e34c0c914d6b10f33946f9640478399  dz-singbox.sh' | sha256sum -c -
```

### 方式二　wget 单文件下载

```bash
wget -O dz-singbox.sh \
  https://raw.githubusercontent.com/tuonioooo/dz-scripts/main/network/sing-box/dz-singbox.sh &&
  echo '37a15239bf92571d323d5c3857d6eabd7e34c0c914d6b10f33946f9640478399  dz-singbox.sh' | sha256sum -c -
```

### 方式三　Git 克隆主分支

```bash
git clone --branch main --single-branch https://github.com/tuonioooo/dz-scripts.git &&
  cd dz-scripts/network/sing-box &&
  echo '37a15239bf92571d323d5c3857d6eabd7e34c0c914d6b10f33946f9640478399  dz-singbox.sh' | sha256sum -c -
```

看到 `dz-singbox.sh: OK` 后，再在同一目录启动安装向导。下载或校验失败时请停止，不要运行脚本。刷新 [main 最新说明](https://github.com/tuonioooo/dz-scripts/blob/main/network/sing-box/README.md) 后重新复制整段命令，避免混用不同版本的文件和摘要。合并不会自动更新先前已下载的文件。

### 固定安装 v2.3.1（可选）

需要复现 [已通过云端验收的构建](https://github.com/tuonioooo/dz-scripts/commit/ed5f534469d98fa5f1875371337638b1ac233cca) 时，使用以下固定地址。即使 `main` 后续更新，这段命令仍指向 v2.3.1。

```bash
curl --fail --location --progress-bar -o dz-singbox.sh \
  https://raw.githubusercontent.com/tuonioooo/dz-scripts/ed5f534469d98fa5f1875371337638b1ac233cca/network/sing-box/dz-singbox.sh &&
  echo '37a15239bf92571d323d5c3857d6eabd7e34c0c914d6b10f33946f9640478399  dz-singbox.sh' | sha256sum -c -
```

## 启动安装向导

执行 `sudo bash dz-singbox.sh`，选择 **1 原生部署** 或 **2 Docker**。也可直接使用下方对应命令。菜单先显示环境检查结果，再集中列出选项。看到 `请选择 [2]：` 时，直接回车即选 2。没有方括号时请手动选择。输入 `0` 执行菜单注明的返回或退出操作。

SSH 终端默认显示彩色提示。需要纯文本时可运行 `sudo env NO_COLOR=1 bash dz-singbox.sh`。输出重定向或 `TERM=dumb` 时自动关闭颜色。

### Docker 与 1Panel

```bash
sudo bash dz-singbox.sh --docker --check
sudo bash dz-singbox.sh --docker
```

确认镜像与共享网络后输入 `INSTALL`，设置端口，添加首个节点。安装完成后执行 `sudo /opt/dz-sb-docker/manager --test`。参阅 [镜像选择、其他容器接入、代理测试与卸载](docs/docker.md)。

### 原生 systemd

```bash
sudo bash dz-singbox.sh --native --check
sudo bash dz-singbox.sh --native
```

全新安装选 **1 安装客户端**。已有原生 2.0 至 2.3.0 的用户选 **1 安装与更新 → 2 更新管理器**。参阅 [依赖安装、节点管理、SSH 转发、升级与回退](docs/native.md)。

### 添加第一个节点

1. 在「选择节点录入方式」看到 `请选择 [1]：` 时，先按回车。等到出现 **节点分享链接（隐藏）**，再粘贴单条完整的 `vmess://` 或 `vless://` 链接，按回车解析。粘贴时屏幕保持空白。此处不接受在线订阅地址。只有服务器参数时选 **2 手动填写节点参数**。
2. 预览会显示节点名称、协议、端口和 TLS 设置，隐藏服务器地址、UUID 和路径。名称可能来自链接备注，会显示在管理菜单中。可选 **2 修改节点名称**，再选 **1 确认使用此节点**。
3. 若解析失败，按提示检查字段，可直接重新粘贴、改为手动填写或查看支持的格式。请勿在反馈中附上真实链接。

VMess 分享链接使用 Base64 编码的 JSON，要求 `aid=0`。启用 TLS 时支持 `fp=chrome` 等浏览器指纹，`alpn` 可用逗号分隔或数组，允许 `h2`、`http/1.1`、`h3`。可省略 `insecure` 或设为 `0`、`false`。要求跳过证书校验的链接会被拒绝。

**从 v2rayN 导入**　选中一个节点，复制分享二维码下方的完整链接即可。v2.3.1 会自动把 WebSocket 路径 `example-ws` 补成 `/example-ws`，已有的 `/`、大小写和查询参数会保留。无需编辑原节点或 Base64 文本。手动填写路径时也适用，留空默认使用 `/`。路径中不要填写完整网址、空格、反斜杠或 `#`。不要公开分享二维码或链接。

### 历史版本

仅需原生 2.1.0 时，可查阅 [2.1.0 使用说明](https://github.com/tuonioooo/dz-scripts/blob/be1e6efe53b8e843aa6d530601f341b237277264/network/sing-box/README.md)。旧版不支持 Docker，请使用对应版本的校验值。

## 开发与验证

`dz-singbox.sh` 是提交到仓库的构建产物。维护者在开发分支的 `network/sing-box/` 目录修改 [Python 模块](src/dzsb/)，然后执行以下命令。普通用户无须运行构建器。模块分工、故障恢复约束和发布步骤见 [架构说明](docs/architecture.md)。

```bash
python3 tools/build.py
python3 tools/build.py --check
bash dz-singbox.sh --preview
sh dz-singbox.sh --help

# 在 Linux 普通用户下运行，使用临时目录和模拟系统服务
python3 -I tests/test_client.py
DZSB_TEST_BUNDLE=1 python3 -I tests/test_client.py

# 可选联网检查，使用非 root 用户下载和验证官方核心，仅执行配置检查
python3 -I tests/check_release.py
```

构建只使用 Python 标准库。开发者可使用 Python 3.11 在 Windows 或 Linux 上构建，客户端运行及集成测试需要 Linux。将修改的模块和生成的脚本一同提交。GitHub Actions 重新构建并检查文件是否一致，在 Python 3.9、3.11 和 3.13 下分别测试源码及打包版本。Docker 实机验收单独在一次性 GitHub 托管运行器上执行。

## 版本与验证

**2.3.1** 修复了 v2rayN 导出的 WebSocket 路径缺少开头 `/` 时无法导入的问题。WSL Ubuntu 22.04 源码和单文件各通过 51 项测试。[云端验收记录](https://github.com/tuonioooo/dz-scripts/actions/runs/52965034434) 覆盖 Python 3.9、3.11、3.13 和 Ubuntu 24.04 Docker。在屏蔽宿主机 Python 的环境中，验收脚本导入不带起始斜杠的模拟 VMess 链接，核对生成的路径，再用该配置通过 WebSocket + TLS 测试节点验证 HTTP 与 SOCKS5 转发。本次未使用生产节点，未在真实 1Panel、arm64 或原生 TUN 网络中复测。

**2.3.0** 在 WSL Ubuntu 22.04 上通过源码和单文件各 49 项测试，覆盖彩色与纯文本菜单、镜像默认值、录入返回、隐藏敏感字段和 VMess 参数校验。[云端 Ubuntu 24.04 验收记录](https://github.com/tuonioooo/dz-scripts/actions/runs/52962442265) 包含 Python 3.9、3.11、3.13 及 Docker 实机测试。宿主机 Python 被屏蔽，使用两个指定镜像和外部网络。VLESS 与 VMess WebSocket + TLS 测试节点均通过 HTTP 和 SOCKS5 请求。VMess 测试使用临时证书和独立测试节点，验证 `fp=chrome`、`insecure=0` 和 `alpn=http/1.1`。本次未在真实 1Panel、arm64、生产节点或原生 TUN 网络中复测。

**2.2.0** 在 WSL Ubuntu 22.04 上通过源码和单文件各 41 项隔离测试。[云端 Ubuntu 24.04 验收记录](https://github.com/tuonioooo/dz-scripts/actions/runs/52955990227) 包含 Python 3.9、3.11、3.13 回归测试及 Docker 实机验证。测试在独立挂载命名空间中屏蔽宿主机 Python，使用两个指定 Python 镜像，验证外部网络缺失时拒绝安装、首次部署、切换镜像、端口变更、停启、更新中断恢复及安全卸载。业务容器通过独立 VLESS 测试节点访问隔离站点，HTTP、SOCKS5 在 10808 与 18080 上均返回预期内容。未覆盖真实 1Panel 控制面板、arm64 和生产节点。请勿在业务服务器上执行验收脚本。

管理器 **2.1.0** 保留原有菜单、命令、安装目录和配置格式。源码和发布文件各有 35 项回归测试，包括服务关闭后立即重启以及拒绝占用中的监听端口。在 Ubuntu 22.04 的非特权环境中，使用缓存的 amd64 官方包重新验证签名和摘要，sing-box 1.14.12 通过空配置以及 VMess、VLESS 各三种模式共 7 组配置检查。

在 [GitHub Actions 云端验收](https://github.com/tuonioooo/dz-scripts/actions/runs/52723397633) 中，使用独立的 Ubuntu 24.04.5 LTS amd64 KVM 客机、systemd 255 和 sing-box 1.14.12 验证了以下操作。

- 通过 SSH 全新安装和卸载，从 2.0.0 原地升级管理器，添加备用节点时保持服务进程不变。
- 通过独立测试节点分别使用 VLESS 和 VMess，验证 HTTP、SOCKS5 和 HTTPS 响应内容。停止后仍有 7 条 TCP 连接处于 TIME_WAIT 时，可立即启动服务。
- 验证指定网段和全局 TUN 的内核路由与真实流量、SSH 直连保护、新 SSH 会话确认及手动回退。未确认试用时断开 SSH，120 秒后自动恢复本地代理。已确认全局模式后重启，服务以本地模式自启并通过转发测试。

此次网络验收使用隔离的 IPv4 测试环境，未覆盖 Debian、arm64、原生 IPv6 或生产网络。启用 TUN 前仍须确认带外控制台可登录，并在目标环境测试恢复流程。

官方项目：[SagerNet/sing-box](https://github.com/SagerNet/sing-box) · [配置文档](https://sing-box.sagernet.org/)
