# Harmonybrew 第三方 tap · 鸿蒙 PC 应用与工具

为鸿蒙 PC 提供 CLI、桌面应用与开发工具。[Harmonybrew](https://harmonybrew.atomgit.com) 是 Homebrew 的鸿蒙移植。npm 包的鸿蒙适配在社区仓 [ohos-npm-ports](https://github.com/ohos-npm-ports/ohos-npm-ports)，npm 包装不上或跑不起来时先去那里找。

## 快速开始

```bash
brew tap social4hyq/core https://atomgit.com/social4hyq/homebrew-core.git
brew trust social4hyq/core   # 显式信任第三方 tap

# CLI
brew install social4hyq/core/t3-code-cli

# 桌面应用：先交付 HAP，再显式签名并部署到设备
brew install social4hyq/core/ohos-app social4hyq/core/obsidian-desktop
ohos-app install obsidian-desktop
```

`brew install <name>-desktop` 只交付 HAP 和描述文件，不会自动安装到设备。应用安装、升级与卸载方式见[桌面应用部署说明](docs/desktop-app-release-notes.md)。

不想安装 brew 时，可以直接从[桌面应用下载页](https://social4hyq.github.io/homebrew-core/)下载已签名的 `.app`（AtomGit 直链，GitHub 镜像为 `.tar.xz` 压缩包）进行侧载安装。**侧载同时要求 HarmonyOS 系统版本 ≥ 7.0.0.130SP7 且应用市场版本 ≥ 7.10.1.300（两项缺一不可）**，并在「设置 → 隐私和安全 → 高级」开启「允许非应用市场的应用」，满足后双击 `.app` 按提示安装。下载页由 CI 根据 release 元数据自动生成，AtomGit 与 GitHub 双源提供下载。

## 桌面应用

| 应用 | Formula | 说明 |
|---|---|---|
| Antigravity | [`antigravity-desktop`](Formula/a/antigravity-desktop.rb) | Google AI 编程桌面应用 |
| BrewUI | [`brewui-desktop`](Formula/b/brewui-desktop.rb) | HarmonyOS PC 上的 Homebrew 图形界面 |
| Bruno | [`bruno-desktop`](Formula/b/bruno-desktop.rb) | API 开发与测试客户端 |
| ChatGPT | [`codex-desktop`](Formula/c/codex-desktop.rb) | ChatGPT 桌面应用 |
| Claude Code | [`claude-code-desktop`](Formula/c/claude-code-desktop.rb) | Claude Code 桌面应用 |
| DeepSeek Harness | [`deepseek-harness-desktop`](Formula/d/deepseek-harness-desktop.rb) | DeepSeek Harness 桌面应用 |
| GenOffice | [`genoffice-desktop`](Formula/g/genoffice-desktop.rb) | AI 办公套件 |
| Herdr | [`herdr-app-desktop`](Formula/h/herdr-app-desktop.rb) | Agent 会话管理桌面应用 |
| Magpie | [`magpie-desktop`](Formula/m/magpie-desktop.rb) | AI 模型网关桌面应用 |
| Multica | [`multica-desktop`](Formula/m/multica-desktop.rb) | AI Agent 工作区 |
| Obsidian | [`obsidian-desktop`](Formula/o/obsidian-desktop.rb) | 知识管理与笔记 |
| OpenCode | [`opencode-desktop`](Formula/o/opencode-desktop.rb) | OpenCode 桌面客户端 |
| Orca | [`orca-desktop`](Formula/o/orca-desktop.rb) | 编程 Agent 工作区 |
| Snow Shot | [`snow-shot-desktop`](Formula/s/snow-shot-desktop.rb) | 截图与标注工具 |
| T3 Code | [`t3-code-desktop`](Formula/t/t3-code-desktop.rb) | T3 Code 桌面客户端 |
| ZCode | [`zcode-desktop`](Formula/z/zcode-desktop.rb) | 智谱 AI 编程桌面应用 |

`chatgpt-desktop` 是 `codex-desktop` 的别名。桌面应用的交付模型、命名约定与维护规范见 [HAP 桌面应用 formula 规范](docs/hap-app-formulae.md)。

## CLI 应用

| 用途 | Formula | 说明 |
|---|---|---|
| AI 编程 | [`antigravity-cli`](Formula/a/antigravity-cli.rb)、[`claude-code`](Formula/c/claude-code.rb)、[`claude-code.latest`](Formula/c/claude-code.latest.rb)、[`magpie`](Formula/m/magpie.rb)、[`multica`](Formula/m/multica.rb)、[`orca`](Formula/o/orca.rb)、[`t3-code-cli`](Formula/t/t3-code-cli.rb)、[`zcode`](Formula/z/zcode.rb) | AI 编程 CLI、Agent 工作区与模型工具 |
| 办公 | [`genoffice`](Formula/g/genoffice.rb) | 文档、表格、演示文稿与 PDF 命令行工具 |
| 前端开发 | [`vite-plus`](Formula/v/vite-plus.rb) | 统一前端工具链，使用 `vp` 命令 |
| 终端与服务 | [`brew-services`](Formula/b/brew-services.rb)、[`herdr-core`](Formula/h/herdr-core.rb)、[`sshport`](Formula/s/sshport.rb) | 服务管理、Agent 会话管理与 SSH 端口转发 |
| 系统与鸿蒙开发 | [`dotnet`](Formula/d/dotnet.rb)、[`ohos-hap-clt`](Formula/o/ohos-hap-clt.rb) | .NET SDK 与 HarmonyOS HAP 构建命令行工具 |

`claude-code` 与 `claude-code.latest` 分别跟随 stable、latest 频道，两者不能同时安装。`zcode` 默认进入终端交互界面，`zcode --web` 启动浏览器界面；鸿蒙版的 Web 内嵌终端、浏览器自动化和屏幕捕获暂不可用。部分工具安装时可能需要联网下载官方程序，具体以对应 Formula 为准。

## 开发与部署工具

| Formula | 用途 |
|---|---|
| [`ohos-app`](Formula/o/ohos-app.rb) | 发现桌面应用并编排签名、部署与设备同步 |
| [`ohos-device`](Formula/o/ohos-device.rb) | 通过 hdc 或 sideload 管理设备上的应用 |
| [`ohos-hap`](Formula/o/ohos-hap.rb)、[`ohos-hap-clt`](Formula/o/ohos-hap-clt.rb) | HAP 签名、验证、检查与构建工具 |
| [`ohos-compat-shim`](Formula/o/ohos-compat-shim.rb) | 部分鸿蒙系统调用与运行库差异的兼容层 |
| [`avalonia-openharmony`](Formula/a/avalonia-openharmony.rb)、[`qt-ohos-sdk`](Formula/q/qt-ohos-sdk.rb) | Avalonia 与 Qt 的 OpenHarmony 开发支持 |
| [`opencv`](Formula/o/opencv.rb)、[`snow-shot-opencv`](Formula/s/snow-shot-opencv.rb) | 图像处理与桌面应用构建依赖 |
| [`hishell-font`](Formula/h/hishell-font.rb) | 为 HiShell 终端安装与配置 Nerd Font |

## 官方 core 迁移

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/upstream-roadmap-dark.svg">
  <img src="docs/images/upstream-roadmap-light.svg" alt="从本 tap 到官方 core：适配、构建、验证后合入，按月份展示 2026 年 5 月至 10 月的合入历程；详细包名与 MR 见下表。" width="960">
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
| `vite-plus` | VoidZero 的 Web 统一工具链，一个 `vp` 命令覆盖创建、开发、检查、格式化、测试、构建 | 计划合入 | — |
| `zcode` | 智谱的 AI 编程工具，支持终端交互（TUI）、Agent CLI 和浏览器界面 | 待定 | — |
| `ohos-compat-shim` | 兜底鸿蒙与标准 Linux 底层差异的 LD_PRELOAD 兼容层，随 `claude-code.latest` 自动安装 | 待定 | — |
| `claude-code` / `claude-code.latest` | Anthropic 官方 Claude Code 终端版（stable / latest 两个频道） | 无计划（闭源，只能拉取官方二进制） | — |
| `sshport` | 把远程开发机的服务端口映射到本机同名端口 | 无计划（内部小工具） | — |
| `hishell-font` | 为鸿蒙 PC 终端（HiShell）安装并配置 Nerd Font | 无计划（内部小工具） | — |

已合入的 Formula 名称链接到官方软件包页面；MR 栏括号内为后续修复。已下线条目仅作记录，不代表仍可安装。

## 迁移说明

上表「已合入」的 formula，以及 `codex`、`cc-switch`、`reasonix`、`deepseek-harness`、`nvm`、`ohos-bst-light`、`node-ohos`，现已由官方 core 提供。已安装本 tap 旧版的用户，先卸载旧包，再安装官方包（以下以 bun 为例）：

```bash
brew update
brew uninstall social4hyq/core/bun
brew install bun
```

通常官方名与旧名相同，以下几项例外：

| 本 tap 旧名 | 官方名 | 备注 |
|---|---|---|
| `cc-switch` | [`cc-switch-cli`](https://harmonybrew.atomgit.com/packages/#formula/cc-switch-cli) | |
| `node-ohos` | [`node`](https://harmonybrew.atomgit.com/packages/#formula/node) | |
| `ohos-bst-light` | [`ohos-selfsign`](https://harmonybrew.atomgit.com/packages/#formula/ohos-selfsign) | 命令由 `self-sign` 改为 `selfsign` |

`opencode-v1` 已停止维护；官方 `opencode` 为 v2，不是 v1 的原样替代。其余下线项与改名记录见 [docs/offline-history.md](docs/offline-history.md)。

## 已知限制

鸿蒙 PC 对原生可执行文件和动态库有代码签名要求；自行编译或下载的未签名二进制可能因 `Permission denied` 无法运行。纯 JS/TS 脚本不需要二进制签名。

`ohos-compat-shim` 只处理部分已知的系统调用与运行库差异，并非所有工具都会自动加载。需要诊断时可运行 `ohos-shim check`，兼容层的使用方式见其[项目说明](https://github.com/social4hyq/ohos-compat-shim)。历史限制与排查线索见 [docs/known-limitations.md](docs/known-limitations.md)；具体表现以当前系统和工具版本为准。

## HAP 桌面应用 formula

`*-desktop` 类 formula 的交付模型、三命令架构、目录布局（`Patches/` 与 `Resources/`）、标准骨架和命名约定见 [docs/hap-app-formulae.md](docs/hap-app-formulae.md)。发版与从旧版升级的清理顺序见 [docs/desktop-app-release-notes.md](docs/desktop-app-release-notes.md)。

## 反馈与仓库

问题请到 [GitHub Issues](https://github.com/social4hyq/homebrew-core/issues) 反馈，附 HarmonyOS 版本、`<工具> --version`、复现命令。本仓库以 GitHub 为唯一源头；[atomgit 同名仓库](https://atomgit.com/social4hyq/homebrew-core) 是单向镜像，只为国内更快下载 bottle，请勿向其推送或开 PR。

## 致谢

感谢 **hqzing** 的《鸿蒙 PC 底层开发技术详解》系列和开源的自签工具 `ohos-bst-light`，为本 tap 提供了重要参考：

- 《鸿蒙 PC 底层开发技术详解（四）：代码签名机制对我们的影响》 — https://blog.csdn.net/hqzing/article/details/160746583
- 《鸿蒙 PC 底层开发技术详解（七）：二进制自签名算法的实现》 — https://blog.csdn.net/hqzing/article/details/162642397
- 《鸿蒙 PC 底层开发技术详解（八）：鸿蒙 PC 上的问题定位手段》 — https://blog.csdn.net/hqzing/article/details/163311519
- 《在鸿蒙 PC 上使用 Claude Code（最新的 Bun 版本）》 — https://blog.csdn.net/hqzing/article/details/162758675
