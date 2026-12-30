# sing-box Linux 客户端管理脚本

`dz-singbox.sh` 是面向 Debian / Ubuntu 无头服务器的交互式 sing-box 客户端管理器。已有远端节点时，可在 Linux 上建立本地 HTTP / SOCKS5 代理，无须配置图形界面或默认接管全局流量。

## 功能与支持范围

- 官方 sing-box 1.14.x 稳定版下载安装、签名和 SHA-256 校验，支持核心更新与回退。
- VMess（AEAD，alterId=0）与 VLESS 节点：手工录入、分享链接、离线订阅文件批量导入、选择、改名及删除；支持普通 TCP、WebSocket 与普通 TLS，不支持 REALITY、Vision 等扩展。
- 默认本地 Mixed 代理监听 `127.0.0.1:10808`，HTTP 和 SOCKS5 共用端口，可修改。
- 提供本地应用代理、指定 CIDR 的 TUN 分流、TUN 全局三种模式；TUN 需要额外确认并具有限时回退。
- systemd 启动、停止、重启及开机自启；代理测试、环境诊断和服务日志；配置历史、固定快照和恢复；独立卸载。
- 彩色 ASCII 菜单、真实下载进度、安装向导；依赖缺失时提示并征得确认后通过 APT 安装。

## 环境要求

- 使用 systemd 的 Debian / Ubuntu，amd64 / arm64，Python 3.9+（`/usr/bin/python3`）。
- 需要 root 权限进行安装和管理；预览和查看帮助无需 root。
- 需要 curl、GnuPG、dpkg、systemd、procps、iproute2 和 CA 证书。安装向导可以检查缺失项，不会未经确认安装依赖。
- 已有符合上述协议范围的远端节点；默认方式仅让显式设置代理的应用使用它。

## 快速开始

### 方式一：直接下载（推荐）

无需安装 Git 或克隆整个仓库。下方 GitHub Raw 地址固定到 2.1.0 的构建提交，下载后请核对 SHA-256。

[直接下载 dz-singbox.sh](https://raw.githubusercontent.com/tuonioooo/dz-scripts/4a57d0322df61805a060be71c07f0ada616e2923/network/sing-box/dz-singbox.sh)

```bash
curl --fail --location --progress-bar \
  --output dz-singbox.sh \
  https://raw.githubusercontent.com/tuonioooo/dz-scripts/4a57d0322df61805a060be71c07f0ada616e2923/network/sing-box/dz-singbox.sh

# 校验下载文件
echo '9a519c4118ed497ae38203b38a2abb84b10852cc1d7166984186e6d9d89c9e33  dz-singbox.sh' | sha256sum -c -
```

也可使用 wget 单独下载：

```bash
wget -O dz-singbox.sh https://raw.githubusercontent.com/tuonioooo/dz-scripts/4a57d0322df61805a060be71c07f0ada616e2923/network/sing-box/dz-singbox.sh
```

如需查看后续开发版本，可打开 [main 分支 Raw 文件](https://raw.githubusercontent.com/tuonioooo/dz-scripts/main/network/sing-box/dz-singbox.sh)；其内容会随主分支更新，不一定与当前版本的校验值相同。GitHub Raw 与 GitHub Releases 不同，这里无需先发布 Release。请先检查脚本、校验文件，再执行安装，不建议直接将远程下载内容传给 Shell。

### 方式二：克隆仓库

克隆本仓库后进入脚本目录：

```bash
git clone https://github.com/tuonioooo/dz-scripts.git
cd dz-scripts
git switch --detach 4a57d0322df61805a060be71c07f0ada616e2923
cd network/sing-box
```

先查看脚本界面、版本和帮助，不安装任何组件：

```bash
bash dz-singbox.sh --preview
bash dz-singbox.sh --version
bash dz-singbox.sh --help
bash dz-singbox.sh --check
```

环境检查可能因缺少依赖、systemd 或权限而返回非零状态。请根据实际提示处理。确认脚本来源与适用环境，并在可恢复的测试主机上验证后，运行安装向导：

```bash
sudo bash dz-singbox.sh
```

按菜单选择安装，确认依赖、端口和节点配置；安装完成后可直接使用内置管理器：

```bash
sudo /opt/dz-sb-client/manager
```

### 从 2.0.0 升级管理器

先完成上方下载与校验。若正在运行 TUN，请先通过原管理器恢复本地模式。执行 `sudo bash dz-singbox.sh`，选择 **1 安装与更新 → 2 更新管理器**，核对后输入 `UPDATE`。再次运行 `sudo /opt/dz-sb-client/manager --version` 应显示 `2.1.0`。仅更新管理器时保留核心、服务单元、节点和快照，无须卸载或重新安装。

## 主菜单

| 项目 | 作用 |
| --- | --- |
| 1 安装与更新 | 核心更新、管理器更新、核心回退及环境检查 |
| 2 添加节点 | 手动参数或 VMess / VLESS 链接 |
| 3 节点管理 / 切换 | 查看、选择、改名、删除 |
| 4 本地代理端口 | 修改 Mixed 监听端口 |
| 5 代理模式 / TUN | 本地代理、TUN 分流或全局 |
| 6 服务 / 开机自启 | 启动、停止、重启和开机自启 |
| 7 代理测试与诊断 | 测试 HTTP、SOCKS5 等本地代理方式 |
| 8 服务日志 | 查看 systemd 生命周期日志；核心访问日志默认关闭 |
| 9 卸载客户端 | 删除本工具管理的文件、配置和服务 |
| 10 配置快照与恢复 | 固定快照、恢复历史、清理历史 |
| 11 使用说明 | 当前端口与客户端使用示例 |
| 12 订阅文件 / 批量操作 | 本地离线导入或批量删除节点 |
| 0 退出 | 退出管理器 |

### 本地应用代理

在安装并添加节点、启动服务后，测试当前端口（若已修改，请替换 10808）：

```bash
curl -x http://127.0.0.1:10808 https://example.com/
curl --proxy socks5h://127.0.0.1:10808 https://example.com/
```

也可使用菜单 7 或 `sudo /opt/dz-sb-client/manager --test`。远端节点链接、UUID 等仅在本机交互式输入，切勿提交到仓库。批量导入接受至多 64 个节点的 UTF-8 多行分享链接或 Base64 包装文件，文件需为 root 所有且权限仅限所有者访问（建议 600）。

### TUN 模式（谨慎使用）

TUN 会修改系统路由。本工具仅面向专用、简单网络拓扑的客户端主机；公网入站业务、容器网络、网关及复杂策略路由环境不适用。务必先验证独立的带外控制台和 SSH 可恢复性。通过保留 SSH_CONNECTION 的管理入口操作：

```bash
sudo --preserve-env=SSH_CONNECTION /opt/dz-sb-client/manager
```

菜单 5 先验证本地代理，再确认启用。试用为 120 秒，需要从相同来源 IP 新建、不复用的 SSH 连接执行：

```bash
sudo --preserve-env=SSH_CONNECTION /opt/dz-sb-client/manager --confirm
```

超时将尝试回退，重启主机默认回到本地模式。紧急回退：

```bash
sudo /opt/dz-sb-client/manager --local
```

不要将自动回退视为绝对保证；必须在可恢复的实机上验证后再考虑使用 TUN。

## 管理与卸载

```bash
sudo /opt/dz-sb-client/manager --status
sudo /opt/dz-sb-client/manager --start
sudo /opt/dz-sb-client/manager --stop
sudo /opt/dz-sb-client/manager --restart
sudo /opt/dz-sb-client/manager --enable
sudo /opt/dz-sb-client/manager --disable
```

升级核心使用菜单 1；升级管理器需运行可信新版脚本，再选择更新管理器。系统文件由本工具专属目录 `/opt/dz-sb-client/` 和 `/etc/systemd/system/dz-sb-client.service` 管理。卸载时进入菜单 9，确认 `UNINSTALL` 后删除本工具自身配置、历史、快照与核心；不卸载系统中其他 sing-box 或依赖。历史和快照可能保留节点凭据，删除节点不等于清除所有历史副本。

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

构建只使用 Python 标准库。开发者可使用 Python 3.11 在 Windows 或 Linux 上构建，客户端运行及集成测试需要 Linux。将修改的模块和生成的脚本一同提交。GitHub Actions 重新构建并检查文件是否一致，在 Python 3.9、3.11 和 3.13 下分别测试源码及打包版本。CI 不安装系统服务，也不修改主机路由。

## 版本与验证

管理器 **2.1.0** 保留原有菜单、命令、安装目录和配置格式。源码和发布文件各有 35 项回归测试，包括服务关闭后立即重启以及拒绝占用中的监听端口。在 Ubuntu 22.04 的非特权环境中，使用缓存的 amd64 官方包重新验证签名和摘要，sing-box 1.14.12 通过空配置以及 VMess、VLESS 各三种模式共 7 组配置检查。

在 [GitHub Actions 云端验收](https://github.com/tuonioooo/dz-scripts/actions/runs/52723397633) 中，使用独立的 Ubuntu 24.04.5 LTS amd64 KVM 客机、systemd 255 和 sing-box 1.14.12 验证了以下操作。

- 通过 SSH 全新安装和卸载，从 2.0.0 原地升级管理器，添加备用节点时保持服务进程不变。
- 通过独立测试节点分别使用 VLESS 和 VMess，验证 HTTP、SOCKS5 和 HTTPS 响应内容。停止后仍有 7 条 TCP 连接处于 TIME_WAIT 时，可立即启动服务。
- 验证指定网段和全局 TUN 的内核路由与真实流量、SSH 直连保护、新 SSH 会话确认及手动回退。未确认试用时断开 SSH，120 秒后自动恢复本地代理。已确认全局模式后重启，服务以本地模式自启并通过转发测试。

此次网络验收使用隔离的 IPv4 测试环境，未覆盖 Debian、arm64、原生 IPv6 或生产网络。启用 TUN 前仍须确认带外控制台可登录，并在目标环境测试恢复流程。

官方项目：[SagerNet/sing-box](https://github.com/SagerNet/sing-box) · [配置文档](https://sing-box.sagernet.org/)
