# BrewUI — Homebrew GUI for HarmonyOS PC

基于 [BrewUI](https://github.com/Homebrew/BrewUI) 功能与体验对齐的鸿蒙原生 Homebrew 包管理 GUI。界面使用 Rust 与 GPUI 实现（`Resources/brewui-desktop/ui`），采用官方 BrewUI 的浅色/深色资源色板、琥珀色品牌色、无分组侧栏、三栏列表与详情布局和底部控制台。BrewUI 管理本机已有的 Homebrew。

## 架构
- **GPUI 界面**：Rust cdylib `libbrewui_ui.so` 通过 `gpui-ohos` + `openharmony-ability` 在 XComponent 中渲染，复用 Herdr 验证过的 OHOS GPUI 平台补丁（输入/IME/文本/渲染/窗口），并修正了 monochrome sprite 颜色编码问题；界面采用官方 BrewUI 设计令牌、右侧详情栏和可折叠底部控制台。
- **ArkTS 壳**：调试安装使用已注入的令牌；`.app` 与调试安装声明 `CUSTOM_SANDBOX` 和 `ACCESS_USER_FULL_DISK`，本地安装首次在系统设置中开启一次“允许访问全盘文件”后，应用会自动感知授权状态并在沙箱内生成令牌、直接启动 HAP 内嵌的执行端（`libs/arm64/brewui-host.bin`），不依赖额外安装 `brewui-desktop` formula。应用自己的配置和令牌留在沙箱内。
- **宿主桥**：`brewui-host` 会随 `.app` 打进 HAP 的 `libs/arm64/brewui-host.bin`，调试安装时则直接启动 formula 安装的 `brewui-host`，监听 `127.0.0.1:19877`，使用随机令牌鉴权；应用不会再向 `~/.local/state/brewui` 释放执行端或写运行日志。

## 页面与能力
- **已安装 / 升级**：统一管理 Formula 与 Cask，支持搜索、全部/Formulae/Casks 本地筛选、隐藏依赖、排序、安装状态与详情、升级/确认卸载/重装/固定、Formula 和 Cask 两阶段汇总升级及 `--dry-run` 预览。详情页提供命令复制、依赖跳转、被依赖关系与卸载保护。
- **发现**：通过宿主机的 `curl` 拉取 Harmonybrew 目录和近 30 天下载统计，支持缓存、热门软件、限 50 条搜索、类型筛选、安装状态与安装。
- **桌面应用管理（双通道）**：合并两个独立来源展示桌面应用。侧载通道从 `https://hybrora.com/hmapp/index.json` 读取应用目录、版本、SHA-256 与下载链接，并从 `https://harmonybrew-dl.pages.dev/stats.json` 拉取实时下载计数（失败时回退目录静态值），支持按默认名称/最近更新/最多下载/最新发布排序、按自有/社区移植/兼容层分类筛选，详情区分版本首次发布与最近更新；点击下载 `.app` 时先向计数服务 `/hit` 异步上报（AtomGit/GitHub 分渠道、本地计数即时 +1）再打开浏览器，交给系统安装器确认安装；调试通道读取本地 Tap Formula 与已交付 descriptor，通过受限宿主执行 `ohos-app` 合并设备上的真实安装状态、版本与运行状态，支持搜索、状态筛选、调试安装、更新、重装、启动、停止、环境诊断与二次确认的设备卸载。两个通道分别操作；同一应用两条通道共用 Bundle ID，切换前需要先卸载现有版本，应用数据可能丢失。设备卸载保留 formula 和用户数据，便于随时重装。
- **服务 / Doctor / 配置**：查询并控制用户级 `brew-services`、展示 `brew doctor --json` 诊断与修复建议、管理 Tap/信任/`brew.env`、清理缓存、导出 Brewfile 与查看环境报告；支持 80%–150% 界面字体缩放并记忆设置。界面默认跟随系统语言，可在设置中切换中文或 English；导航、命令面板与主要设置文案随语言即时更新并记忆选择。命令面板（Ctrl/Cmd K）集中提供刷新、Brewfile 导出、清理预览、Homebrew 文档、问题反馈和快捷键说明，支持上下选择、Enter 执行及 Escape 关闭。所有文本输入统一支持光标移动、范围选择、点击定位、剪切/复制/粘贴、撤销/重做、Home/End、Delete 与中文 IME 提交，brew.env 还支持多行上下导航。
- **底部控制台**：流式展示宿主任务输出，按终端控制序列原位刷新下载进度，并保留 ANSI 颜色、粗体和暗色样式，支持多任务历史标签、单项关闭、取消、鼠标拖选、全选、复制选区、导出日志、清理已完成任务、拖动调整高度、自动展开开关与收起/展开；按钮、导航、输入框、任务状态和控制台提供可访问性角色、名称、选中与展开状态，并支持键盘焦点激活；每个任务独立保留选区，输出跟随用户滚动位置，控制台高度和自动展开设置会记忆。控制台日志导出与 Brewfile 保存使用应用内路径对话框，目标限制在用户主目录内，由宿主创建缺失目录并校验路径。侧栏与详情栏也支持拖动调宽，并在重启后保留尺寸。

## 安装
桌面应用下载页：<https://hybrora.com/hmapp/>。

使用 Homebrew 调试签名安装：

```sh
brew install social4hyq/core/brewui-desktop
ohos-app install brewui-desktop
```

双击安装 Developer ID `.app` 时，本地安装应用无需申请 ACL：首次打开 BrewUI 会引导到系统设置开启“允许访问全盘文件”，开启后应用自动检测权限并启动 HAP 内嵌的执行端进入主界面，无需额外安装 `brewui-desktop` formula。后续打开直接进入主界面，不再显示引导页。
