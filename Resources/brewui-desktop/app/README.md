# BrewUI — Homebrew GUI for HarmonyOS PC

基于 [BrewUI](https://github.com/Homebrew/BrewUI) 功能与体验对齐的鸿蒙原生 Homebrew 包管理 GUI，采用纯 ArkTS 原生实现，并与本机 `brewui-host` 宿主执行桥协同工作。

## 核心能力
- **已安装（Installed）**：统一管理 Formula 与 Cask，支持按「全部 / 主动安装 / 有更新 / 已固定 / Cask」筛选与多维度排序，详情页展示依赖关系图、Caveats、Pin/Unpin、Reinstall、Bottle/Keg-only 状态与透明终端命令。
- **升级（Upgrades）**：支持 `brew update` 索引刷新、`--dry-run` 升级预览与 Formula/Cask 批量或单项升级。
- **发现（Discover）**：在线浏览与检索 Harmonybrew 目录（支持包名、别名与描述匹配）、30 天下载量排行、分页加载与可点击依赖跳转。
- **桌面应用（Desktop Apps）**：集成 `ohos-app` 状态检查与一键签名部署。
- **服务（Services）**：对接 `brew-services`，支持服务列表、Start / Stop / Restart / Cleanup 操作及 `info` 与实时日志预览。
- **Doctor 诊断 & 配置（Configuration）**：实时 `brew doctor --json` 分级诊断、`brew config` 环境报告、Tap 订阅与信任管理、`brew.env` 可视化编辑及 `brew cleanup` 磁盘清理。
- **控制台（Console）**：底部可折叠终端控制台，支持实时输出、任务取消与多条历史命令回溯。

## 宿主执行桥（`brewui-host`）

`brewui-host` 通过 `brew-services` 托管并监听 `127.0.0.1:19877`，与 HAP（`com.social4hyq.brewui`）通过本地配对令牌通信：

```sh
brew-services start brewui-desktop
ohos-app install brewui-desktop --ensure-acl
```
