# 内嵌 CLI 的桌面应用打包

本文说明 `.github/scripts/pack_app.py` 与 `.github/scripts/pack-app.sh`
如何把一个桌面 formula 的 HAP 变成运行时不再依赖 brew 的完整交付物。

## 为什么 CLI 必须放 `libs/<abi>/`

实测（2026-12-05 在鸿蒙 PC 上的对照实验）：同一个 ELF 放在
`resources/resfile/` 下，安装后即使权限是 755，Electron `spawn` 也会得到
`EPERM`；放到 `libs/arm64-v8a/` 并在 `module.json` 的
`module.executableBinaryPaths` 中声明后，安装时会被赋予执行位，可以正常启动。

因此打包器做五件事：

1. 把 formula 依赖的 CLI 从 Cellar 复制到 HAP 的 `libs/arm64-v8a/<name>`，
   以 stored、0755 写入并校验字节一致；`<name>` 必须带 `.`（见下节）；
2. 把 CLI 依赖的共享库（如 bash 的 readline/ncurses、ripgrep 的 pcre2）以
   `libs[]` 复制到同一目录（0644），运行期用 `LD_LIBRARY_PATH` 指向它，
   避免 ELF 的 RUNPATH 回落到 Cellar；
3. 强制 `module.extractNativeLibs = true`，追加 `executableBinaryPaths`；
4. 用 spec 指定的内嵌入口替换 Electron 的 `main.cjs`（及同目录启动文件）；
5. 拒绝 `libs/` 下任何文件名不含 `.` 的条目（包括基础 HAP 自带的）。

### 为什么 `libs/` 里的文件名必须带 `.`

实测（hap-sign-tool 1.0.0，SDK 26）：`sign-app -signCode 1` 只会为
`libs/**` 下**文件名含 `.`** 的条目写入 native-lib 代码签名，无后缀条目被
静默跳过。安装器（`InstalldOperator::ObtainNativeSoFile` /
`PrepareEntryMap`）却要求 `libs/<abi>/` 下**每个**文件都能在 code-sign
block 中找到签名，数量不一致就报 `enable code signature failed: 8519738`
（hdc 侧表现为 `code:9568393 error: verify code signature failed`）。

所以 CLI 一律命名为 `<name>.bin`。需要裸名调用的（例如 dsh 用 `bash`/`rg`
做 PATH 查找）由内嵌入口在应用沙箱里建同名符号链接，并把该目录放到 PATH
最前面；这样既满足签名规则，又不改变 CLI 的运行期查找方式。packer 会对
`cli[]`、`libs[]`、`trees[]` 以及基础 HAP 的 `libs/` 条目做检查，缺 `.` 时
直接报错。

运行期 CLI 路径由 `path.dirname(process.execPath)` 推导（Electron 自身就在
`libs/arm64-v8a/`），不要硬编码 `/data/storage/el1/bundle`。

## 产物

| CI 产物路径 | 用途 | 产生条件 |
|---|---|---|
| `app-out/<id>-<ver>-embedded-unsigned.hap` | 使用者在本地用自己账号申请的 debug 证书及包含目标设备 UDID、带 ACL 的调试 profile 签名 | 每次成功打包 |
| `app-out/<id>-<ver>.app` | CI 用 `APP_SIGN_MATERIAL_JSON` 中的开发者证书签名，供全新 PC 双击侧载安装 | 配置了签名材料且签名成功 |

没有签名材料时 CI 仍会产出未签名 HAP，但**不会**产出 `.app`：未签名 HAP 安装
必然失败，产出不可用的 `.app` 会误导用户。签名身份必须是设备信任的华为开发者
材料；自建 CA/自签名会在安装时报 `9568257 fail to verify pkcs7 file`。

## CI 接入

`bottle-build.yml` 在 Bottle 之后运行 `pack-app.sh`。脚本检查
`Resources/<formula>/app-package.json` 是否存在：不存在则跳过（非桌面或不需要
内嵌的 formula 不受影响）；存在则从已安装的 keg 取基础 HAP 与 CLI。有签名材料且
签名成功时，同一次运行会将未签名 HAP 和可侧载 `.app` 一起上传至
`app-<formula>-run<N>` workflow artifact。开发者签名 HAP 封装在 `.app` 的
`Contents/<bundle_underscores>/<module>-default.hap` 中（DevEco Studio installerMode 布局，安装器拒绝旧的点分目录布局）。随附的 `report.json` 包含 bundle、版本号、
两件产物的 SHA-256（`unsigned_sha256`、`app_sha256`）和 `.app` manifest。
`signed_sha256` 是 `.app` 内嵌 HAP 的 SHA-256，可用来校验解包后的内容。
打包步骤通过 `unsigned_hap` 和 `app` 输出两件产物的文件名。

## 发布与用户下载

`publish.sh` 在发布 bottle 的同时处理 `app-out/*.app`：

- 将 `.app` 按 `<formula>-<version>.app` 规范化文件名后直接上传到 AtomGit 主 release（`<formula>-v<version>-rN`），下载后可直接双击安装；
- GitHub 版本镜像 release（`<formula>-v<version>`）上传压缩包 `<formula>-<version>-app.tar.xz`（GitHub Release 拒绝 `.app` 扩展名），解压后双击同名 `.app`；
- 在 GitHub release 额外上传 `<formula>-<version>.app.json` 元数据（大小、SHA-256、bundle/version、`atomgit_url`/`github_url`/`github_file` 等），并更新 release notes；
- `.app` / 镜像上传失败只产生 warning，不影响已完成的 bottle 发布。

`desktop-downloads.yml` 定时读取这些 release 元数据，生成并部署静态下载页（`index.html` + `index.json` + `SHA256SUMS`）到 GitHub Pages；`desktop-app-backfill.yml`（手动触发）用于把历史未发布资产从现有 release 资产或 `app-<formula>-run*` workflow artifact 回填到两个 release。

## 签名材料（GitHub Secret）

仓库只配置一个 secret：`APP_SIGN_MATERIAL_JSON`。它是一个按 formula 名索引的
JSON 对象，每个 bundle 一份签名 profile：

```json
{
  "opencode-desktop": {
    "keystore_b64": "<.p12 的 base64>",
    "keystore_password": "<keystore 密码>",
    "key_alias": "<key alias>",
    "key_password": "<key 密码，缺省等于 keystore_password>",
    "cert_b64": "<app 证书 .cer 的 base64>",
    "profile_b64": "<已签名 provision profile .p7b 的 base64>",
    "sign_alg": "SHA256withECDSA"
  }
}
```

生成命令（在存放 DevEco 签名材料的机器上执行）：

```sh
python3 - <<'PY'
import base64, json, pathlib
entry = {
    "keystore_b64": base64.b64encode(pathlib.Path("app.p12").read_bytes()).decode(),
    "keystore_password": "…",
    "key_alias": "…",
    "cert_b64": base64.b64encode(pathlib.Path("app.cer").read_bytes()).decode(),
    "profile_b64": base64.b64encode(pathlib.Path("app.p7b").read_bytes()).decode(),
}
pathlib.Path("material.json").write_text(json.dumps({"opencode-desktop": entry}, indent=1))
PY
```

推荐对整个 `material.json` 先做 gzip 压缩，再做 Base64 编码，将结果写入 GitHub
仓库 secret `APP_SIGN_MATERIAL_JSON`。GitHub Actions 单个 secret 上限为 48 KB，
10 个应用的原始 JSON 实测约 105.5 KB，整体压缩编码后约 16.5 KB。
以下命令在本地生成编码值，并通过标准输入直接交给 GitHub CLI。

```sh
python3 -c 'import base64, gzip, sys; sys.stdout.buffer.write(base64.b64encode(gzip.compress(sys.stdin.buffer.read())))' \
  < material.json | gh secret set APP_SIGN_MATERIAL_JSON --repo social4hyq/homebrew-core
```

原有纯 JSON 值仍可使用。CI 在 runner 内存中解码和解析 secret，随后按 formula 名取条目。
供签名工具使用的材料文件由脚本在退出时删除。原始 JSON 和编码后的值均应按签名材料保管。

profile 的 `bundle-name` 必须与 spec 的 `bundle_id` 一致，否则签名能成功但设备
安装会拒绝。CI 对每个 formula 只使用 `APP_SIGN_MATERIAL_JSON` 中同名 key 的
条目；没有条目的 formula 走未签名路径。

签名在 runner 上由 OpenHarmony `developtools_hapsigner` 的 Java 版
`hap-sign-tool.jar` 完成（固定 commit，下载后校验 SHA-256）。SDK 里的原生
`hap-sign-tool` 链接 OHOS 系统库（`libsec_shared.z.so`、`memcpy_s` 等），
在 Linux 构建容器中无法启动；Java 版与原生版参数一致（`-signCode 1` 同样
为 HAP 内的 native 库写入代码签名）。`bottle-build.yml` 在打包步骤前用
`actions/setup-java` 准备 JRE。

## 本地打包

```sh
python3 -I .github/scripts/pack_app.py \
  --hap "$(brew --prefix opencode-desktop)/libexec/opencode-desktop-unsigned.hap" \
  --spec Resources/opencode-desktop/app-package.json \
  --out-dir dist \
  --sign-json sign.json
```

`sign.json` 支持两种模式：

```json
{"mode": "ohos-hap", "profile": "opencode-desktop-acl",
 "signer": "/path/to/hap-sign-tool"}
```

（使用本机 `ohos-hap` 已配置的签名 profile，含 vendor-debug）或

```json
{"mode": "material", "signer": "/path/to/hap-sign-tool",
 "keystore": "/path/to/app.p12", "keystore_password": "…",
 "key_alias": "…", "key_password": "…",
 "cert": "/path/to/app.cer", "profile": "/path/to/app.p7b"}
```

`--version-code` 只用于本地覆盖安装验证（需大于设备上已安装版本）；CI 使用
formula 自身的版本号。CI 的分步用法是 `--out-dir ...`（只暂存、不签名）+
`--wrap-only --hap <signed.hap>`（只封装 `.app`），签名在容器内由
`hap-sign-tool` 完成。

## 接入一个新桌面应用

1. 新建 `Resources/<formula>/app-package.json`：

   ```json
   {
     "schema_version": 1,
     "id": "OpenCode",
     "bundle_id": "com.social4hyq.opencode",
     "base_hap": "libexec/opencode-desktop-unsigned.hap",
     "module_overlay": {
       "formula": "opencode-desktop",
       "path": "share/opencode-desktop/module-acl.json"
     },
     "cli": [{"formula": "opencode", "path": "bin/opencode", "name": "opencode.bin"}],
     "libs": [{"formula": "pcre2", "path": "lib/libpcre2-8.so.0.16.1", "name": "libpcre2-8.so.0"}],
     "app_files": [{"source": "embedded/main.cjs", "target": "main.cjs"}]
   }
   ```

   `cli[].formula` 用 `brew --prefix` 定位（也允许不写 formula、给 spec 目录内
   的相对路径）；`libs[]` 同样按 formula 定位，`name` 是装进 HAP 后的文件名；
   `app_files[].target` 相对 HAP 的
   `resources/resfile/resources/app/`。`module_overlay` 可选：不写时直接用基础 HAP
   的 `module.json`（Developer ID 侧载 `.app` 的常规形态）；写了则指向 formula 在
   `pkgshare` 中生成的 `module-acl.json`，它带着 bundle/module/versionName 一致性
   校验，并由 packer 合并进最终 `module.json`（弱沙箱与 JIT 权限靠它）。注意 ACL
   权限（如 `READ_WRITE_USER_FILE`）只能由 `module_overlay` 提供，不能写进下面的
   `sideload_permissions` 让 Developer ID 包去申请。
   `sideload_permissions` 可选，为字符串数组。写为数组时 `pack-app.sh` 在签名前
   把基础 `module.json` 的 `requestPermissions` 过滤到该集合，并要求过滤后的
   集合与配置完全相等（`actual == allowed`，不相等直接报错退出）；不写该键时
   不过滤权限，直接按基础 HAP 权限签名。因此 `app-package.json` 里的基础 HAP
   权限集建议显式写出并在 `test` 中断言。
   上游 `package.json` 的 `main` 不是 `main.cjs` 时（例如已构建的第三方主进程
   包），在 spec 里写 `"main": "main.cjs"`：packer 会改写 HAP 内 app 的
   `package.json`，内嵌入口再 `require` 原来的主进程文件。

2. 编写 `embedded/main.cjs`：从 `path.dirname(process.execPath)` 找到内嵌 CLI，
   启动后端并把 UI 加载进 `BrowserWindow`；所有 HOME/XDG/TMPDIR 指向
   `app.getPath('userData')` 下的沙箱目录，不要读宿主机路径。

3. 把新文件加入 formula 的 `RESOURCE_FILES`（`check-hap-formulae.py` 会检查
   `Resources/<formula>/` 下的每个文件都被字面列出），并在 formula 的 `test` 中
   至少做 `node --check`。

4. 本机用 vendor-debug profile 跑通打包与覆盖安装，再等 CI 用真实开发者材料
   产出 `.app`。

## 当前状态

- `deepseek-harness-desktop`：已接入（node.bin 内嵌启动 dsh web；bash.bin /
  rg.bin 随包，入口在沙箱内建 `bash`/`rg` 别名并置于 PATH 最前；本机覆盖安装、
  启动与 UI 加载已验证）。
- `opencode-desktop`：已接入（`opencode serve` 内嵌启动，匿名 401 / 认证 200
  已在本机验证）。
- `magpie-desktop`：已接入（静态 `magpie serve` 内嵌启动，HOME/XDG/TMPDIR 全部
  指向应用沙箱；不依赖宿主 `magpie` 或 bun）。
- `zcode-desktop`：已接入（bun.bin 与 zcode 树随包，内嵌入口先用应用内生成的
  token 探测 `/api/server-info`，再加载 `zcode --web` 绑定的本地页面；
  HOME/XDG/TMPDIR 全部指向应用沙箱；本机覆盖安装、启动与 UI 加载已验证）。
- `obsidian-desktop`：本体自包含（首次运行导入本地 Obsidian 安装包，纯 JS
  解压）；只加 spec + ACL overlay，无需内嵌 CLI。
- `genoffice-desktop`：xlsx sidecar 与 CLI 已在构建期入包，运行期用 Electron
  自带 Node 执行；只加 spec + ACL overlay。
- `snow-shot-desktop`：Qt 应用，HAP 自带全部 Qt/OpenCV 库，权限已注入基础
  HAP；只加 spec，无 overlay。
- `orca-desktop`：已接入（node.bin 与 orca 树随包，内嵌入口解析
  `orca_server_ready` 记录后加载 web client 的配对链接；node-pty 与
  @parcel/watcher 原生模块由预加载重定向到 libs 下的签名副本；rg.bin 与
  pcre2 也随包，入口在沙箱内建 `rg` 别名并放在宿主 bin 之前；自 commit
  `02b96b23e0` 起不再强制传递 `--jitless`；HOME/XDG/TMPDIR/ORCA_USER_DATA
  全部指向应用沙箱；本机覆盖安装、启动与工作台加载已验证）。
- `t3-code-desktop`：已接入（node.bin 与 t3-code-cli 的 hoisted 部署树已在
  formula 构建期直接嵌入基础 HAP；内嵌入口以 `node.bin dist/bin.mjs serve`
  启动本地服务并加载配对链接；node-pty 与 ffi-rs 由预加载重定向到 libs 下的
  签名副本，运行期 `jitless`；HOME/XDG/T3CODE_HOME 全部指向应用沙箱；本机
  签名安装、启动与 UI 加载已验证）。
- `multica-desktop`：已接入（Go 桌面 bridge 与 multica CLI 随包，内嵌入口在
  沙箱内启动 bridge，并把上游读取的 `desktop-bridge.json` 重定向到沙箱副本；
  HOME/XDG/MULTICA_AGENT_TEMP_BASE 全部指向应用沙箱；不再需要宿主
  `brew services` 或宿主 CLI；本机签名安装、启动与 UI 加载已验证）。
- 双渠道一致性说明：
  - `pack_app.py` 在侧载 staging 阶段会自动将 `resources/base/media/app_icon.png`
    同步覆盖 `resources/base/media/icon.png`（与 `ohos-app/module-overlay.cjs`
    保持一致）。
  - 侧载 `.app` 与 `ohos-app` 本机 debug 证书共用同一 `bundleName`，证书不同
    无法互相覆盖安装（触发 `9568393`），切换渠道需先卸载；各 formula 已有的
    `versionCode` 偏移不可在同一上游版本回退，避免触发降级拒绝。
  - `magpie-desktop` 刻意保持最小权限纯沙箱侧载（不含 `ACCESS_USER_FULL_DISK`）；
    `vscodium-desktop` 与 `openidea-desktop` 当前侧载仅声明基础网络/通知权限，
    如需在侧载下开放全盘访问需同步更新对应 Developer ID `.p7b`、签名前的
    `module.json`（基础 manifest 或已验证 overlay）与 ArkTS 授权流程；不可只
    修改 `sideload_permissions`。
- 其余依赖 CLI/后端的桌面 formula 需要各自的 `app-package.json` 与内嵌入口；
  商业 CLI（如 claude-code）不能随包分发，仍走首次运行导入策略。

## 签名候选、设备验收和晋升

草稿 PR 的 bottle 构建仅保留 Actions 制品。桌面候选叫做 `candidate-app-<formula>-run<N>`，其中必须包含通过签名校验的外层 `.app`。Orca 和 RSCode 在常规 bottle 发布后也继续走候选晋升流程。定时补发不会读取候选制品。

1. 记录候选的 Actions artifact ID、源码提交、系统构建号、签名渠道、应用 `versionCode` 和外层 `.app` 的 SHA-256。在无 Harmonybrew 和 Harbor 的设备上验收，另行登记宿主工具链功能。
2. Orca 验证首次复制 Node、第二次冷启动、覆盖升级和实际运行路径。运行 WebAssembly、真实 Agent、PTY、文件观察、搜索和 Git。RSCode 验证私有 HNP 的 Bun、扩展宿主、语法 WASM、剪贴板和搜索，并记录权限请求结果。
3. 命中适用用例后，等候选源码和对应 bottle 入主分支。运行主分支的 `desktop-app-promote`，传入 formula、artifact ID 和实测 SHA-256。晋升复用原外层字节并核对 AtomGit 摘要。GitHub 镜像中的归档解出后，应得到同一个摘要。发布后核对下载目录的 URL、版本、摘要和实际下载的文件。
4. 如需撤回，保存出问题的发布标签、资产 ID 和摘要，移除两个发布端的目标安装包，以及 GitHub 上匹配的 `.app.json`。重新运行 `desktop-downloads`，检查公共索引和详情页已下线或恢复至前一份仍有效的制品。两个发布端操作分别记录，任何部分失败都继续核对再重试。
5. 重新发行旧代码时先分配更高的 HAP `versionCode` 与正确的 formula revision，重新验收签名候选。核对基础 HAP、ACL overlay、部署描述和最终侧载 HAP，并验证数据库及会话可以恢复。同渠道覆盖需维持签名身份。换渠道前先导出并验证备份，`ohos-device` 默认卸载保留数据，`--purge` 会清除数据；不可导出的凭据需重新登录。
