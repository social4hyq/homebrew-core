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

| 产物 | 用途 | 产生条件 |
|---|---|---|
| `<id>-<ver>-embedded-unsigned.hap` | 供检查/再签名 | 总是 |
| `<id>-<ver>-signed.hap` | 直接 `hdc install`，或分发给用户 | 配置了签名材料 |
| `<id>-<ver>.app` | 双击侧载安装（`manifest.json` + `Contents/<bundle>/<bundle>-signed.hap`） | 配置了签名材料 |

没有签名材料时 CI 仍会产出未签名 HAP，但**不会**产出 `.app`：未签名 HAP 安装
必然失败，产出不可用的 `.app` 会误导用户。签名身份必须是设备信任的华为开发者
材料；自建 CA/自签名会在安装时报 `9568257 fail to verify pkcs7 file`。

## CI 接入

`bottle-build.yml` 在 Bottle 之后运行 `pack-app.sh`。脚本检查
`Resources/<formula>/app-package.json` 是否存在：不存在则跳过（非桌面或不需要
内嵌的 formula 不受影响）；存在则从已安装的 keg 取基础 HAP 与 CLI，产出上述文件
并作为 `app-<formula>-run<N>` workflow artifact 上传。

`app-out/report.json` 记录 bundle、版本号、各产物 SHA-256 和 `.app` manifest，
便于核对。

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

把 `material.json` 的完整内容写入 GitHub 仓库 secret `APP_SIGN_MATERIAL_JSON`
（Settings → Secrets and variables → Actions）。签名材料只存在于 secret 和
runner 的临时目录，脚本在退出时删除；不得提交到仓库或放进 bottle。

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
     "bundle_id": "com.social4hyq.opencodedesktop",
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
   `resources/resfile/resources/app/`。`module_overlay` 必须指向 formula 在
   `pkgshare` 中生成的 `module-acl.json`：它带着 bundle/version 校验，并由
   packer 合并进最终 `module.json`（弱沙箱与 JIT 权限就靠它）。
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
  pcre2 也随包，入口在沙箱内建 `rg` 别名并放在宿主 bin 之前；运行期
  `jitless`；HOME/XDG/TMPDIR/ORCA_USER_DATA 全部指向应用沙箱；本机覆盖安装、
  启动与工作台加载已验证）。
- `t3-code-desktop`：已接入（node.bin 与 t3-code-cli 的 hoisted 部署树随包，
  内嵌入口以 `node.bin dist/bin.mjs serve` 启动本地服务并加载配对链接；
  node-pty 与 ffi-rs 由预加载重定向到 libs 下的签名副本，运行期 `jitless`；
  HOME/XDG/T3CODE_HOME 全部指向应用沙箱；本机签名安装、启动与 UI 加载已验证）。
- `multica-desktop`：已接入（Go 桌面 bridge 与 multica CLI 随包，内嵌入口在
  沙箱内启动 bridge，并把上游读取的 `desktop-bridge.json` 重定向到沙箱副本；
  HOME/XDG/MULTICA_AGENT_TEMP_BASE 全部指向应用沙箱；不再需要宿主
  `brew services` 或宿主 CLI；本机签名安装、启动与 UI 加载已验证）。
- 其余依赖 CLI/后端的桌面 formula 需要各自的 `app-package.json` 与内嵌入口；
  商业 CLI（如 claude-code）不能随包分发，仍走首次运行导入策略。
