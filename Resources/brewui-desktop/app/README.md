# BrewUI — Homebrew GUI for HarmonyOS PC

基于 [BrewUI](https://github.com/Homebrew/BrewUI) 功能与体验对齐的鸿蒙原生 Homebrew 包管理 GUI。界面使用 Rust 与 GPUI 实现（`Resources/brewui-desktop/ui`），采用官方 BrewUI 的浅色/深色资源色板、琥珀色品牌色、无分组侧栏、三栏列表与详情布局和底部控制台；HAP 只保留薄 ArkTS 壳（仅 `DefaultXComponent`）与内嵌 Rust `brewui-host` 宿主执行桥，不包含 ArkUI 业务界面。

## 架构
- **GPUI 界面**：Rust cdylib `libbrewui_ui.so` 通过 `gpui-ohos` + `openharmony-ability` 在 XComponent 中渲染，复用 Herdr 验证过的 OHOS GPUI 平台补丁（输入/IME/文本/渲染/窗口），并修正了 monochrome sprite 颜色编码问题；界面采用官方 BrewUI 设计令牌、右侧详情栏和可折叠底部控制台。
- **ArkTS 壳（无 ArkUI 业务界面）**：`EntryAbility` 继承 `NativeAbility`，负责配置权限、启动内嵌 `brewui-host`、写入宿主 token/路径环境；`pages/Index.ets` 只挂载 `DefaultXComponent`，全部界面由 GPUI 绘制。
- **宿主桥**：纯 Rust 的 `brewui-host`（不依赖 Python 运行时）以 rawfile 打进 HAP，监听 `127.0.0.1:19877`，使用随机配对令牌鉴权。`brew test` 还会编译并运行不依赖 GPUI 的确定性模型测试，覆盖命令导航、任务历史、ANSI 与进度、文本编辑、面板尺寸、语言选择和保存路径校验。

## 页面与能力
- **已安装 / 升级**：统一管理 Formula 与 Cask，支持搜索、全部/Formulae/Casks 本地筛选、隐藏依赖、排序、安装状态与详情、升级/确认卸载/重装/固定、Formula 和 Cask 两阶段汇总升级及 `--dry-run` 预览。详情页提供命令复制、依赖跳转、被依赖关系与卸载保护。
- **发现**：通过宿主机的 `curl` 拉取 Harmonybrew 目录和近 30 天下载统计，支持缓存、热门软件、限 50 条搜索、类型筛选、安装状态与安装。
- **桌面应用管理**：读取已交付桌面应用 descriptor，并通过受限宿主执行 `ohos-app` 合并设备上的真实安装状态、版本与运行状态；支持搜索、状态筛选、直接安装、更新、重装、启动、停止、环境诊断与二次确认的设备卸载。设备卸载保留 formula 和用户数据，便于随时重装。
- **服务 / Doctor / 配置**：查询并控制用户级 `brew-services`、展示 `brew doctor --json` 诊断与修复建议、管理 Tap/信任/`brew.env`、清理缓存、导出 Brewfile 与查看环境报告；支持 80%–150% 界面字体缩放并记忆设置。界面默认跟随系统语言，可在设置中切换中文或 English；导航、命令面板与主要设置文案随语言即时更新并记忆选择。命令面板（Ctrl/Cmd K）集中提供刷新、Brewfile 导出、清理预览、Homebrew 文档、问题反馈和快捷键说明，支持上下选择、Enter 执行及 Escape 关闭。所有文本输入统一支持光标移动、范围选择、点击定位、剪切/复制/粘贴、撤销/重做、Home/End、Delete 与中文 IME 提交，brew.env 还支持多行上下导航。
- **底部控制台**：流式展示宿主任务输出，按终端控制序列原位刷新下载进度，并保留 ANSI 颜色、粗体和暗色样式，支持多任务历史标签、单项关闭、取消、鼠标拖选、全选、复制选区、导出日志、清理已完成任务、拖动调整高度、自动展开开关与收起/展开；按钮、导航、输入框、任务状态和控制台提供可访问性角色、名称、选中与展开状态，并支持键盘焦点激活；每个任务独立保留选区，输出跟随用户滚动位置，控制台高度和自动展开设置会记忆。控制台日志导出与 Brewfile 保存使用应用内路径对话框，目标限制在用户主目录内，由宿主创建缺失目录并校验路径。侧栏与详情栏也支持拖动调宽，并在重启后保留尺寸。

## 安装
```sh
ohos-app install brewui-desktop --ensure-acl
```

旧版本若仍保留 `brewui-desktop` 的 brew-services 单元，升级后首次启动前执行一次：

```sh
brew-services stop brewui-desktop
```

## 内嵌宿主执行桥（`brewui-host`）

`brewui-host` 是纯 Rust 编写的原生执行宿主（不依赖 Python 运行时），以 `rawfile` 形式打进 HAP，由弱沙箱权限（`CUSTOM_SANDBOX` + `READ_WRITE_USER_FILE`）的 EntryAbility 通过 NAPI bridge 释放并启动，监听 `127.0.0.1:19877`，与 HAP 通过随机配对令牌通信；核心功能不再需要 `brew-services` 托管宿主或 `hdc` 配对：

```sh
ohos-app install brewui-desktop --ensure-acl
```

旧版本若仍保留 `brewui-desktop` 的 brew-services 单元，升级后首次启动前执行一次：

```sh
brew-services stop brewui-desktop
```
