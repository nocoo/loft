# 03 · 双模式服务托管、安全关闭协议与配置体系

> 状态：`v0.1-reviewed`（2026-12-17，已完成 3 轮 Review 终审收敛）

---

## 1. 服务管理核心心智：双模式托管（Mode A + Mode B）

针对不同生命周期的本地服务，Loft 原生支持两种托管模式，共用同一份 `services.json` 清册与统一交互入口（`Start` / `Stop` / `Restart` / `Logs`），并支持带状态快照与补偿恢复的双向互转：

| 维度 | Mode A：`loft`（Loft 轻量托管） | Mode B：`launchd`（macOS LaunchAgent 托管） |
| --- | --- | --- |
| **典型适用对象** | **半常驻开发/工具服务**（如 `raven`：经常要用，但不值得写进系统开机自启，以前只能手工去终端开 Tab 跑 `bun run start`） | **系统级常驻/定时服务**（如 `twin-bridge`、`teams-cli`、`eagle-agent`、`pew-sync`） |
| **进程托管方** | 由 `LoftApp`（或离线 `loft` CLI 脱钩会话）创建独立进程组拉起 | 由 macOS `launchd` 托管，在用户 LaunchAgents 目录（或测试注入目录）落盘 plist |
| **系统重启后** | 默认不随系统开机自启（支持配置 `autoStartWithLoft: true` 随 `Loft.app` 启动） | 由 `launchd` 控制 `RunAtLoad` / `KeepAlive`，独立于 Loft 生命周期 |
| **退出 `Loft.app` 时** | 按 `termination.onQuitManagedPolicy` 执行（停止全部 Mode A / 保持运行供下次自动接管 / 弹窗询问） | 完全不受影响，由 `launchd` 继续保持运行 |
| **日志存储** | 从启动起即直接重定向写入日志文件，UI/CLI 增量 tail 读取 | 读取 plist 声明的 `StandardOutPath` / `StandardErrorPath` |

---

## 2. 跨进程互斥、服务身份认定与运行态模型

### 2.1 跨进程文件锁、锁序与防句柄泄漏

1. **两级锁作用域**：
   - **配置目录级锁**（`$LOFT_CONFIG_DIR/locks/`）：
     - `registry.lock`：串行化 `config.json` 与 `services.json` 的 Read-Modify-Write；
     - `service-<id>.lock`：串行化单个服务 ID 的启动/停止/状态写入/过渡恢复；
     - `app.lock`：保证同一配置根下最多只有一个 `LoftApp` 实例监听 `loft.sock`。
   - **全局用户域 `launchd` 锁**（`~/Library/Application Support/Loft/global-locks/launchd-<sanitized-label>.lock`，不受 `--config-dir` 切换影响！）：
     - 解决“两个不同 `--config-dir` profile 同时操作同一个真实 `gui/<uid>/<label>` 与 `~/Library/LaunchAgents/<label>.plist`”的全局竞态冲突；
     - **非默认 profile 隔离红线**：当传入自定义 `--config-dir` / `LOFT_CONFIG_DIR` 且未注入测试 Mock `LaunchctlExecuting` 时，**禁止非默认 profile 变更全局 `~/Library/LaunchAgents` 或真实 `gui/<uid>` 域**（直接返回退出码 `2`，提示在默认配置下运行或走测试沙箱）。
2. **固定加锁顺序（杜绝死锁）**：
   始终遵循 **`service-<id>.lock` → `launchd-<label>.lock` → `registry.lock`**（只允许按此单向顺序逐级获取，不得反向嵌套）。
3. **文件描述符防泄漏**：所有锁 FD 在打开时必须设置 **`FD_CLOEXEC`**（并在 `posix_spawn` 前确认），**绝对不继承给任何启动出来的业务子进程**，防止子进程长时间占用锁导致后续控制阻塞。

### 2.2 精确的服务运行态分类（5 种状态）

| 状态 | 含义 | 识别依据 |
| --- | --- | --- |
| **`runningManaged`** | 由 Loft 或关联的 LaunchAgent 正常托管运行中 | • Mode A：校验 `runtime/<id>.pid.json` 中的 `(pid, startTimeEpochUs, executablePath, generation)` 仍存活匹配（不要求有监听端口）；<br>• Mode B：`LaunchdInspector` 报该 `label` 拥有活跃 PID（且若为外部关联服务，核对 `plistPath` 一致）。 |
| **`runningExternal`** | 非 Loft 拉起，但高置信度确认是同一服务正在外部（如终端）运行 | 满足第 2.3 节全部精确谓词。 |
| **`stopped`** | 当前未运行 | 无托管实例，且若存在中断过渡状态已完成恢复，`expectedPorts` 均未监听（或覆盖确认）。 |
| **`portConflict`** | 当前未运行，且 `expectedPorts` 中任意端口正被无关进程占用 | 提示具体占用者 PID/名称与绑定的地址，阻止盲目启动（返回退出码 `5`）。 |
| **`ambiguous`** | 无法唯一确定归属（多个相同外部实例、部分端口分裂占用、或历史运行时处于 `starting` 尚未落地） | 拒绝自动接管/停止/重启，要求人工 `inspect` 排查或显式指定接管（返回退出码 `2`）。 |

### 2.3 “外部同服务（`runningExternal`）”精确判定谓词

为了避免 Monorepo 根路径与包前缀误匹配、也避免无端口服务或 IPv4/IPv6 双所有者误判：
1. **实际规范化启动目录一致**：候选树的 `TreeRoot`（或实际拉起命令的目标节点）**真实 `cwd` 必须等于 `service.cwd`**（规范化解析符号链接后比对，**绝不用聚合展示的父级 Git 根目录代替 `service.cwd` 做自动控制匹配**，展示根仅作辅助提醒）；
2. **解析可执行路径与完整参数匹配**：节点真实 `executablePath`（与按有效 `PATH` 解析后的 `service.command[0]` 一致）且完整 `argv` 与 `service.command` 精确匹配（允许运行时自动注入的尾部环境参数仅在显式配置时忽略，默认严格比对完整参数列表避免把 `dev` 与 `start` 或不同脚本混为一谈）；
3. **全端口绑定与唯一性约束**：
   - 若 `service.expectedPorts` 非空：该候选树必须监听全部期望端口且没有任何期望端口被其他独立进程（含分别绑定 IPv4 和 IPv6 的两个不同 PID）占用；
   - 若 `service.expectedPorts` 为空（纯无端口后台服务）：不通过端口猜测外部进程；若无受管 `pid.json` 记录，则**只能精确匹配同时满足第 1、2 条的唯一在运行进程**（否则若无法观测到相关启动记录，标为未确认而非强行接管）；
   - 若发现多于 1 棵候选树满足条件 → 状态降为 **`ambiguous`**（退出码 `2`）。
4. **外部接管授权**：对于 `runningExternal` 的实例，`restart` / `promote` 默认不越权直接杀掉终端里的手工进程，必须由用户明确传入 **`--takeover`**（或在 UI 弹窗确认接管重启）才执行。

---

## 3. Mode A：Loft 轻量托管设计（`ManagedProcessRunner`）

### 3.1 环境解析、路径准备与子进程目录

1. **Login Shell `PATH` 继承与自定义覆盖**：
   - 优先使用 `config.ownership.loginPathOverride`；
   - 若为 `null`：`LoftApp` 与离线 `loft` CLI 调用 `$SHELL -lc 'printf "%s" "$PATH"'`（非交互 `-lc`，`2s` 超时缓存；失败则兜底拼接 `/opt/homebrew/bin:/usr/local/bin:~/.bun/bin:~/.local/bin` 并去重）；
   - 使用解析后的有效 `PATH` 将 `service.command[0]` 解析为绝对可执行文件路径（确保 `posix_spawn` 准确命中二进制），同时合并当前环境、有效 `PATH` 与 `service.env` 传给子进程；
   - 通过 `posix_spawn_file_actions_addchdir_np` 显式设置子进程初始工作目录为 `service.cwd`。

### 3.2 预写生成态（防 Spawn 崩溃窗口）、独立进程组与文件日志

1. **先占位写盘，再 `posix_spawn`（彻底消除 Spawn ↔ PID 落盘空窗）**：
   在持有 `service-<id>.lock` 期间执行以下严格顺序：
   - 第 1 步：分配单调递增的新 `generation` 与唯一 `operationId`，先原子写入 `runtime/<id>.pid.json` 处于 **`state: "starting"`**（记录 `operationId`, `generation`, `owner: "app"|"cli"`, `startedAt`）；
   - 第 2 步：调用 `posix_spawn`（设置 `POSIX_SPAWN_SETPGROUP` 使 `pgid = 0` 自成进程组组长，**绝不调用 `setsid()`**；通过 `POSIX_SPAWN_CLOEXEC_DEFAULT` 仅保留 `stdin -> /dev/null`、`stdout/stderr -> logPath`，确保锁 FD 绝不泄漏给子进程）；
   - 第 3 步：拿到 `childPID` 后立即查询一次 `PROC_PIDTBSDINFO` 拿到真实 `startTimeEpochUs`，在同一锁内将 `runtime/<id>.pid.json` 原子升级为 **`state: "running"`**（记录 `pid`, `pgid`, `executablePath`, `startTimeEpochUs`, `generation`, `logPath`）。
   - **崩溃恢复对账**：若在第 2 步刚拉起子进程后、第 3 步落盘前发射方意外崩溃，下次任何客户端（App 或 CLI）读到超时的 `state: "starting"` 记录时，**先按 `cwd` + `command` + `startedAt` 附近的新进程做一次强对账（或标为 `ambiguous` 要求核对）**，绝不盲目再起第二份！
2. **日志统一文件直写与有界读取**：
   - `stdout` 与 `stderr` 从启动第一刻起直接写入有效日志目录（默认 `~/Library/Logs/Loft/<id>.log`；配置根覆盖时 `<ConfigRoot>/logs/<id>.log`）；
   - 无论 `LoftApp` 选择 `detach` 退出还是离线 CLI 启动，写入句柄始终在子进程内稳定保持，不随父进程断线丢日志；
   - UI/CLI 通过增量 tail 监控日志文件，内存展示同时受 `ui.logBufferLines`（默认 `2000` 行）与 `ui.logBufferMaxBytes`（默认 `2 MB`）双封顶；
   - **轮转时机**：仅在服务处于 `stopped` 状态重新 `start` 前执行日志大小检查（超过 `10 MB` 时轮转为 `.log.1`，最多保留 2 份）；长跑期间不擅自 `rename` 被外部或脱钩子进程占用的日志 FD。
3. **退出回收与条件清理（CAS）**：
   - App 亲生子进程通过 `DispatchSource.makeProcessSource` / `waitpid` 获取真实退出码，并在获取 `service-<id>.lock` 后**仅当磁盘 `pid.json` 的 `generation` 与自身一致时**才删除或标记退出（防止迟到的旧退出回调误删新启动实例的 PID 文件）；
   - 离线或 App 重启后接管（`adopt`）的非亲生子进程通过 `DarwinProcessScanner` 监控 `(pid, startTime)`，消失时在 `generation` 匹配下清理记录并标记为 `Stopped (exited externally)`。

---

## 4. Mode B：macOS `LaunchAgent` 托管与事务性互转（`LaunchAgentManager`）

### 4.1 标准 `launchctl` 生命周期语义

- **Unloaded**（未加载）、**Loaded Idle**（已加载但 `RunAtLoad = false` 或定时间隔等待，PID 为 `-`）、**Running**（拥有活跃 PID）。
- **控制指令**（`domain = "gui/\(getuid())"`）：
  - `start`：未加载先 `bootstrap gui/<uid> <plistPath>`；若 `RunAtLoad == false` 或加载后尚未激活 PID，再执行 `kickstart gui/<uid>/<label>`；
  - `stop`：执行 `bootout gui/<uid>/<label>`（并验证进程退出及端口释放）；
  - `restart`：已加载执行 `kickstart -k gui/<uid>/<label>`；未加载则按 `start` 流程执行。
- **外部关联 plist 保护**：`ownedByLoft == false` 的关联外部服务，在 `demote` / `rm` 时默认保留原 plist 文件不动。

### 4.2 可恢复过渡状态机：`promote`（Mode A → Mode B）与 `demote`（Mode B → Mode A）

所有互转操作在 `service-<id>.lock` → `launchd-<label>.lock` → `registry.lock` 顺序锁保护下执行，并在**任何副作用发生前**持久化过渡日志 `$LOFT_CONFIG_DIR/runtime/transition-<id>.json`（记下完整前置快照：原 `services.json` 条目、原运行状态 `wasRunning` / `wasLoaded`、原 plist 原始内容、`ownedByLoft`）：

#### `promote`（Mode A → Mode B）安全事务：
1. **前置核验与 Label 优先级**：
   - 验证服务存在且 `mode == .loft`；解析目标 `label` 按确定优先级：**显式 `--label` > `service.launchd.label` > `<defaultLaunchdPrefix><id>`**（加锁、预检、渲染与提交全程使用同一解析结果）；
   - 检查全局 `~/Library/LaunchAgents/<label>.plist` 与 `launchctl list` 均无冲突（碰撞返回退出码 `2` `LABEL_CONFLICT`）；
   - 校验期望态参数一致性：**若传入 `--no-start`，则生成的新 plist 中 `RunAtLoad` 必须置为 `false` 且 `KeepAlive` 置为 `false`（否则 `bootstrap` 会立即拉起保活进程违背 `--no-start` 语义；若用户已显式配置 `keepAlive: true` 又传 `--no-start`，在停旧之前直接报错拒绝，退出码 `2`）**；
   - 渲染完整 XML plist（含绝对路径 `argv[0]`、`WorkingDirectory`、合并的 `EnvironmentVariables`、日志路径指向有效日志目录 `<EffectiveLogDir>/<id>.launchd.log`）。传 `--dry-run` 时在此打印预览并退出 `0`。
2. **明确后置期望态**：
   - 非 `--no-start` 时，期望结果态为 **`running`**（`bootstrap` 后若 `RunAtLoad == false` 尚未起进程则补充执行 `kickstart`）；
   - `--no-start` 时，期望结果态为 **`unloaded`**（仅原子落盘 plist 并更新 `services.json`，待后续手动 `start` 时再 `bootstrap`，确保“不启动”语义绝对干净）。
3. **写全局所有权过渡日志 + 停旧**：
   - 在写入本地与全局过渡快照（`$LOFT_CONFIG_DIR/runtime/transition-<id>.json` 与全局标记 `~/Library/Application Support/Loft/global-locks/owner-<sanitized-label>.json`，记录 `operationId`、`originConfigDir`、原 `wasRunning` / `plistContent`）后，若原在运行（外部需 `--takeover`），执行 `SafeTerminator` 停旧并校验 `exited`；
   - **停旧超时或部分退出处理**：若出现 `GRACEFUL_TIMEOUT`（或仅主进程退出而子 worker 仍在存活），**保留过渡日志并将未退出的残留节点信息记录进去，不丢弃证据也不宣称原服务树完整**，退出 `4` 并引导用户用 `forceToken` 清理或取消过渡。
4. **原子写 plist（`O_CREAT | O_EXCL` 禁覆盖他人文件）→（非 `--no-start` 时执行 `launchctl bootstrap` 与期望状态激活核验）→ 提交更新 `services.json` → 清除过渡日志**。
5. **所有权核验与崩溃对账恢复**：
   - 在任何生命周期操作前，若检测到 `transition-<id>.json` 或全局 `owner-<label>.json` 残留：先持锁核验 `operationId`、目标 `plistPath` 校验和与 `launchctl list` 归属；**只有当文件/作业确认为本次 `operationId` 所写时才执行补偿清理（如未确认 `bootstrap` 成功，不贸然对未知后来者执行 `bootout`）**；遇到跨 profile 归属冲突时立即停止并报告 `partialRecovery` 状态，绝不破坏另一 profile 已经正常安装的作业。

#### `demote`（Mode B → Mode A）安全事务（**先写注册表，后清理文件**）：
1. 写入包含 `operationId`、`wasLoaded`、`wasRunning` 及原 plist 字节备份的过渡记录；
2. **仅当 `wasLoaded == true` 时**才执行 `launchctl bootout gui/<uid>/<label>` 并核验退出；若原服务本身处于 `unloaded`（例如 `add --mode launchd` 后尚未启动），跳过 `bootout`；
3. **先原子更新 `services.json`**（切回 `mode: "loft"`）；
4. 注册表提交成功后，立即将 `ownedByLoft == true` 的 plist 移入 `$LOFT_CONFIG_DIR/archive/<label>.plist`（或按 `--delete-plist` 删除），最后清除过渡记录；
   - **未完成清理保护**：若第 3 步提交后、第 4 步归档前崩溃导致残留 plist 仍躺在 `~/Library/LaunchAgents/`，**在下次对该服务执行 `start` / `restart` 之前必须先运行过渡对账完成 plist 归档清理**，确保不会同时存在开机自启 plist 与 Mode A 定义。

---

## 5. App 与 CLI 协同协议（Unix Domain Socket）

- **Socket 路径与 104 字节硬校验**：`$LOFT_CONFIG_DIR/loft.sock`（UTF-8 长度 `> 103` 字节时直接拒绝并返回退出码 `2` `SOCKET_PATH_TOO_LONG`，**绝不静默降级**）。
- **所有者权限与陈旧 Socket 清理**：
  - `LoftApp` 绑定监听时将文件权限设为 `0600`（仅当前用户可读写），且仅允许在同一 `app.lock` 独占保护下操作；
  - 启动前若发现磁盘残留旧 `loft.sock`，先尝试 `connect` 探测（`ping`）：若另一健康 `LoftApp` 实例正在监听，拒绝双开；若连接失败（`ECONNREFUSED`）且成功获取 `app.lock`，确认属上一崩溃实例遗留的死 Socket，安全 `unlink` 后重新 `bind`。
- **超时动态对齐**：
  - 查询类 RPC（`ping` / `status` / `alerts`）超时 `3s`；
  - 控制类 RPC（`stop` / `restart`）客户端超时固定为 **`max(15s, gracefulTimeoutSec + 10s)`**，确保即使配置了最大 `30s` 优雅宽限期也不会被提前截断。
- **确定性请求追踪（`requestId`）与只读 `request.status` 查询**：
  - 每个修改类 Socket 请求附带客户端生成的 UUID `requestId`；`LoftApp` 在内存中保存所有**进行中（`pending`）与最近 100 个已完成（`completed` / `failed`）**的 `requestId` 状态表；
  - 若 Socket 传输中途断线，CLI **先尝试重连并发送只读 `request.status(requestId)` 查询**：得到 `pending` 则继续等待，`completed` 则直接返回结果，`unknown`（App 重启或已淘汰）则返回退出码 `1` `INDETERMINATE` 并引导用户用 `loft inspect id:<id>` 核对（**绝不自动重放未知状态的新变更请求**）。

---

## 6. 安全整树关闭协议（`SafeTerminator`）

### 6.1 保护红线（拒绝操作，CLI 返回退出码 `3`）

在生成 `ClosePlan` 与每阶段发信号前逐一校验：
1. `currentUID == 0` 或 `target.uid != currentUID`；
2. `target.pid <= 1`、`target.pid == currentSelfPID` 或目标命中已知 `LoftApp`；
3. **保护红线**：
   - `launcherHost`（即使自身监听了端口）与 `nonLauncherAppBundle` 桌面应用本体**无条件受保护（不受 `protectAppsAndSystem` 开关影响，永远只读不杀）**；
   - 当 `termination.protectAppsAndSystem == true` 时，系统路径可执行文件（`/System/`、`/usr/bin/`、`/usr/sbin/`、`/usr/libexec/`、`/bin/`、`/sbin/`、`/Library/Apple/`）、`LaunchAgent` 以及 `.launchdStateUnknown` 状态目标均受保护拒绝裸杀。

### 6.2 精确逐节点发信号与 `--single-pid` 统一契约

- **禁止盲目 `-pgid` 群发**：始终按 `ClosePlan` 中每个经过单独身份校验和红线校验的节点列表，自底向上逐个 `kill(pid, signal)`。
- **`--single-pid <pid>` 唯一统一契约**（CLI、Core、UI 全部严格一致）：
  - **前置谓词**：目标 `<pid>` 必须属于当前选定 `My Projects & Dev` 树内的**已验证无子节点叶子进程（Leaf Node）**，且自身不是 `TreeRoot`、`launcherHost`、`nonLauncherAppBundle` 或 `LaunchAgent` 成员；
  - **作用域与行为**：仅允许对这 1 个叶子 `<pid>` 执行 `SIGTERM`（并在超时后签发仅绑定该 1 个 `<pid>` 的 `ForceCloseToken`）；**绝不允许自动升级为 `launchctl bootout`、绝不触碰父进程、兄弟节点或同卡片其他子树**，仅等待该叶子 `<pid>` 自身退出与它自己绑定的端口释放。

### 6.3 TOCTOU 防护与跨调用单次权威 `ForceCloseToken`

```text
[1] 构造 ClosePlan
    锁定目标集合：每个节点 (pid, uid, executablePath, startTime) + scope (tree | singlePid) + targetLabel
        │
        ▼
[2] 发送 SIGTERM 前逐节点实时核验（pid 存在 + startTime/uid/exe 完全一致 + 仍符合作用域与保护红线）
        │
        ▼
[3] 阶段一：向全部锁定 PID 逐一发送 SIGTERM（自底向上）
    每 200ms 轮询存活状态与节点端口释放，持续 gracefulTimeoutSec（默认 3s）
        │
        ├──► 全部锁定节点均已退出（exited）：
        │       ├── 若端口已释放（或非本计划端口被占检查通过）──► Exit 0 (stopped)
        │       └── 若发现原节点已死但原目标端口立即被新无关进程抢占 ──► Exit 1 (PORT_REASSIGNED，不签发令牌！)
        │
        └──► 超时仍有至少 1 个原始锁定节点存活：
                └──► 在 $LOFT_CONFIG_DIR/tokens/<token>.json 原子落盘一次性 ForceCloseToken（TTL 120s）
                     记录：tokenId, savedTargetLabel, scope, survivingInstances[(pid, startTime, uid, exe)], expiresAt
                     返回 Exit 4 (GRACEFUL_TIMEOUT) + forceToken
                         │
                         ▼
[4] 阶段二：消费 ForceCloseToken（UI 与 CLI 共享 tokens/ 目录）
    • CLI 统一语法：`loft kill --force-token <token> [--yes] [--json]`（若附带可选 `<target>`，仅校验与令牌中保存的请求一致，不依赖该端口当前是否还在监听——即使主监听端口已死只剩 worker 存活也能准确强杀残存 worker！）
    • 在 `tokens.lock` 下执行**原子抢占并标记消费（claim & consume）**，校验未过期（TTL 120s）；
    • 仅对令牌内记录且此刻仍在存活（且身份未变）的原锁定节点子集发送 `SIGKILL`（绝不扩大到任何新进程），核验退出结果。
```

---

## 7. 完整配置体系与 Schema

路径解析优先级：**`--config-dir <path>` > `LOFT_CONFIG_DIR` 环境变量 > `~/Library/Application Support/Loft/`**。

### 7.1 目录布局

```text
<ConfigRoot>
├── config.json                       # 全局配置
├── services.json                     # 托管服务清册 (Mode A & Mode B)
├── loft.sock                         # LoftApp 运行期监听的 Unix Domain Socket (全路径 ≤103 字节)
├── locks/                            # 配置内 POSIX flock 锁 (app.lock, registry.lock, service-<id>.lock, tokens.lock)
├── runtime/                          # Mode A 状态 (<id>.pid.json) 与过渡事务快照 (transition-<id>.json)
├── tokens/                           # 一次性 ForceCloseToken (<token>.json, TTL 120s)
└── archive/                          # demote 降级时备份的 Loft 自建 plist

全局 Launchd 协调锁（跨 profile 唯一）：
~/Library/Application Support/Loft/global-locks/launchd-<sanitized-label>.lock

日志目录：
- 默认配置根下：~/Library/Logs/Loft/
- 使用 --config-dir / LOFT_CONFIG_DIR 覆盖时：<ConfigRoot>/logs/
  ├── <service-id>.log(.1)          # Mode A 服务日志
  └── <service-id>.launchd.log        # Loft 托管生成的 LaunchAgent 日志
```

### 7.2 `config.json` 完整字段定义

```jsonc
{
  "schemaVersion": 1,
  "scan": {
    "backgroundIntervalSec": 8,        // Int, 2..300
    "foregroundIntervalSec": 2,        // Int, 1..60
    "includeSystemPorts": true,        // Bool: 是否允许在折叠区查看（及按需补充）系统/非本用户端口
    "showNonListeningManaged": true    // Bool: 是否显示无监听端口的运行中托管服务与后台 LaunchAgent
  },
  "ownership": {
    "projectRoots": ["~/workspace"],   // [String]: 自动识别为“我的项目”的目录根（支持 ~ 展开）
    "ownLaunchdPrefixes": [],          // [String]: 可选，高亮置顶自有 LaunchAgent（如 ["com.hexly.", "me.nocoo."]）
    "defaultLaunchdPrefix": "com.loft.service.", // String: promote 生成 plist label 的默认前缀
    "launchers": [                     // [String]: 祖先链视为会话宿主的进程/Shell 名称
      "Antigravity", "Cursor", "Code", "Claude", "Codex",
      "Kaku", "Terminal", "iTerm2", "Ghostty", "Warp", "Alacritty", "Herdr",
      "tmux", "zsh", "bash", "fish"
    ],
    "codingAgents": [                  // [String]: launchers 中用于识别“Agent 遗留”的 Coding Agent 子集
      "Antigravity", "Cursor", "Claude", "Codex"
    ],
    "loginPathOverride": null          // String?: 可选手动覆盖 Mode A / LaunchAgent 注入的 PATH
  },
  "caddy": {
    "enabled": true,                   // Bool: 是否只读连接 Caddy Admin API
    "adminURL": "http://127.0.0.1:2019",
    "routeRefreshSec": 30              // Int, 5..600
  },
  "alerts": {
    "memoryWarnMB": 4096,              // Int, >= 256
    "memoryCriticalMB": 12288,         // Int, >= memoryWarnMB
    "cpuWarnPercent": 80,              // Double, 10..1000
    "cpuSustainedSec": 30,             // Int, 5..600
    "agentIdleWarnMinutes": 240,       // Int, >= 5
    "desktopNotifications": true,      // Bool
    "notifyCooldownMinutes": 30        // Int, 1..1440
  },
  "termination": {
    "gracefulTimeoutSec": 3,           // Int, 1..30
    "requireForceConfirm": true,       // Bool
    "protectAppsAndSystem": true,      // Bool
    "onQuitManagedPolicy": "stop"      // "stop" | "detach" | "ask"
  },
  "ui": {
    "menuBarFormat": "countAndMemory", // "iconOnly" | "count" | "countAndMemory"
    "launchAtLogin": false,            // Bool: 用户意图；真实批准状态由 SMAppService.mainApp.status 实时对账
    "defaultSort": "memoryDesc",       // "memoryDesc" | "cpuDesc" | "uptimeDesc" | "nameAsc" | "portAsc"
    "logBufferLines": 2000,            // Int, 100..20000
    "logBufferMaxBytes": 2097152       // Int, 65536..20971520 (默认 2 MB)
  }
}
```

### 7.3 `services.json` 完整字段定义

```jsonc
{
  "schemaVersion": 1,
  "services": [
    {
      "id": "raven",                   // String, 唯一标识 ^[a-z0-9][a-z0-9-]*$
      "name": "Raven",                 // String, 显示名称
      "mode": "loft",                  // "loft" (Mode A) | "launchd" (Mode B)
      "cwd": "/Users/nocoo/workspace/personal/raven", // 实际规范化启动目录
      "command": ["bun", "run", "start"],
      "env": {},                       // [String: String], 额外注入环境变量
      "expectedPorts": [7023, 7024],   // [Int], 用于外部运行态校验与冲突预检（允许为空）
      "url": null,                     // String?, 可选显式 URL；null 时优先使用 Caddy 反查结果
      "logoPath": null,                // String?, 可选显式图标路径；null 时自动探测
      "autoStartWithLoft": false,      // Bool, 仅 Mode A 生效
      "launchd": {
        "label": "com.loft.service.raven",
        "plistPath": null,             // String?, plist 文件路径（Mode B 关联后必填）
        "ownedByLoft": true,           // Bool: true=由 Loft 生成管理; false=关联外部已有 plist
        "keepAlive": true,
        "runAtLoad": true
      }
    }
  ]
}
```

### 7.4 原子持久化、版本保护与损坏恢复（`ConfigStore` & `ServiceStore`）

1. **受锁原子写盘**：所有写入必须在 `registry.lock` 内先做完整 Schema 与值域校验（例如验证 `codingAgents` 必须或推荐与 `launchers` 一致、`memoryCriticalMB >= memoryWarnMB`），再写入同目录 `.tmp.<uuid>`，执行 `fsync`，最后 `rename` 原子替换目标文件。
2. **高于当前版本的 `schemaVersion` 拒绝覆盖**：读取到 `schemaVersion > currentSupportedVersion` 时，立即报结构化错误（`UNSUPPORTED_SCHEMA_VERSION`，退出码 `2`），**禁止写入或自动重置覆盖**，保护高版本配置不被旧版破坏；读取到低版本时，先备份 `<file>.bak-v<N>` 再执行确定性内存迁移写回。
3. **文件损坏恢复（禁止视作空配置静默覆盖）**：若 `config.json` 或 `services.json` 存在但 JSON 解析失败或结构严重损坏，绝不把它当成“空列表”直接覆写！而是将其拷贝保留为 `<file>.corrupt-<timestamp>` 并在 UI 顶部告警栏及 CLI 诊断输出中明确报错提示；对于 `config.json` 可在内存临时加载只读默认配置维持只读查看，而对于 `services.json` **拒绝一切破坏性重写直至用户修复或确认重建**。

### 7.5 `SMAppService` 登录启动对账规则

- `ui.launchAtLogin` 代表用户配置意图；在打包后的 `Loft.app` 运行期通过 `SMAppService.mainApp.status` 实时对账（`.enabled` / `.requiresApproval` / `.notRegistered`），并在设置页明确提示待批准状态；离线 CLI 修改该字段时明确说明“仅写入配置意图，需在 `Loft.app` 内生效系统登录项注册”。
