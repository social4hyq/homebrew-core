# 鸿蒙 PC 服务迁移与 Herdr 模式切换

Harbor 与 `ohos-systemd` 是可选的宿主服务管理组件。侧载 Herdr 默认运行内置 core。调试签名 HAP 可通过 `ohos-app install herdr-app-desktop --variant acl-harbor` 显式选择托管模式。后续 `install` 和 `sync` 继承部署记录中的 variant。切回独立模式使用 `--variant default` 并重新部署。

## 停机前的记录

- 记下系统版本、设备标识、应用签名渠道、已部署 variant、core 版本、应用数据目录以及两个服务的运行与启用状态。此阶段可用平常的查询命令，记录其可能启动管理器。
- 备份各服务的 unit、drop-in、原始启用链接和应用数据。保存 `$XDG_CONFIG_HOME/environment.d`（默认 `~/.config/environment.d`），以及实际存在的 `/usr/lib/environment.d`、`/run/environment.d` 和 `/etc/environment.d`。这些环境片段由 `ohos-systemd` CLI 读取。备份托管态的 core 状态、Herdr 配置、bridge 状态和待导入目录，按原权限保存凭据。
- 给活跃终端留出退出时间。若必须终止仍有任务的 holder，由操作者先保存任务并确认结束终端；核验停止后再复制一致的备份。

## 停机与无副作用核验

1. 关闭 Herdr 界面和宿主应用自启。暂停 Harbor 的自动接管、保活与自启，禁用 `herdr-app-desktop` 和 `herdr-core` 两个实际注册的 unit。记载每一步完成状态。
2. 在当前管理器还活跃时停止 bridge，再停止 core。普通 core 服务停止可能留下 holder。确需结束该会话时，在停机前用明确指向该 core socket 的 `hc server stop` 正常关闭终端。随后关闭 Harbor 窗口和后台组件。
3. 直接用进程表检查原 core、holder、bridge 和管理器 PID 的退出。比对先前记录的命令行、启动时间和子进程，避免 PID 复用。用 `ss -lnt` 或本机等效工具查看之前记录的 bridge 端口，用 `ss -lx` 查看原 core Unix socket 是否仍被监听。文件存在可能只是残留，必须同时核对进程和监听状态。间隔一次重新核验，覆盖原保活周期。
4. 这一步避免打开 Harbor，避免使用 `systemctl status`、`systemctl list-units` 或其他经 `ensure_daemon()` 查询的子命令。它们可能重新拉起 daemon。退出与监听证据缺失时保留当前部署和备份。

## 切换与恢复

- 切入托管前，完全退出内置应用及其 core/holder。部署 `acl-harbor`，按需启动目标 core 和 bridge。首次启动可写出内置会话快照；有待导入目录时，先备份托管态，再重启托管 core 完成导入并核对会话。保留快照直到验收结束。
- Bridge 不可达、认证失败、待导入、升级或重启中的连接失败，都按托管模式诊断。检查 bridge 配置、认证、服务日志及版本，并重试连接。只有前一节的进程和监听核验可以确认停机。
- 切回时，完成两服务停机和备份后，用 `ohos-app install herdr-app-desktop --variant default` 覆盖部署。首次启动把独立会话放在应用私有的 `standalone-after-harbor` 树中，托管会话继续保存在宿主目录。验收时确认启动了内置 core、独立会话可创建且重启后可恢复。
- 中断后以部署 variant、剩余监听、进程和备份清单为准继续。恢复旧托管状态时先完全停止当前独立实例，再恢复之前的 unit、drop-in、环境和备份，重部署托管 variant，按记录逐个恢复启用状态。先启动 core，再启动 bridge。检查会话和无重复的进程后，恢复所需的自动接管配置。

## PTY 换窗尺寸验收

在目标系统分别记录一次内核原生 `TIOCSWINSZ` 通知、重复相同尺寸、无效 FD，以及前台切换到新进程组后的通知。此次本机鸿蒙 CLI 探针观察到原生通知，重复尺寸和无效 FD 无额外通知，切换后只有新的前台进程组收到通知。托管版先用新 `herdr-core` 验证，独立版随后用嵌入该 core 的最终签名 `.app` 复验。
