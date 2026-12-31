# 原生安装与升级 · systemd

[返回下载与校验](../README.md#下载与校验) · [Docker 与 1Panel 安装](docker.md)

适合需要让服务器本机程序使用代理的场景。本文使用 v2.3.1，所有命令在 SSH 登录的 Linux 服务器上执行。若 Python 只在 Docker 里，请改用 Docker 教程。

## 原生部署功能与支持范围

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

## 第一步　准备宿主机

```bash
cat /etc/os-release
uname -m
ps -p 1 -o comm=
/usr/bin/python3 --version
```

PID 1 应为 `systemd`。若缺少 Python，先在 Debian 或 Ubuntu 上执行以下命令。

```bash
sudo apt-get update
sudo apt-get install -y python3 curl ca-certificates
/usr/bin/python3 --version
```

如果发行版提供的 Python 低于 3.9，请升级系统或选用 Docker。无需 pip 和虚拟环境。执行 [自动下载与校验](../README.md#下载与校验) 中的一组命令，看到 `dz-singbox.sh: OK` 后继续。

## 第二步　安装与添加第一个节点

```bash
bash dz-singbox.sh --native --preview
sudo bash dz-singbox.sh --native --check
sudo bash dz-singbox.sh --native
```

预检列出缺少的工具时，可在安装向导中确认通过 APT 安装。若系统或 Python 版本不满足要求，请先处理再继续。

1. 选择 **1 安装客户端**。接受所需依赖，Mixed 端口回车使用 10808，若已占用则换成其他空闲端口。核对安装范围后输入 `y`。
2. 选择立即添加节点。回车导入一条 `vless://` 或 `vmess://` 链接，或选 **2 手动填写节点参数**。按[节点录入说明](../README.md#添加第一个节点)在预览中确认或修改名称。输入隐藏字段时屏幕不回显。
3. 如果只添加一个节点，在“继续添加”处输入 `n`。首个节点会自动选中。选择启动并验证监听，按需选择是否开机自启。
4. 允许向导经代理请求 `https://example.com/`，看到代理请求成功后再配置应用。若跳过添加节点，可重新打开管理器，选 2 添加，再选 6 启动。

```bash
sudo /opt/dz-sb-client/manager --status
sudo /opt/dz-sb-client/manager --test
```

## 第三步　使用本地代理

在安装并添加节点、启动服务后，测试当前端口（若已修改，请替换 10808）：

```bash
curl -x http://127.0.0.1:10808 https://example.com/
curl --proxy socks5h://127.0.0.1:10808 https://example.com/
```

也可使用菜单 7 或 `sudo /opt/dz-sb-client/manager --test`。远端节点链接、UUID 等仅在本机交互式输入，切勿提交到仓库。批量导入接受至多 64 个节点的 UTF-8 多行分享链接或 Base64 包装文件，文件需为 root 所有且权限仅限所有者访问（建议 600）。

可为支持代理变量的程序设置当前 Shell 会话。关闭终端后失效。

```bash
export http_proxy=http://127.0.0.1:10808
export https_proxy=http://127.0.0.1:10808
# 结束使用时执行 unset http_proxy https_proxy
```

如需让自己电脑上的程序使用此代理，在电脑的 PowerShell 或终端运行 SSH 转发，将 `user@server` 换成 SSH 登录目标。保持窗口打开，在电脑应用中填写 `127.0.0.1:18080`。关闭 SSH 会话即停止转发。

```bash
ssh -N -L 127.0.0.1:18080:127.0.0.1:10808 user@server
```

## 从原生 2.0 至 2.3.0 升级

保留原来的安装目录。若正在运行 TUN，先用原管理器切回本地模式。在已校验的新版脚本目录运行 `sudo bash dz-singbox.sh --native`。选择 **1 安装与更新 → 2 更新管理器**，输入 `UPDATE`。管理器升级保留节点、快照、核心和服务单元。用以下命令核对版本为 `2.3.1`。此前因缺少 WebSocket 路径开头的 `/` 而导入失败的节点，升级后可直接重新导入原链接。

```bash
sudo /opt/dz-sb-client/manager --version
sudo /opt/dz-sb-client/manager
```

如需回退管理器，先切回本地模式，使用已验证且与当前配置兼容的旧版脚本执行同一更新流程。菜单 **1 → 3** 只回退核心，需有上一版核心。

## 原生部署主菜单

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

## TUN 模式（谨慎使用）

TUN 会修改系统路由。本工具仅面向专用、简单网络拓扑的客户端主机；公网入站业务、容器网络、网关及复杂策略路由环境不适用。务必先验证独立的带外控制台和 SSH 可恢复性。通过保留 SSH_CONNECTION 的管理入口操作：

```bash
sudo --preserve-env=SSH_CONNECTION /opt/dz-sb-client/manager
```

仅在专用主机上，进入菜单 5，选 2 指定网段或 3 全局。确认控制台可用后输入 `CONSOLE`，通过 HTTPS 代理测试后输入 `ENABLE TUN`。保留原 SSH 连接。试用为 120 秒，需要从相同来源 IP 新建、不复用的 SSH 连接执行：

```bash
sudo --preserve-env=SSH_CONNECTION /opt/dz-sb-client/manager --confirm
```

超时将尝试回退，重启主机默认回到本地模式。紧急回退：

```bash
sudo /opt/dz-sb-client/manager --local
```

不要将自动回退视为绝对保证；必须在可恢复的实机上验证后再考虑使用 TUN。

## 管理与卸载

| 操作 | 命令 |
| --- | --- |
| 查看状态 | `sudo /opt/dz-sb-client/manager --status` |
| 启动 | `sudo /opt/dz-sb-client/manager --start` |
| 停止 | `sudo /opt/dz-sb-client/manager --stop` |
| 重启 | `sudo /opt/dz-sb-client/manager --restart` |
| 开机自启 | `sudo /opt/dz-sb-client/manager --enable` |
| 取消自启 | `sudo /opt/dz-sb-client/manager --disable` |

升级核心使用菜单 1；升级管理器需运行可信新版脚本，再选择更新管理器。系统文件由本工具专属目录 `/opt/dz-sb-client/` 和 `/etc/systemd/system/dz-sb-client.service` 管理。卸载时进入菜单 9，确认 `UNINSTALL` 后删除本工具自身配置、历史、快照与核心；不卸载系统中其他 sing-box 或依赖。历史和快照可能保留节点凭据，删除节点不等于清除所有历史副本。

## 常见问题

- **状态显示运行中，但访问失败**　先用菜单 7 检查代理请求，再核对服务器时间、节点地址、端口、传输类型、TLS 和 SNI。菜单 8 可查看服务生命周期日志。
- **其他容器连接 127.0.0.1 失败**　容器的回环地址指向它自己。需要多个业务容器共享代理时，按 [Docker 教程](docker.md) 部署，勿直接把宿主机代理开放到公网。
