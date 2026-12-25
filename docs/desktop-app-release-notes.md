# 桌面应用清场重构：发版说明

本次重构把全部 17 个 HAP 桌面应用统一到三命令架构（`ohos-app` / `ohos-hap` / `ohos-device`），改为 descriptor-only 交付，并移除旧的 `app-installer` / `<name>-app` 安装轨。

## 用户需要做什么

`brew install` 不再自动装机、不再弹登录、不再启动应用。安装和部署是两步：

```
brew install social4hyq/core/<name>-desktop    # 只交付 HAP 与 descriptor
ohos-app install <name>-desktop                # 显式签名并部署到设备
```

`ohos-app install` 默认不启动应用（加 `--start` 才启动），失败返回非零，没有 pending 队列或后台重试。设备部署的显式性由用户掌控。

## 从旧版升级的清理顺序

删除 tap 文件不会清除用户机器上已装 keg 的 bin/launch 配置和 shell rc 里的旧命令。请按以下顺序显式清理，再装新工具：

1. 卸载旧 app formula：
   ```
   brew uninstall <name>-app          # 例：codex-app、opencode-app、deepseek-harness-app
   brew uninstall app-installer
   ```
2. 清理 shell 配置里对旧命令的引用：`app-installer`、`hap-installer`、`hap-app`、`<name>-app`、`devecocli`（含 `~/.shellrc` / `~/.zshrc` 里的绝对路径启动项）。
3. 安装新工具：
   ```
   brew install social4hyq/core/ohos-app ohos-hap ohos-device
   brew install social4hyq/core/<name>-desktop
   ```
4. 显式部署（按需，不自动）：
   ```
   ohos-app install <name>-desktop
   ```

跳过第 1、2 步会出现旧 bin 占位或命令冲突；本说明不替用户自动完成这些动作。

## 命令对应关系

| 旧 | 新 |
|---|---|
| `<name>-app install` | `ohos-app install <name>-desktop` |
| `<name>-app uninstall` | `ohos-app uninstall <name>-desktop`（默认保留设备数据，`--purge` 清除） |
| `<name>-app start\|stop\|status` | `ohos-app start\|stop\|status <name>-desktop` |
| `hap-installer` / `app-installer`（签名/装机） | `ohos-hap`（签名/验证）、`ohos-device`（设备部署） |
| `brew install` 后自动安装 | 无；显式 `ohos-app install` |

旧的 `app-installer`、`hap-installer`、`hap-app`、`<name>-app` 命令不再提供，不做兼容 shim。

## 数据与兼容性

- bundle ID 保持不变，已装应用沙箱里的数据不因 formula 改名而丢失。
- 不自动重装或降级设备上的应用：是否用新 HAP 覆盖由用户通过 `ohos-app install` 决定。
- 旧资产与旧 release 暂不清理；若新体系发现问题，以新方式修复或增加 `revision` 重发。

## 本机调试签名的 ACL 要求（Electron 桌面应用）

Electron 桌面应用的运行时固定为 CPF-Electron 40.0.1（Chromium 144 / Node 24）。
40 的子进程走 `TryStartNativeChildProcess`，需要 `ohos.permission.kernel.DISABLE_CODE_MEMORY_PROTECTION`
等 ACL 才能加载 `libadapter.so` 和包内原生程序。`developer_id` 的 release Profile
`allowed-acls` 为空，release 签名会以 `Network service crashed` 或 `libadapter.so: Permission denied`
失败。

本机调试请使用 **与 HAP 相同 bundle 名** 的 debug Profile，并保证 Profile 的
`allowed-acls` 至少包含：

- `ohos.permission.CUSTOM_SANDBOX`
- `ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY`
- `ohos.permission.kernel.DISABLE_CODE_MEMORY_PROTECTION`
- 需要访问用户文件或剪贴板时：`READ_WRITE_USER_FILE`、`READ_PASTEBOARD`

注意：

- 不要为了迁就已有 debug Profile 去改 HAP 的 `bundleName`。ArkTS 的 normalized OHM URL
  内含 bundle 名，改名后应用会以 `Cannot find module 'ets/Application/AbilityStage'` 启动失败。
- debug Profile 绑定设备 UDID，只用于本机调试，不能分发。
- 签名步骤：

  ```
  # 1. 准备与 HAP 同 bundle 的签名工程，并在 module.json5 的 requestPermissions 里声明上述 ACL
  # 2. 在工程目录生成 debug 签名材料
  devecocli signature generate
  # 3. 用工程产出的 p12/cer/p7b 签 HAP
  hap-sign-tool sign-app -mode localSign -signCode 1 ...
  # 4. 安装
  hdc install <signed.hap>
  ```

## 发布状态

bottle 在 PR 合入时由 CI 构建并发布到公开 atomgit release，formula 的 `bottle do root_url` 指向对应 tag，`brew install` 直接 pour，无需本机源码构建。17 个 `*-desktop` formula 与三个命令组件均已发布 bottle。


## 直接下载 `.app`（侧载安装）

不依赖 `brew` 的用户可以从[桌面应用下载页](https://social4hyq.github.io/homebrew-core/)下载各应用最新发布的安装包：

1. 先确认两项侧载前置版本同时达标：**HarmonyOS 系统版本 ≥ 7.0.0.130SP7**、**应用市场版本 ≥ 7.10.1.300**（缺一不可），并在「设置 → 隐私和安全 → 高级」打开「允许非应用市场的应用」；
2. 优先点击 **AtomGit 下载**，得到 `<formula>-<version>.app`；直接双击 `.app`，按系统提示完成侧载安装；
3. **GitHub 镜像** 提供 `<formula>-<version>-app.tar.xz`（GitHub Release 不允许直接上传 `.app` 扩展名），解压后双击其中的 `.app`；
4. 可对照页面或 release 中的 SHA-256 校验下载文件。

`.app` 采用 DevEco Studio installerMode 的安装器兼容布局（`manifest.json` + `Contents/<bundle_下划线>/<module>-default.hap`）并带外层签名。发布流水线把直接 `.app` 上传到 AtomGit 主 release，把 `.tar.xz` 镜像与 `<formula>-<version>.app.json` 元数据上传到 GitHub 版本镜像 release；下载页（workflow `desktop-downloads`）在 desktop `.app` 发布并校验通过后通过 `repository_dispatch` 触发重建（密集触发由同一 concurrency group 自动合并排队任务），并以每 10 分钟定时任务兜底（catalog 相比线上 `index.json` 无变化时跳过 Pages 部署），生成静态页面、`index.json` 与 `SHA256SUMS`。使用 `ohos-app` 或 `brew install` 的部署流程不受影响。
