# social4hyq/core · 鸿蒙 PC 桌面工具与开发应用

面向鸿蒙 PC（HarmonyOS PC）的第三方 Homebrew tap（基于 [Harmonybrew](https://harmonybrew.atomgit.com)），提供社区移植的桌面应用、命令行工具与鸿蒙开发工具。你可以通过 Homebrew 安装，也可以直接从 **[桌面应用下载站](https://hybrora.com/hmapp/)** 下载 `.app` 安装。npm 包的鸿蒙适配见社区仓 [ohos-npm-ports](https://github.com/ohos-npm-ports/ohos-npm-ports)。

## 快速开始

```bash
brew tap social4hyq/core https://atomgit.com/social4hyq/homebrew-core.git
brew trust social4hyq/core   # 显式信任第三方 tap

# CLI
brew install social4hyq/core/t3-code-cli

# 桌面应用（HAP 部署到设备）
brew install social4hyq/core/ohos-app social4hyq/core/snow-shot-desktop
ohos-app install snow-shot-desktop --ensure-acl
```

通过 Homebrew 安装桌面应用后，还需执行 `ohos-app install` 将应用部署到设备，不会自动安装；安装完成后终端会提示对应应用的安装命令。升级、卸载与签名说明见[应用部署指南](docs/desktop-app-release-notes.md)。想在设备上用图形界面管理软件，可安装 **BrewUI**（`brew install social4hyq/core/brewui-desktop && ohos-app install brewui-desktop`）。

不使用 Homebrew 时，直接从 [桌面应用下载站](https://hybrora.com/hmapp/) 下载已签名的 `.app` 双击安装即可（GitHub 渠道为 `.tar.xz` 压缩包，解压后得到 `.app`）。安装前请确认：**HarmonyOS ≥ 7.0.0.130SP7、应用市场 ≥ 7.10.1.300**，并已开启「设置 → 隐私和安全 → 高级 → 允许非应用市场的应用」。备用下载镜像：<https://social4hyq.github.io/homebrew-core/>。

## 桌面应用

更多截图与安装包下载见 **[桌面应用下载站](https://hybrora.com/hmapp/)**。按安装方式分为两类：

### 直接安装使用

以下应用可直接安装运行（社区非官方移植或本仓库自研）：

| 应用 | Formula | 说明 |
|---|---|---|
| BrewUI | [`brewui-desktop`](Formula/b/brewui-desktop.rb) | Homebrew 图形界面与桌面应用管理（本仓库自研） |
| Harbor | [`harbor-desktop`](Formula/h/harbor-desktop.rb) | 后台服务托盘管理工具（本仓库自研，配合 `ohos-systemd` 使用） |
| Bruno | [`bruno-desktop`](Formula/b/bruno-desktop.rb) | API 开发与测试客户端 |
| DSH 社区桌面版 | [`deepseek-harness-desktop`](Formula/d/deepseek-harness-desktop.rb) | DeepSeek Harness AI 编程助手 |
| GenOffice | [`genoffice-desktop`](Formula/g/genoffice-desktop.rb) | 文档、表格、演示文稿与 PDF 办公套件 |
| Ghostty | [`ghostty-desktop`](Formula/g/ghostty-desktop.rb) | 终端模拟器 |
| Herdr | [`herdr-app-desktop`](Formula/h/herdr-app-desktop.rb) | 多编程 Agent 会话管理工具 |
| Magpie | [`magpie-desktop`](Formula/m/magpie-desktop.rb) | AI 模型网关管理界面 |
| Multica | [`multica-desktop`](Formula/m/multica-desktop.rb) | 多编程 Agent 工作区 |
| OpenCode | [`opencode-desktop`](Formula/o/opencode-desktop.rb) | OpenCode 编程助手桌面客户端 |
| Orca | [`orca-desktop`](Formula/o/orca-desktop.rb) | 多编程 Agent 并行工作区 |
| RSCode | [`rscode-desktop`](Formula/r/rscode-desktop.rb) | 轻量代码编辑器 |
| Snow Shot | [`snow-shot-desktop`](Formula/s/snow-shot-desktop.rb) | 截图、标注与 OCR 工具 |
| T3 Code 社区桌面版 | [`t3-code-desktop`](Formula/t/t3-code-desktop.rb) | T3 Code 编程助手桌面客户端 |
| Warp | [`warp-desktop`](Formula/w/warp-desktop.rb) | 终端与开发环境 |
| ZCode | [`zcode-desktop`](Formula/z/zcode-desktop.rb) | ZCode 编程工具桌面客户端 |
| Zed | [`zed-desktop`](Formula/z/zed-desktop.rb) | 代码编辑器 |

### 需自行导入官方组件（兼容层外壳）

以下应用仅提供运行外壳，**不含原厂安装包**。安装后需自行从对应软件的官方渠道获取并导入组件才能使用，请遵守各软件的许可条款：

| 外壳名称 | Formula | 需自行准备导入的组件 |
|---|---|---|
| Hybrora AGY | [`antigravity-desktop`](Formula/a/antigravity-desktop.rb) | Google Antigravity 桌面组件 |
| Hybrora CC | [`claude-code-desktop`](Formula/c/claude-code-desktop.rb) | Claude / Claude Desktop 桌面组件 |
| Hybrora GPT | [`codex-desktop`](Formula/c/codex-desktop.rb) | ChatGPT 桌面组件（`chatgpt-desktop` 为其别名） |
| Hybrora OBN | [`obsidian-desktop`](Formula/o/obsidian-desktop.rb) | Obsidian Linux 桌面组件 |

## CLI 应用

| 用途 | Formula | 说明 |
|---|---|---|
| AI 编程与 Agent | [`antigravity-cli`](Formula/a/antigravity-cli.rb)、[`claude-code`](Formula/c/claude-code.rb)、[`claude-code.latest`](Formula/c/claude-code.latest.rb)、[`magpie`](Formula/m/magpie.rb)、[`multica`](Formula/m/multica.rb)、[`orca`](Formula/o/orca.rb)、[`t3-code-cli`](Formula/t/t3-code-cli.rb)、[`zcode`](Formula/z/zcode.rb) | AI 编程 CLI、Agent 工作区与模型路由工具 |
| Agent TUI（实验快照） | [`warp-tui`](Formula/w/warp-tui.rb) | Warp Agent 终端交互界面（实验开发快照） |
| 办公 | [`genoffice`](Formula/g/genoffice.rb) | 文档、表格、演示文稿与 PDF 命令行工具 |
| 前端开发 | [`vite-plus`](Formula/v/vite-plus.rb) | 统一前端工具链（`vp` 命令） |
| 代码托管 CLI | [`atomgit-cli`](Formula/a/atomgit-cli.rb) | AtomGit 命令行客户端 |
| 终端与服务 | [`brew-services`](Formula/b/brew-services.rb)、[`herdr-core`](Formula/h/herdr-core.rb)、[`ohos-systemd`](Formula/o/ohos-systemd.rb)、[`sshport`](Formula/s/sshport.rb) | `brew services` 替代、Agent 会话核心、用户态 `systemd`/`systemctl` 与 SSH 端口转发 |
| 系统与鸿蒙开发 | [`dotnet`](Formula/d/dotnet.rb)、[`dotnet@11`](Formula/d/dotnet@11.rb)、[`ohos-hap-clt`](Formula/o/ohos-hap-clt.rb) | .NET SDK 与 HarmonyOS HAP 构建命令行工具 |

- `claude-code` 与 `claude-code.latest` 分别为稳定版和最新版通道，**不能同时安装**。
- `zcode` 默认进入终端界面，运行 `zcode --web` 打开浏览器界面；目前浏览器界面暂不支持内嵌终端、浏览器自动化和屏幕捕获。
- 部分工具首次安装时需要联网下载上游官方程序，请按安装时提示操作。

## 开发与部署工具

| Formula | 用途 |
|---|---|
| [`ohos-app`](Formula/o/ohos-app.rb) | 发现桌面应用并编排签名、部署与设备同步 |
| [`ohos-device`](Formula/o/ohos-device.rb)、[`ohos-hdc`](Formula/o/ohos-hdc.rb) | 通过 hdc 或 sideload 管理设备上的应用，以及 host 模式 hdc 客户端 |
| [`ohos-hap`](Formula/o/ohos-hap.rb)、[`ohos-hap-clt`](Formula/o/ohos-hap-clt.rb) | HAP 签名、验证、检查与构建命令行工具 |
| [`ohos-systemd`](Formula/o/ohos-systemd.rb) | 用户态 `systemd`、`systemctl` 与 `journalctl` 层 |
| [`ohos-compat-shim`](Formula/o/ohos-compat-shim.rb) | 部分鸿蒙系统调用与运行库差异的 LD_PRELOAD 兼容层 |
| [`avalonia-openharmony`](Formula/a/avalonia-openharmony.rb)、[`qt-ohos-sdk`](Formula/q/qt-ohos-sdk.rb) | Avalonia 与 Qt 的 OpenHarmony 开发支持 |
| [`opencv`](Formula/o/opencv.rb)、[`snow-shot-opencv`](Formula/s/snow-shot-opencv.rb)、[`libghostty-vt`](Formula/lib/libghostty-vt.rb) | 图像处理与终端虚拟仿真等构建/运行依赖库 |
| [`hishell-font`](Formula/h/hishell-font.rb) | 为 HiShell 终端安装与配置 Nerd Font |

## 官方 core 迁移

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/upstream-roadmap-dark.svg">
  <img src="docs/images/upstream-roadmap-light.svg" alt="从本 tap 到官方 core：适配、构建、验证后合入，按月份展示 2026 年 5 月至 12 月共 19 个已合入 Formula 的迁移历程；详细包名与 MR 见下表。" width="960">
</picture>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/upstream-tap-pr-stats-dark.svg">
  <img src="docs/images/upstream-tap-pr-stats-light.svg" alt="自有 tap 共 70 个公式包（当前 tap 51 个及已迁往官方 core 的 19 个）的首次合入 PR 日期与后续更新 PR 次数统计图。" width="960">
</picture>

| Formula | 作用 | 状态 | MR |
|---|---|---|---|
| [`lazygit`](https://harmonybrew.atomgit.com/packages/#formula/lazygit) | Git 终端界面，在终端里用键盘完成暂存、提交、分支、rebase 等操作 | ✅ 已合入 | [!8586](https://gitcode.com/Harmonybrew/homebrew-core/merge_requests/8586) |
| [`cryptography`](https://harmonybrew.atomgit.com/packages/#formula/cryptography) | Python 事实标准的加密库，SSH、TLS、证书、JWT 等大量 Python 库的底层依赖 | ✅ 已合入 | [!10480](https://gitcode.com/Harmonybrew/homebrew-core/merge_requests/10480) |
| [`hermes-agent`](https://harmonybrew.atomgit.com/packages/#formula/hermes-agent) | Nous Research 的自我进化 AI Agent，能从经验中沉淀出可复用的技能 | ✅ 已合入 | [!10485](https://gitcode.com/Harmonybrew/homebrew-core/merge_requests/10485) |
| [`yazi`](https://harmonybrew.atomgit.com/packages/#formula/yazi) | Rust 编写、异步 I/O 的极速终端文件管理器，支持预览与插件 | ✅ 已合入 | [!10780](https://gitcode.com/Harmonybrew/homebrew-core/merge_requests/10780) |
| [`uv`](https://harmonybrew.atomgit.com/packages/#formula/uv) | Rust 编写的极速 Python 包安装器与解析器，可替代 pip、venv 等 | ✅ 已合入 | [!17130](https://gitcode.com/Harmonybrew/homebrew-core/merge_requests/17130) |
| [`codegraph`](https://harmonybrew.atomgit.com/packages/#formula/codegraph) | 面向 AI coding agent 的预索引代码知识图谱，全本地运行，让 agent 少读文件、省 token | ✅ 已合入 | [!17567](https://gitcode.com/Harmonybrew/homebrew-core/merge_requests/17567) |
| [`zellij`](https://harmonybrew.atomgit.com/packages/#formula/zellij) | 可扩展的终端工作区，以终端复用器为基础，支持 WASM 插件 | ✅ 已合入 | [!17569](https://gitcode.com/Harmonybrew/homebrew-core/merge_requests/17569)（[!18645](https://gitcode.com/Harmonybrew/homebrew-core/merge_requests/18645)） |
| [`llvm@21`](https://harmonybrew.atomgit.com/packages/#formula/llvm@21) | 现代编译器基础设施（clang 等），C/C++ 等原生工具链的基础 | ✅ 已合入 | [!18194](https://gitcode.com/Harmonybrew/homebrew-core/merge_requests/18194) |
| [`lld@21`](https://harmonybrew.atomgit.com/packages/#formula/lld@21) | LLVM 的链接器，链接速度快 | ✅ 已合入 | [!18536](https://gitcode.com/Harmonybrew/homebrew-core/merge_requests/18536) |
| [`libsecret`](https://harmonybrew.atomgit.com/packages/#formula/libsecret) | GNOME 的密钥存储库，不少 CLI 工具靠它安全保存密码和令牌 | ✅ 已合入 | [!18633](https://gitcode.com/Harmonybrew/homebrew-core/merge_requests/18633) |
| [`herdr`](https://harmonybrew.atomgit.com/packages/#formula/herdr) | 住在终端里的 Agent 复用器，一个界面管理多个 coding agent 会话 | ✅ 已合入 | [!18651](https://gitcode.com/Harmonybrew/homebrew-core/merge_requests/18651)（[!20617](https://gitcode.com/Harmonybrew/homebrew-core/merge_requests/20617)、[!20719](https://gitcode.com/Harmonybrew/homebrew-core/merge_requests/20719)） |
| [`starship`](https://harmonybrew.atomgit.com/packages/#formula/starship) | 跨 shell 的极简、高度可定制的终端提示符 | ✅ 已合入 | [!18673](https://gitcode.com/Harmonybrew/homebrew-core/merge_requests/18673)（[!18770](https://gitcode.com/Harmonybrew/homebrew-core/merge_requests/18770)） |
| [`pnpm`](https://harmonybrew.atomgit.com/packages/#formula/pnpm) | 快速、省磁盘的 Node 包管理器 | ✅ 已合入 | [!20806](https://gitcode.com/Harmonybrew/homebrew-core/merge_requests/20806) |
| [`bun`](https://harmonybrew.atomgit.com/packages/#formula/bun) | 集运行时、包管理、测试、打包于一体的极速 JavaScript 工具链 | ✅ 已合入 | [!21450](https://gitcode.com/Harmonybrew/homebrew-core/merge_requests/21450) |
| [`opencode`](https://harmonybrew.atomgit.com/packages/#formula/opencode) | 开源的终端 AI 编程助手，支持多种模型提供商 | ✅ 已合入 | [!21455](https://gitcode.com/Harmonybrew/homebrew-core/merge_requests/21455) |
| [`dtc`](https://harmonybrew.atomgit.com/packages/#formula/dtc) | 设备树工具链：编译、反编译 DTS/DTB，并提供 libfdt 与配套操作工具 | ✅ 已合入 | [!21461](https://gitcode.com/Harmonybrew/homebrew-core/merge_requests/21461) |
| [`vde`](https://harmonybrew.atomgit.com/packages/#formula/vde) | 用户态虚拟以太网交换与连接工具，可将虚拟机、进程和网络命名空间接入虚拟网络 | ✅ 已合入 | [!22650](https://gitcode.com/Harmonybrew/homebrew-core/merge_requests/22650) |
| [`qemu`](https://harmonybrew.atomgit.com/packages/#formula/qemu) | 通用机器模拟器与虚拟化器：可运行完整客户机系统或跨架构用户态程序，并提供磁盘镜像工具 | ✅ 已合入 | [!24240](https://gitcode.com/Harmonybrew/homebrew-core/merge_requests/24240) |
| [`lunasvg`](https://harmonybrew.atomgit.com/packages/#formula/lunasvg) | 用 C++ 编写的轻量级 SVG 渲染与操作库 | ✅ 已合入 | [!32901](https://gitcode.com/Harmonybrew/homebrew-core/merge_requests/32901) |
| `vite-plus` | VoidZero 的 Web 统一工具链，一个 `vp` 命令覆盖创建、开发、检查、格式化、测试、构建 | 计划合入 | — |
| `zcode` | 智谱的 AI 编程工具，支持终端交互（TUI）、Agent CLI 和浏览器界面 | 待定 | — |
| `ohos-compat-shim` | 兜底鸿蒙与标准 Linux 底层差异的 LD_PRELOAD 兼容层，随 `claude-code.latest` 自动安装 | 待定 | — |
| `claude-code` / `claude-code.latest` | Anthropic 官方 Claude Code 终端版（stable / latest 两个频道） | 无计划（闭源，只能拉取官方二进制） | — |
| `sshport` | 把远程开发机的服务端口映射到本机同名端口 | 无计划（内部小工具） | — |
| `hishell-font` | 为鸿蒙 PC 终端（HiShell）安装并配置 Nerd Font | 无计划（内部小工具） | — |

括号内 MR 为后续修复。

## 改用官方 core 版本

上表标记「已合入」的软件，以及 `codex`、`cc-switch`、`reasonix`、`deepseek-harness`、`nvm`、`ohos-bst-light`、`node-ohos`，现在都可以直接从 [Harmonybrew 官方 core](https://harmonybrew.atomgit.com) 安装。

如果你之前安装过本 tap 的旧版本，建议先卸载本 tap 版本、再安装官方版本（以 bun 为例）：

```bash
brew update
brew uninstall social4hyq/core/bun
brew install bun
```

大部分软件切换后包名不变，下面几款名称有变化：

| 本 tap 旧包名 | 官方包名 | 使用上的变化 |
|---|---|---|
| `cc-switch` | [`cc-switch-cli`](https://harmonybrew.atomgit.com/packages/#formula/cc-switch-cli) | |
| `node-ohos` | [`node`](https://harmonybrew.atomgit.com/packages/#formula/node) | |
| `ohos-bst-light` | [`ohos-selfsign`](https://harmonybrew.atomgit.com/packages/#formula/ohos-selfsign) | 命令由 `self-sign` 改为 `selfsign` |

`opencode-v1` 已停止维护；官方 `opencode` 为 v2 版本，用法与旧版不同。其他已下线软件见[下线记录](docs/offline-history.md)。

## 已知限制

- 鸿蒙 PC 要求原生程序经过代码签名：自行编译或未签名的可执行文件可能因 `Permission denied` 无法运行（纯 JS/TS 脚本不受影响）。
- `ohos-compat-shim` 只兼容部分系统差异，不会对所有工具自动生效。遇到兼容性报错时，可先运行 `ohos-shim check` 检查，用法见[项目说明](https://github.com/social4hyq/ohos-compat-shim)与[已知限制文档](docs/known-limitations.md)。

## 反馈与仓库

遇到问题请到 [GitHub Issues](https://github.com/social4hyq/homebrew-core/issues) 反馈，附上 HarmonyOS 版本、`<工具> --version` 输出和复现命令。代码托管在 GitHub，[AtomGit 镜像仓](https://atomgit.com/social4hyq/homebrew-core) 用于加速国内软件包下载。

维护与适配文档：[HAP 桌面应用规范](docs/hap-app-formulae.md) · [桌面应用部署与发版](docs/desktop-app-release-notes.md)

## 致谢

感谢 **hqzing** 的《鸿蒙 PC 底层开发技术详解》系列和开源的自签工具 `ohos-bst-light`，为本 tap 提供了重要参考：

- 《鸿蒙 PC 底层开发技术详解（四）：代码签名机制对我们的影响》 — https://blog.csdn.net/hqzing/article/details/160746583
- 《鸿蒙 PC 底层开发技术详解（七）：二进制自签名算法的实现》 — https://blog.csdn.net/hqzing/article/details/162642397
- 《鸿蒙 PC 底层开发技术详解（八）：鸿蒙 PC 上的问题定位手段》 — https://blog.csdn.net/hqzing/article/details/163311519
- 《在鸿蒙 PC 上使用 Claude Code（最新的 Bun 版本）》 — https://blog.csdn.net/hqzing/article/details/162758675
