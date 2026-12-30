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

无需安装 Git 或克隆整个仓库。使用 GitHub Raw 文件地址下载当前 2.0.0 版本；固定提交地址可确保下载的脚本与下方 SHA-256 一致。

[直接下载 dz-singbox.sh](https://raw.githubusercontent.com/tuonioooo/dz-scripts/7bc8c6c3d4da675a09faa2b759c3d5868f81172c/network/sing-box/dz-singbox.sh)

```bash
curl --fail --location --progress-bar \
  --output dz-singbox.sh \
  https://raw.githubusercontent.com/tuonioooo/dz-scripts/7bc8c6c3d4da675a09faa2b759c3d5868f81172c/network/sing-box/dz-singbox.sh

# 校验下载文件
echo '65ee95aad22ef4ccb6bd8664ac2251f6d299e5bbafc183b11bb5f9c7b86a46cc  dz-singbox.sh' | sha256sum -c -
```

也可使用 wget 单独下载：

```bash
wget -O dz-singbox.sh https://raw.githubusercontent.com/tuonioooo/dz-scripts/7bc8c6c3d4da675a09faa2b759c3d5868f81172c/network/sing-box/dz-singbox.sh
```

如需查看后续开发版本，可打开 [main 分支 Raw 文件](https://raw.githubusercontent.com/tuonioooo/dz-scripts/main/network/sing-box/dz-singbox.sh)；其内容会随主分支更新，不一定与当前版本的校验值相同。GitHub Raw 与 GitHub Releases 不同，这里无需先发布 Release。请先检查脚本、校验文件，再执行安装，不建议直接将远程下载内容传给 Shell。

### 方式二：克隆仓库

克隆本仓库后进入脚本目录：

```bash
git clone https://github.com/tuonioooo/dz-scripts.git
cd dz-scripts/network/sing-box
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

## 版本与验证

当前管理器版本：**2.0.0**。入库时核验原始附件 SHA-256 为 `65ee95aad22ef4ccb6bd8664ac2251f6d299e5bbafc183b11bb5f9c7b86a46cc`，Python 编译与 Shell 启动段语法检查通过。未在真实服务器执行该版本的安装、systemd 服务、远端转发、TUN 或回退；不能视为生产环境验收。建议先在可恢复的 Debian / Ubuntu 测试虚拟机验证。

官方项目：[SagerNet/sing-box](https://github.com/SagerNet/sing-box) · [配置文档](https://sing-box.sagernet.org/)
