# dz-scripts

一个面向日常开发、Linux 运维与网络工具的实用脚本集合，旨在将常见的安装、配置、部署和维护流程标准化、自动化，降低重复操作成本。

## 项目方向

- **网络与代理工具**：V2Ray、Xray、sing-box 等工具的安装、配置与客户端管理脚本。
- **系统与运维工具**：Linux 环境初始化、服务管理、常用维护与诊断脚本。
- **通用命令行工具**：适合日常开发与部署的自动化脚本和实用工具。

## 目录导航

| 分类 | 用途 |
| --- | --- |
| [network/](network/) | 网络与代理工具 |
| [system/](system/) | Linux 系统初始化、运维与诊断（待补充） |
| [cli/](cli/) | 通用命令行与开发自动化（待补充） |

### 已收录脚本

| 脚本 | 功能 | 状态 |
| --- | --- | --- |
| [sing-box 客户端管理脚本](network/sing-box/) | [原生 systemd 安装](network/sing-box/docs/native.md) · [Docker 与 1Panel 安装](network/sing-box/docs/docker.md) | 2.2.0 已通过 [Ubuntu 24.04 Docker 验收](https://github.com/tuonioooo/dz-scripts/actions/runs/52955990227) |

每个脚本独立目录存放，包含脚本文件与 `README.md` 使用指南。仓库维护规范见 [AGENTS.md](AGENTS.md)。

## 设计原则

- 优先支持简单、可重复的一键安装与交互式操作。
- 提供清晰的执行提示、配置说明与错误处理。
- 对涉及系统配置或网络路由的操作明确提示风险，尽量支持验证与回滚。
- 每个脚本独立维护，并提供相应的使用说明。

> 本仓库将持续整理和维护各类实用脚本；具体支持范围及使用方法以各脚本的文档为准。
