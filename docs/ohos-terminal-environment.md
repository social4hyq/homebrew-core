# 鸿蒙 PC 终端子进程环境

应用、包内运行时和用户终端有不同的目录需求。应用私有状态请使用应用自己创建的目录。用户明确授权工作区后，终端可使用该工作区和可用的宿主 HOME。无授权时，使用应用私有 HOME 和系统 shell。

| 项 | 子进程边界行为 |
| --- | --- |
| `HOME` | 使用可访问的绝对宿主路径，访问失败则使用应用私有目录。 |
| `TMPDIR`、`XDG_RUNTIME_DIR` | 丢弃相对路径、父应用沙箱别名和宿主 HOME 下的运行时路径。套接字使用本应用的私有可写目录。 |
| `XDG_CONFIG_HOME` | 保留可用的绝对宿主配置路径；丢弃父应用本地别名时，终端按 XDG 默认规则查找配置。 |
| `LD_LIBRARY_PATH` | 宿主工具不得继承父 HAP 库目录；包内 sidecar 可使用自己的配套库。 |
| `PATH` | 保留系统 shell 和系统路径，按需探测存在的 Harmonybrew 工具目录。 |

引擎从签名包的确定路径解析。需要复制到可执行数据目录时，先比对内容，再原子替换旧副本。工作区工具如 `git`、`rg`、`cargo` 和 `python3` 可以按功能探测。应用自行使用的 Node、Bun 和 Herdr core 应从签名包或明确选定的托管服务解析。

`Resources/_shared/spawn-env/v1/` 是构建期引用。应用打包时复制所用文件，安装后从自己的包加载。原生终端（Ghostty C 与 Warp Rust）通过 `test_native.py` 编译本地实现并跑同一套 `test-vectors.json`，Herdr core 在 `0010-ohos-spawn-environment.patch` 中应用相同规则；额外在实际 PTY 进程核对 shell、目录、工具解析和动态链接。需要新增规则时发布新版本目录并逐应用迁移。

设备记录应区分系统版本、侧载或调试渠道、权限、工作区、可选宿主工具和实际命令结果。环境调整只能解决路径及配置发现问题。ELF/ABI、签名、系统调用、JIT 和动态链接能力须分别验收。

所有原先使用 `.to_i / 100` 的 formula 已改用保留完整 `patch` 与 `revision` 槽位的单调递增 `versionCode` 编码（少数 CalVer/长分支版本按 formula 范围使用等价槽位），CI 会拒绝旧的 `.to_i / 100` 截断表达式并检查同上游版本不降号。应用发布和撤回时仍需从实际 HAP 与线上 sidecar 核对最终编号。
