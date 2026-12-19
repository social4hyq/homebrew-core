# BrewUI — Homebrew GUI for HarmonyOS PC

基于 [BrewUI](https://github.com/Homebrew/BrewUI) 功能与体验对齐的鸿蒙原生 Homebrew 包管理 GUI，采用纯 ArkTS 原生实现，并与本机 Rust `brewui-host` 宿主执行桥协同工作；界面支持简体中文与英文（跟随系统语言）。

## 核心能力
- **已安装（Installed）**：统一管理 Formula 与 Cask，支持按「全部 / 主动安装 / 有更新 / 已固定 / Cask」筛选与多维度排序，详情页展示已废弃标记、多版本/链接版本、依赖关系图、Caveats、Pin/Unpin、Reinstall、Bottle/Keg-only 状态与透明终端命令；检测到 BrewUI 自身有更新时显示升级提示横幅，支持应用内确认升级公式并重新部署启动 HAP，以及“稍后”按版本隐藏。
- **升级（Upgrades）**：支持 `brew update` 索引刷新、`--dry-run` 升级预览与 Formula/Cask 批量或单项升级。
- **发现（Discover）**：在线浏览与检索 Harmonybrew 目录（支持包名、别名与描述匹配）、ETag 条件请求与后台 stale-while-revalidate、磁盘缓存与离线回退、30 天下载量排行、分页加载与可点击依赖跳转。
- **桌面应用（Desktop Apps）**：内嵌宿主扫描已交付的桌面应用 descriptor 并展示交付版本，提供可复制的 `ohos-app install` 终端部署命令（debug 证书/UDID 需要终端 hdc 工具链）。
- **服务（Services）**：对接 `brew-services`，支持服务列表、Start / Stop / Restart / Cleanup 操作及 `info` 与实时日志预览，切回页面时自动重新读取服务状态。
- **Doctor 诊断 & 配置（Configuration）**：实时 `brew doctor --json` 分级诊断（支持 links、修复建议与安全单步修复命令）、`brew config` 环境报告、Tap 订阅与信任管理、`brew.env` 可视化编辑、带结构化预览与 `--prune=all` 的 `brew cleanup` 清理，`brew bundle dump` 导出 Brewfile，以及系统/其他用户服务只读限制。
- **控制台（Console）**：底部可折叠终端控制台，宿主写操作分配 PTY 并支持 ANSI 彩色输出、按任务增量流式拉取、最近 50 条任务历史切换/移除/清空已完成、任务取消、日志导出与 Shell 引号化命令。

## 内嵌宿主执行桥（`brewui-host`）

`brewui-host` 是纯 Rust 编写的原生执行宿主（不依赖 Python 运行时），以 `rawfile` 形式打进 HAP，由弱沙箱权限（`CUSTOM_SANDBOX` + `READ_WRITE_USER_FILE`）的 EntryAbility 通过 NAPI bridge 释放并启动，监听 `127.0.0.1:19877`，与 HAP 通过随机配对令牌通信；核心功能不再需要 `brew-services` 托管宿主或 `hdc` 配对：

```sh
ohos-app install brewui-desktop --ensure-acl
```

旧版本若仍保留 `brewui-desktop` 的 brew-services 单元，升级后首次启动前执行一次：

```sh
brew-services stop brewui-desktop
```
