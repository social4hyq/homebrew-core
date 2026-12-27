# social4hyq/core · 鸿蒙 PC 桌面工具与开发应用

面向鸿蒙 PC（HarmonyOS PC）的软件源与桌面应用下载站，提供社区移植的桌面应用、命令行工具和鸿蒙开发工具。桌面应用可直接下载安装，也可以通过 [Harmonybrew](https://harmonybrew.atomgit.com)（鸿蒙版 Homebrew）安装。

**[前往桌面应用下载站：https://hybrora.com/hmapp/](https://hybrora.com/hmapp/)**

## 怎么安装

按你的使用习惯三选一：

### 方式一：直接下载安装（普通用户推荐，无需安装 Homebrew）

1. 在[桌面应用下载站](https://hybrora.com/hmapp/)挑选软件，点击 **AtomGit 下载 .app** 下载安装包（下载 GitHub 镜像时得到的是 `.tar.xz` 压缩包，解压后即可看到 `.app`）。
2. 想以后在图形界面里管理软件，建议先装 **BrewUI**：[BrewUI 下载页](https://hybrora.com/hmapp/apps/brewui-desktop.html)。装好后可以直接在 BrewUI 里搜索、下载和管理其他应用。
3. 安装前请确认满足以下条件，然后双击 `.app` 按提示完成安装：
   - HarmonyOS 系统版本 **≥ 7.0.0.130SP7**；
   - 应用市场版本 **≥ 7.10.1.300**；
   - 已开启「设置 → 隐私和安全 → 高级 → 允许非应用市场的应用」。

备用下载镜像：<https://social4hyq.github.io/homebrew-core/>（内容与主站一致）。

### 方式二：用 Homebrew 安装命令行工具

适合在终端里使用开发工具的用户：

```bash
# 添加本 tap 并信任它
brew tap social4hyq/core https://atomgit.com/social4hyq/homebrew-core.git
brew trust social4hyq/core

# 示例：安装 t3-code-cli（把 t3-code-cli 换成下方列表里的任意包名即可）
brew install social4hyq/core/t3-code-cli
```

### 方式三：用 Homebrew 安装 HAP 桌面应用

部分桌面应用也可以通过 Homebrew 交付 HAP，再用 `ohos-app` 部署到设备：

```bash
brew install social4hyq/core/ohos-app social4hyq/core/snow-shot-desktop
ohos-app install snow-shot-desktop --ensure-acl
```

`brew install` 完成后终端会给出该应用具体的 `ohos-app` 安装命令（部分应用不带 `--ensure-acl`）。升级与卸载方法见[应用部署说明](docs/desktop-app-release-notes.md)。

## 有哪些软件

### 可直接安装的桌面应用

以下软件可直接安装运行（社区非官方移植或本仓库自研）：

| 软件 | 包名 | 用途 |
|---|---|---|
| BrewUI | `brewui-desktop` | Homebrew 图形界面与桌面应用管理（本仓库自研） |
| Harbor | `harbor-desktop` | 后台服务托盘管理（本仓库自研，配合 `ohos-systemd`） |
| Bruno | `bruno-desktop` | API 开发与测试 |
| DSH 社区桌面版 | `deepseek-harness-desktop` | DeepSeek Harness 编程助手桌面版 |
| GenOffice | `genoffice-desktop` | 文档、表格、演示文稿与 PDF 办公 |
| Ghostty | `ghostty-desktop` | 终端模拟器 |
| Herdr | `herdr-app-desktop` | 多编程 Agent 会话管理 |
| Magpie | `magpie-desktop` | AI 模型网关管理 |
| Multica | `multica-desktop` | 多编程 Agent 工作区 |
| OpenCode | `opencode-desktop` | OpenCode 编程助手 |
| Orca | `orca-desktop` | 多编程 Agent 并行工作区 |
| RSCode | `rscode-desktop` | 代码编辑器 |
| Snow Shot | `snow-shot-desktop` | 截图、标注与 OCR |
| T3 Code 社区桌面版 | `t3-code-desktop` | T3 Code 编程助手桌面版 |
| Warp | `warp-desktop` | 终端与开发环境 |
| ZCode | `zcode-desktop` | ZCode 编程工具桌面版 |
| Zed | `zed-desktop` | 代码编辑器 |

### 需自行导入官方组件的桌面应用（兼容层外壳）

以下软件只提供运行外壳，**不包含原厂安装包**。安装后需要从对应软件官网获取组件并导入才能使用，请遵守各软件的许可条款：

| 软件 | 包名 | 需要自行准备导入的组件 |
|---|---|---|
| Hybrora AGY | `antigravity-desktop` | Google Antigravity 桌面组件 |
| Hybrora CC | `claude-code-desktop` | Claude / Claude Desktop 桌面组件 |
| Hybrora GPT | `codex-desktop` | ChatGPT 桌面组件（包名 `chatgpt-desktop` 也可安装） |
| Hybrora OBN | `obsidian-desktop` | Obsidian Linux 桌面组件 |

### 命令行与鸿蒙开发工具

| 类别 | 包名 | 说明 |
|---|---|---|
| AI 编程与 Agent | `antigravity-cli`、`claude-code`、`claude-code.latest`、`magpie`、`multica`、`orca`、`t3-code-cli`、`zcode` | AI 编程 CLI、Agent 工作区与模型工具 |
| 终端与 Agent 界面 | `warp-tui`、`brew-services`、`herdr-core`、`ohos-systemd` | Agent TUI（实验快照）、服务管理、Agent 会话核心、用户态 `systemctl` |
| 办公与前端 | `genoffice`、`vite-plus` | 办公文档命令行工具（docx/xlsx/pptx/pdf）、前端统一工具链 `vp` |
| 代码托管与网络 | `atomgit-cli`、`sshport` | AtomGit 命令行客户端、SSH 端口转发 |
| 鸿蒙构建与设备管理 | `ohos-app`、`ohos-device`、`ohos-hdc`、`ohos-hap`、`ohos-hap-clt` | 应用部署编排、设备管理（hdc / sideload）、HAP 签名检查与构建工具链 |
| 运行环境与开发库 | `dotnet`、`dotnet@11`、`ohos-compat-shim`、`avalonia-openharmony`、`qt-ohos-sdk`、`opencv`、`snow-shot-opencv`、`libghostty-vt` | .NET 运行环境、系统差异兼容层、GUI 框架与依赖库 |
| 字体 | `hishell-font` | 为 HiShell 终端配置 Nerd Font |

常用提示：
- `claude-code`（稳定版）和 `claude-code.latest`（最新版）**不能同时安装**，二选一即可。
- `zcode` 默认打开终端界面，`zcode --web` 打开浏览器界面；浏览器界面暂不支持内嵌终端、浏览器自动化和屏幕捕获。
- 部分工具首次安装时需要联网下载上游官方程序，按终端提示操作即可。

## 常见问题

**双击 `.app` 提示无法安装，或提示「未开启外部来源程序安装」？**
先检查三项前置条件是否都满足：系统 ≥ `7.0.0.130SP7`、应用市场 ≥ `7.10.1.300`、已开启「允许非应用市场的应用」。任意一项不满足都可能导致安装器无法唤起或中途失败，升级或开启后重试。

**安装器提示安全风险或非应用市场开发者签名？**
本站的 `.app` 由开发者个人证书签名，未经应用市场审核上架。建议安装前在下载详情页核对 SHA-256 和 Bundle ID，确认来源可信后再安装。

**运行命令行工具时报 `Permission denied`？**
鸿蒙 PC 要求原生可执行文件和动态库必须带代码签名。自行编译或未签名的二进制可能无法运行，请改用通过本 tap / 官方 core 安装或下载站提供的已签名版本（纯 JS/TS 脚本不受影响）。

**部分 Linux 程序在鸿蒙上报兼容性错误？**
可以尝试安装 `ohos-compat-shim` 兼容层并运行 `ohos-shim check` 诊断；它只覆盖部分已知系统差异，具体用法见其[项目说明](https://github.com/social4hyq/ohos-compat-shim)。

**想改用 Harmonybrew 官方 core 的版本？**
以下软件已经能直接从官方 core 安装：`lazygit`、`cryptography`、`hermes-agent`、`yazi`、`uv`、`codegraph`、`zellij`、`llvm@21`、`lld@21`、`libsecret`、`herdr`、`starship`、`pnpm`、`bun`、`opencode`、`dtc`、`vde`、`qemu`、`lunasvg`，以及 `codex`、`cc-switch`、`reasonix`、`deepseek-harness`、`nvm`、`ohos-bst-light`、`node-ohos`。如果你之前装的是本 tap 的旧版，先卸载本 tap 包再安装官方包（以 `bun` 为例）：

```bash
brew update
brew uninstall social4hyq/core/bun
brew install bun
```

官方包名大多相同，少数有改名或命令变化：

| 本 tap 旧包名 | 官方包名 | 使用上的变化 |
|---|---|---|
| `cc-switch` | `cc-switch-cli` | 安装时改用新包名 |
| `node-ohos` | `node` | 安装时改用 `node` |
| `ohos-bst-light` | `ohos-selfsign` | 命令由 `self-sign` 改为 `selfsign` |

`opencode-v1` 已停止维护，官方 `opencode` 是 v2 版本，用法与旧版不同。更多已下线软件记录见[下线记录](docs/offline-history.md)。

## 反馈与更多

- 遇到问题请到 [GitHub Issues](https://github.com/social4hyq/homebrew-core/issues) 反馈，附上 HarmonyOS 版本、软件包名和报错信息。
- 本仓库托管在 GitHub，[AtomGit 镜像仓](https://atomgit.com/social4hyq/homebrew-core) 用于加速国内下载。
- 本软件源向 Harmonybrew 官方 core 的迁移历程、贡献 MR 与各包 PR 统计见[上游迁移记录](docs/upstream-migration.md)。
- npm 包的鸿蒙适配见社区仓 [ohos-npm-ports](https://github.com/ohos-npm-ports/ohos-npm-ports)。

## 致谢

感谢 **hqzing** 的《鸿蒙 PC 底层开发技术详解》系列和开源的自签工具 `ohos-bst-light`，为本 tap 提供了重要参考：

- 《鸿蒙 PC 底层开发技术详解（四）：代码签名机制对我们的影响》 — https://blog.csdn.net/hqzing/article/details/160746583
- 《鸿蒙 PC 底层开发技术详解（七）：二进制自签名算法的实现》 — https://blog.csdn.net/hqzing/article/details/162642397
- 《鸿蒙 PC 底层开发技术详解（八）：鸿蒙 PC 上的问题定位手段》 — https://blog.csdn.net/hqzing/article/details/163311519
- 《在鸿蒙 PC 上使用 Claude Code（最新的 Bun 版本）》 — https://blog.csdn.net/hqzing/article/details/162758675
