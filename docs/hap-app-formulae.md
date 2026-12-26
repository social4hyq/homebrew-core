# HAP 桌面应用 formula 规范

本 tap 以 HAP 形态交付的桌面应用（`*-desktop`）遵循以下约定。架构和验收合同见 [ohos-app-refactor-plan.md](ohos-app-refactor-plan.md)，本文是日常维护规范。

标准分两层：

- **通用层**（所有 HAP 桌面应用）：版本模型、descriptor、`test do`、CI 接线
- **壳实现层**（按 UI 工具各一套骨架）：Electron 壳、ArkTS 原生、Rust/gpui、Qt

## 交付模型

`brew install <name>-desktop` **只交付文件**：一个未签名 HAP、一份 `app.json` descriptor、ACL 版本清单。它不访问设备、不登录、不弹安装器、不启动服务、不改宿主配置。部署是显式动作：

```
ohos-app install <name>-desktop
```

没有 `post_install` 自动装机、没有 pending 队列、没有自动登录、没有后台补装进程。安装失败返回非零，由调用方决定如何处理。

## 三个公开命令

| 命令 | 职责 |
|---|---|
| `ohos-app` | 编排：发现 descriptor，驱动签名与设备部署 |
| `ohos-hap` | 签名 / 验证 / inspect HAP |
| `ohos-device` | 设备操作（hdc / sideload）、安装状态与生命周期 |

上游 CLI（如 `codex`、`opencode`、`claude-code`）是独立 formula，不属于这三个命令，也不被它们占用或包装。需要个性化的 app 通过 descriptor 声明 Node 插件，由 `ohos-app install` 运行后再签名与部署。

```
ohos-app list [--json]
ohos-app info <id> [--json]
ohos-app state [<id>] [--device SEL] [--json]
ohos-app sync [<id>...] [--device SEL] [--dry-run] [--json]
ohos-app install <id> [--device SEL] [--variant NAME] [--signing-profile NAME]
               [--method hdc|sideload|auto] [--start] [--ensure-acl] [--json] [--human] [--no-prompt]
ohos-app doctor [<id>] [--device SEL] [--json] [--human]
ohos-app uninstall <id> [--device SEL] [--purge]
ohos-app start|stop|status <id> [--device SEL] [--json]
ohos-app logs <id> [--device SEL]
```

descriptor 从 `$HOMEBREW_PREFIX/opt/*/share/*/ohos/app.json` 发现，没有中央注册表。`uninstall` 默认保留设备数据，`--purge` 只清设备沙箱数据。

桌面 formula 经 `brew upgrade` 更新后，运行 `ohos-app sync` 即可部署需要更新的 HAP，可先用 `ohos-app sync --dry-run` 查看计划。设备版本低于交付 HAP 时，更新原因为 `version_changed`；设备版本高于交付 HAP 时状态为 `device_newer`，不计入待更新，`sync` 会跳过并提示先升级本机 formula，避免降级安装被 `bm install` 拒绝。两项版本都相同、但交付 HAP 的 SHA-256 与上次部署记录不同时，更新原因为 `artifact_changed`，包括只递增 formula `revision` 就交付了新 HAP 的情况。

部署账本位于 `$XDG_CONFIG_HOME/ohos-app/deployed.json`，未设置 `XDG_CONFIG_HOME` 时使用 `~/.config/ohos-app/deployed.json`。JSON 以完整 formula ID 为键，安装成功后记录 descriptor 的 `artifact_sha256`、HAP 的 `bundle_id`、`version_name`、`version_code`、所选 `variant` 和 ISO 8601 时间戳 `installed_at`。卸载成功后删除对应条目。账本记录每个 formula 最近一次由 `ohos-app` 确认的部署，供同一配置目录下的命令使用。旧安装没有记录时只按版本比较，`state` 和 `sync --json` 的 `artifact_matched` 为 `null`。

## 首次安装与自助诊断

`ohos-app install <id>` 在签名、装配和部署之前会先做一次环境预检，并在失败时给出可执行的处理步骤：

- **人类可读输出**：交互式终端默认打印检查清单与修复步骤；`--json`（或管道/非 TTY）保持结构化输出；`--human` 可强制开启清单输出。
- **设备诊断**：`ohos-device diagnose --json` 区分 hdc 不存在、本机调试服务未监听、`hdc tconn` 连接失败、设备未授权、多设备、设备离线等情况。开发者模式/USB 调试/无线调试、设备授权弹窗、企业 MDM 调试权限等需要人工操作的步骤会给出明确指引，不会自动绕过。
- **签名预检**：`ohos-hap doctor --profile <name> --check-auth` 检查 profile 是否存在且完整（external-material 材料/密码引用或 vendor-debug 生成材料）、华为开发者账号登录状态，以及默认 variant 的 ACL 覆盖情况。profile 缺失且已登录时，安装会自动生成；未登录时提示执行 `ohos-hap auth login`，交互式终端可确认后直接登录并重试。
- **ACL 自动刷新**：带 `module_overlay` 的 variant 默认自动检查并刷新 ACL 签名 profile，不再依赖用户记住 `--ensure-acl`（该参数保留兼容）；external-material profile 缺少 ACL 时不会尝试替换材料，而是提示更新 p7b。
- **安装失败映射**：`bm install` 的 ACL 授权失败（如 9568289）、签名不匹配、版本降级、存储空间不足、纯净模式/企业安装策略拦截等会映射为对应的错误码与修复建议。
- **沙箱 XDG 路径**：HiShell 导出的沙箱内 `XDG_CONFIG_HOME`/`XDG_DATA_HOME` 等会被忽略，签名 profile、部署账本与个性化配置统一回退到 `$HOME/.config` 等宿主目录。

`ohos-app doctor [<id>] --json` 返回 `ready`、`checks[]`（含 `status`/`code`/`fix`）、工具与配置路径、设备诊断结果和签名 profile/登录状态，供 brewui 或自动化消费。等待页也会提示运行 `ohos-app doctor <id>` 查看环境问题。

### 企业/离线环境

- **外置签名材料**：不依赖华为开发者账号登录时，用 `ohos-hap profile add <名称> --keystore <p12> --cert <cer> --p7b <p7b> --alias <alias> --store-password-ref env:<变量名>` 配置 external-material profile；密码只保存 `env:` 或 `file:` 引用。`ohos-hap doctor --profile <名称>` 会检查材料文件与密码引用是否完整。p7b 的 `acls.allowed-acls` 必须覆盖 HAP 所需 ACL（如 `ohos.permission.CUSTOM_SANDBOX`、`ohos.permission.READ_WRITE_USER_FILE`），`ohos-app install` 会明确报告缺失的 ACL 而不会覆盖外置材料。
- **MDM / 企业设备**：设备未开启 USB 调试、未授权调试弹窗或被企业策略禁用调试时，`ohos-device diagnose --json` 会区分「未发现本机调试服务」「连接失败」「设备未授权」并提示需要管理员开通权限，不尝试绕过。安装阶段遇到纯净模式或企业安装策略拦截时返回 `ERR_INSTALL_POLICY` 并提示检查系统设置或联系 IT。
- **报障信息**：`ohos-app doctor <id> --json` 只输出检查结果、绝对路径、profile 名称/类型与错误修复步骤，不输出密码、token 或 p7b 内容，可作为脱敏后的环境诊断信息交给管理员。

## 版本模型

**formula 的 `version` 始终是上游应用的版本。**

- 稳定 `url` 指向**上游应用**（源码 tarball 或官方发布包），不指向 Electron zip。`version` 从 url 推导，`brew bump-formula-pr` 改 url 和 sha256 就完成升级。
- Electron 运行时是构建输入，不是版本来源：放在 `resource "electron-ohos"` 里，升级时只给 `revision` 加 1。
- HAP 的 `versionName` 写 `version`；descriptor 的 `version_name` / `version_code` / `bundle_id` 从**构建出的 HAP** 的 `module.json` 读取，不手写。
- `install` 里校验 HAP 的 `versionName` 等于 `version`，不等就 `odie`。

闭源导入型（用户首次启动时自行下载官方包）的 formula 同样把 `url` 指向官方包。官方包不进 bottle，只在 CI 出 bottle 时下载一次。

### 版本钉子

`Resources/<name>/` 下**不得不**携带版本号的文件，登记进 formula 的 `VERSION_PINS`：

```ruby
VERSION_PINS = %w[
  Resources/<name>/app/package.json
].freeze
```

- `check-desktop-standards.py` 对账：列出的文件里每个 `version` 都等于 formula 的 `version`
- `autobump.sh` 在 bump 后把这些文件的 `version` 改成新版本，amend 进同一个提交

能用 `install` 时写入代替的，不要登记。例如壳自己的 `package.json`：

```ruby
package = JSON.parse((res/"app/package.json").read)
(app/"package.json").write JSON.generate(package.merge("version" => version.to_s))
```

源文件里的该字段写 `0.0.0` 占位。壳自有的版本号（与上游无关）不登记，保留原值。

### versionCode

`version_code` 必须随 `version` 单调递增，且不超过有符号 32 位上限 `2^31 - 1`。OHOS 按 versionCode 判升级：给已发布的应用换算法后数值若变小，设备会拒绝降级安装，PR 说明里必须写明处置方式（先 `ohos-app uninstall` 再装）。

统一算法是十进制拼接：

```ruby
major, minor, patch = version.to_s.split(".").map(&:to_i)
version_code = format("%<major>02d%<minor>04d%<patch>05d",
                      major: major, minor: minor, patch: patch).to_i / 100
```

除以 100 的原因：HAP 的 `versionCode` 上限是 `2^31 - 1`，五位数 `patch` 的进位可能越界，牺牲末两位精度换取全部现有版本号可容纳（要求 `minor < 10000`、`patch < 100000`）。全部存量 formula 已按此算法写入；位拼接与写死 1 的历史形态已清除。不要写死 `version_code`。

### 配对 CLI

桌面 formula 依赖本 tap 的 CLI、且两者的稳定 `url` 相同时，autobump 等 CLI 的 formula 到达同一版本后才开桌面的 bump PR。`install` 里同时校验两者版本一致。

两个 formula 来自不同上游仓库时版本不需要相等（如 `herdr-app-desktop` 与 `herdr-core`），不适用该规则。

## 目录

| 目录 | 放什么 |
|---|---|
| `Formula/<x>/<name>-desktop.rb` | formula，单文件自包含，不写 tap 级共享 Ruby |
| `Patches/<name>-desktop/` | 只放对上游源码或第三方 resource 打的 `*.patch` |
| `Resources/<name>-desktop/` | tap 自写的非补丁文件：`app/`（壳源码）、`assets/`（图标）、`personalize/`、`tests/` |
| `Resources/_shared/<group>/` | 多个 formula 共用的逐字节相同的文件 |

不要把非补丁文件放进 `Patches/`。`remove-unused-patches` 逐文件判断引用，拼出来的路径（循环取文件、整目录拷贝）会被误判为未使用而删除。

### `Resources/` 的布局

- 个人化插件放 `personalize/prepare.cjs`，descriptor 里写 `"plugin" => "personalize/prepare.cjs"`。
- 测试放 `tests/`，命名 `*.test.cjs`，`test do` 里用 `node --test` 跑。
- 只在 formula 里用 Ruby 写装配逻辑。不要把壳的装配放进 `Resources/` 下的 `stage-*.sh` / `stage.py`：`check-desktop-standards.py` 只能比对 formula 里的标准段落，脚本里的改不到。`build.sh` 这类被 formula 调用的构建脚本里也不要写死 `libelectron_<n>.tar.gz`，Electron 升级流水线只改 formula 文件。

## `remove-unused-patches` 对 `Resources/` 的判定

按目录整体保留，不逐文件判断：

- `Resources/<name>/`：`Formula/*/<name>.rb` 存在，且 formula 里出现字面串 `"Resources/<name>"`。
- `Resources/_shared/<group>/`：至少一个 formula 里出现字面串 `"Resources/_shared/<group>"`。
- 其余视为孤儿，周任务会开 PR 删除。

所以 formula 里必须有这样的字面写法（例如 `RESOURCE_FILES` 清单里的路径，或 `tap_root/"Resources/<name>"`），不能只靠运行时拼接出目录名。只在一个文件的注释里提到某个 `_shared` 路径不算引用。

## CI 触发

`pr-validate` 和 `publish-on-merge` 在 `Formula/**`、`Patches/**`、`Resources/**` 变化时触发。`detect-changes.sh` 把 `Patches/<name>/`、`Resources/<name>/` 的变化映射到 formula `<name>`，把 `Resources/_shared/<group>/` 的变化映射到所有引用它的 formula，这些 formula 一律重建。

只改 `Patches/` 或 `Resources/`、不动上游版本时，同样要给 formula 的 `revision` 加 1。

## autobump

`autobump.yml` 每天跑 `brew livecheck`，对 `ALLOWLIST` 里的 formula 开 bump PR。加入 `ALLOWLIST` 前先确认 `brew bump-formula-pr --dry-run` 能干净地改出 url/sha256。

- bump PR 的分支名是 `bump-<formula>-<version>`，`automerge-autobump.yml` 只自动合并它自己更窄的 `ALLOWLIST` 里的 formula。HAP 桌面应用一律人工合并。
- 改 `.github/scripts/autobump.sh` 本身不触发 `pr-validate`（不在路径过滤里），改动要靠本机验证。

## Electron 壳 formula 骨架

底本是 `Formula/m/multica-desktop.rb`：它有源码构建、`Resources/`、补丁和放进 `libs/arm64-v8a` 的内嵌 CLI（无 personalizer 和宿主 bridge；需要 personalizer/bridge 的形态参考其它桌面 formula）。段落顺序固定：

1. 头部：`desc / homepage / url / sha256 / license / revision / livecheck / bottle`
2. `depends_on`：带 `:build`/`:test` 标签的依赖在前、无标签运行时依赖在后，各组内按完整字符串字母序排列。`ohos-hap-clt => :build`、上游 CLI 的 `:build` 依赖、`ohos-sdk-toolchains` 以及构建/测试实际调用的工具（如 `unzip`/`node` 标 `[:build, :test]`）；只有运行期真的调用 brew `node` 时才写无标签 `depends_on "node"`。不声明从不调用的 `zip`
3. `resource "electron-ohos"`：所有 formula 用同一个版本 pin
4. `resource "command-line-tools"`：url 和 sha256 与 `Formula/o/ohos-hap-clt.rb` 一致
5. `patch` 块：遍历 `Patches/<name>-desktop/ohos/*.patch` 动态挂载
6. `RESOURCE_FILES = %w[...]`：字面列出用到的每个文件
7. `VERSION_PINS = %w[...]`：仅在需要时
8. `install`：解包 Electron 与 CLT → 壳文件与品牌（bundleName、vendor、图标、`*/element/string.json`）→ 写入 `versionName` 与 `versionCode` → 去签名配置、`extractNativeLibs`、收窄权限 → `windowStageClose` 拦截 → `ohpm install` + `hvigor assembleHap` → `libexec` 放未签名 HAP、`pkgshare/module-acl.json` 放 ACL 版本 → 渲染等待页 → 写 descriptor
9. `test do`：校验 descriptor、HAP 内容、壳源码语法与 node 测试；不访问设备

### Electron 解包

```ruby
resource("electron-ohos").fetch
system "unzip", "-o", resource("electron-ohos").cached_download, "-d", buildpath
system "tar", "-xzf", buildpath/"libelectron_144.tar.gz", "-C", buildpath
shell = buildpath/"libelectron/ohos_hap"
```

内层包名里的数字是 Chromium 版本，随 Electron 大版本变。`electron-bump.yml` 每周查上游 release，对新版本给每个引用它的 formula 各开一个 PR（分支名 `electron-<asset>/<formula>`，人工合并）。

### CLT 准备

```ruby
clt = buildpath/"command-line-tools"
hap_clt = formula_opt_bin("ohos-hap-clt")/"ohos-hap-clt"
archive = resource("command-line-tools")
archive.fetch
system hap_clt.to_s, "stage", clt.to_s, archive.cached_download.to_s

clang_lib = (clt/"sdk/default/openharmony/native/llvm/lib").glob("clang/*/lib/aarch64-linux-ohos").first
odie "staged CLT missing clang runtime" if clang_lib.nil?
ENV["DEVECO_SDK_HOME"] = (clt/"sdk").to_s
ENV["HOS_SDK_HOME"] = (clt/"sdk").to_s
ENV["LD_LIBRARY_PATH"] = "#{clt}/lib:#{clang_lib}"
ENV.delete("NODE_OPTIONS")
soft_cap, hard_cap = Process.getrlimit(Process::RLIMIT_NOFILE)
Process.setrlimit(Process::RLIMIT_NOFILE, [soft_cap, 65_536].min, 65_536) if hard_cap > 65_536

cd shell do
  system "node", clt/"ohpm/bin/pm-cli.js", "install"
  system hap_clt.to_s, "hvigor", clt.to_s, "assembleHap",
         "--mode", "module", "-p", "product=default", "--no-daemon"
end
```

源码根是 ES module 时（multica、deepseek-harness、opencode、zcode），在 `install` 的这段之前把 CLT 子树钉回 CommonJS，否则 Node 把 `hvigorw.js` 当 ESM：

```ruby
(clt/"package.json").write JSON.generate("type" => "commonjs")
```

### descriptor（`app.json`）

```ruby
hap_module = Utils.safe_popen_read("unzip", "-p", hap, "module.json")
module_json = JSON.parse(hap_module)
app_manifest = module_json.fetch("app")
odie "<name>-desktop: HAP versionName does not match formula" if app_manifest.fetch("versionName") != version.to_s
descriptor = {
  "schema_version"  => 1,
  "id"              => "social4hyq/core/<name>-desktop",
  "artifact"        => {
    "format"       => "hap",
    "path"         => "../../../libexec/<name>-desktop-unsigned.hap",
    "sha256"       => Digest::SHA256.file(hap).hexdigest,
    "api"          => 12,
    "abis"         => ["arm64-v8a"],
    "bundle_id"    => app_manifest.fetch("bundleName"),
    "version_name" => app_manifest.fetch("versionName"),
    "version_code" => app_manifest.fetch("versionCode"),
  },
  "launch"          => { "module" => "electron", "ability" => "EntryAbility" },
  "variants"        => {
    "default"     => "acl",
    "definitions" => {
      "basic" => {},
      "acl"   => { "module_overlay" => "module-acl.json",
                   "sha256"         => Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest },
    },
  },
}
(pkgshare/"ohos/app.json").write JSON.pretty_generate(descriptor) + "\n"
```

- `definitions` 里 `basic` 和 `acl` 都要列，`default` 选其一。
- `signing_profile` 可选，指定该 app 默认使用的 `ohos-hap` 逻辑 profile；CLI 的 `--signing-profile` 优先级更高。
- `personalization` 是可选的 keg 内 Node 插件路径。`ohos-app install` 为本次安装创建私有 staging，先运行 personalizer，再走统一签名与设备部署。

ACL 版清单在基础 `module.json` 上追加 ACL 权限得到：

```ruby
requested = module_json.fetch("module").fetch("requestPermissions")
%w[ohos.permission.CUSTOM_SANDBOX ohos.permission.READ_WRITE_USER_FILE].each do |name|
  requested << { "name" => name } unless requested.any? { |permission| permission["name"] == name }
end
(pkgshare/"module-acl.json").write JSON.generate(module_json)
```

#### 签名 profile 必须覆盖 ACL 权限

安装器按签名 profile（p7b）里 `acls.allowed-acls` 授予 ACL 级权限；profile 没有的 ACL 权限会被直接拒绝（`grant request permissions failed`）。所以 **`ohos-hap profile refresh` 要对着装配后（含 ACL 权限）的 HAP 跑，而不是 unsigned HAP**——refresh 会把 `--hap` 的 requestPermissions 同步进签名工程的 `module.json5`，再由 vendor CLI 生成 p7b：

```sh
# 错误：unsigned HAP 只有基础权限，生成的 profile 装不了 acl 变体
ohos-hap profile refresh <name> --hap …-unsigned.hap …

# 正确：先装配出含 ACL 权限的 HAP（或临时手工做一份 ACL module.json），再 refresh
ohos-hap profile refresh <name> --hap <assembled-with-acl>.hap …
```

装配前的 HAP 从哪里来：跑一次 `ohos-app install` 时它会在 staging 里装配并签名——staging 是临时的；本地复核可以用 `OHOS_APP_HAP_BIN` 指向一个先拷贝 `input_hap` 再 exec 真 `ohos-hap` 的包装脚本，把装配产物留下来。

两条配套事实，排障时先核对：

- **`hdc shell bm install` 被拒绝时退出码仍是 0**，失败只体现在输出（`error: install failed due to grant request permissions failed.`）。ohos-device 以输出判定结果；绕过 ohos-device 直接 `bm install` 时不要信退出码。
- 安装被拒后旧 bundle 仍在，`bm dump` 查旧包的包名与 versionCode 都能对上——「安装成功」的报告必须来自 ohos-device 的安装器输出判定，不能只看 bundle 是否可查。

### `test do`

必须包含：

```ruby
descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
assert_equal 1, descriptor["schema_version"]
assert_equal "social4hyq/core/<name>-desktop", descriptor["id"]
hap = libexec/"<name>-desktop-unsigned.hap"
assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
profile = JSON.parse(shell_output("unzip -p #{hap} module.json"))
assert_equal version.to_s, profile.dig("app", "versionName")
assert_equal profile.dig("app", "versionName"), descriptor.dig("artifact", "version_name")
assert_equal profile.dig("app", "versionCode"), descriptor.dig("artifact", "version_code")
system "unzip", "-tq", hap
```

再按 app 补充：bundleName、权限集合、壳 `package.json` 的 `version`、ACL 清单与基础清单只差 `requestPermissions`。`test do` 不访问设备。

脚本用 `cp` + `chmod 0755`，不用 `Pathname#install`（CI 里 tap 只读）。

## 共享的等待页（`waiting.html`）

Electron 壳启动时先显示的等待页，由一份模板加每个 app 的文案在构建时生成：

- `Resources/_shared/waiting-page/waiting.html.in`：模板，占位符 `{{name}}`、`{{command}}`、`{{subtitle}}`、`{{accent}}`、`{{wash}}`、`{{washDark}}`。
- `Resources/_shared/waiting-page/render-waiting.cjs`：渲染器（node）。严格：占位符缺值、值没被用到、值里带 `< > & ' " \` 或换行或 `{{`、占位符格式不对，都是错误。
- `Resources/<app>/app/waiting.json`：每个 app 的文案（名字、命令、副标题、三个颜色）。
- formula 在 `install` 里调用渲染器，输出到 HAP 的 `app/waiting.html`，并把渲染器、模板和 `waiting.json` 列进 `RESOURCE_FILES`。

文案改动直接体现在 `waiting.json` 的 diff 里，由 code review 把关；不锁定渲染结果的哈希。

## CI 检查

`pr-validate` 的 `hap-checks` job 不依赖 `detect`，在构建之前几秒内跑完，失败时不进入构建：

- `.github/scripts/check-hap-formulae.py`：有 `Resources/<name>/` 的 formula 必须有字面 `RESOURCE_FILES`，清单与目录文件逐项一致、路径都存在，并有 `odie "missing tap resource"` 检查；所有 `resource "electron-ohos"` 的版本（url 与 sha256）一致；从 tap 取文件不能用 `.install`（只能 `cp`）。
- `.github/scripts/check-desktop-standards.py`：稳定 `url` 不是 Electron zip；`resource "command-line-tools"` 与 `ohos-hap-clt` 一致；`VERSION_PINS` 列出的文件携带 formula 的版本。在 `hap-checks` 中以 `--strict` 运行，0 findings 才会通过。
- `.github/scripts/test-detect-changes.sh`：变更检测的单元测试。
- `.github/scripts/test-waiting-page.sh`：渲染每个用到共享等待页的 app，并检查渲染器严格性。

本机运行：`python3 .github/scripts/check-hap-formulae.py`、`python3 .github/scripts/check-desktop-standards.py`、`.github/scripts/test-detect-changes.sh`、`.github/scripts/test-waiting-page.sh`（需要 bash、node）。

源码构建与 bottle 发布在 CI 容器内进行；本机 `--build-from-source` / `--build-bottle` 被禁用，只能跑 `brew readall` / `style` / `audit`。

## 标识命名与历史例外

新 app 使用：bundle ID `com.social4hyq.<name>`，formula 名 `<name>-desktop`。bundle ID 保持不变（改它会导致已装应用丢沙箱数据）。已发布的 app 沿用既有 bundle ID，见各 formula 的 descriptor。
