# 02 · 端口扫描引擎、进程树聚合、语义增强与异常侦测

> 状态：`v0.1-reviewed`（2026-12-17，已完成 3 轮 Review 终审收敛）

---

## 1. 纯 Darwin 内核采集引擎（`DarwinProcessScanner`）

Loft 以**监听 TCP 端口**为第一入口，全程通过 macOS `Darwin`（`libproc` + `sysctl`）系统调用完成高频率采集，**不在主扫描循环中 fork `lsof` 或 `ps`**。所有采集逻辑均封装在独立 `ScanCoordinator` actor 内，保证同一时刻最多只有一个在途扫描（single-flight），并附带递增 `generation` 编号丢弃过期结果。

### 1.1 四步采集流水线与系统调用精确契约

```text
Step 1: 全量进程快照 ──► Step 2: TCP LISTEN 端口探测 ──► Step 3: 确定目标进程树集合 ──► Step 4: 按需细节与资源
```

| 步骤 | Darwin / BSD 接口 | 缓冲与返回值精确语义 | 边界与完整性处理 |
| --- | --- | --- | --- |
| **1. 全量进程表** | `proc_listallpids` + `proc_pidinfo(pid, PROC_PIDTBSDINFO, ...)` | • `proc_listallpids(buffer, byteCapacity)` 返回的是 **PID 数量（`Int32` count）**，而不是字节数；传入的 `byteCapacity` 是 `count * MemoryLayout<pid_t>.stride`。<br>• `PROC_PIDTBSDINFO` 必须校验返回值 `== MemoryLayout<proc_bsdinfo>.stride`。 | 初次调用 `proc_listallpids(nil, 0)` 获取当前 PID 数量 `N`，分配 `Int(Double(N) * 1.25) + 64` 个 `pid_t` 容量（若返回数量填满缓冲区，最多重试 3 次扩容 `× 2`；若第 3 次仍填满，则置 **`coverage.globalProcessListTruncated = true`**）。捕获 `ESRCH`（瞬时退出）跳过；记录 `EPERM` 等无权读取的 PID 到 `coverage.inaccessiblePIDs`。 |
| **2. 监听 Socket 扫描** | `proc_pidinfo(pid, PROC_PIDLISTFDS, ...)` → 过滤 `PROX_FDTYPE_SOCKET` → `proc_pidfdinfo(pid, fd, PROC_PIDFDSOCKETINFO, ...)` | • `PROC_PIDLISTFDS` 传入字节容量并**返回实际字节数**；有效元素数为 `bytesReturned / MemoryLayout<proc_fdinfo>.stride`（仅解析完整记录，绝不读取半截尾部）。<br>• `PROC_PIDFDSOCKETINFO` 必须校验返回值 `== MemoryLayout<socket_fdinfo>.stride`。 | 仅收集 `soi_kind == SOCKINFO_TCP` 且 `tcpsi_state == TSI_S_LISTEN` 的 Socket。通过 `ntohs(UInt16(truncatingIfNeeded: insi_lport))` 提取端口，并依据 `insi_vflag`（`INI_IPV4` / `INI_IPV6`）从 `insi_laddr` 提取真实绑定地址（`127.0.0.1`、`::1`、`0.0.0.0`、`::` 或具体网卡 IP）。同一 `(pid, port)` 同时监听 IPv4/IPv6 时合并为一条端口记录并保留地址集合。若读取失败（即使同 UID 亦可能遇到系统保护进程或短暂受限）或 FD 缓冲区达到上限截断，将对应 PID 记入 `coverage.uninspectedSocketPIDs` 与 `coverage.truncatedFDPIDs`。 |
| **3. 确定目标树边界与 PID 集合** | 优先调用 `proc_pidpath` 辅助边界识别 + 内存图遍历 | 从“存在监听 TCP 端口的 PID”出发，结合 `ServiceStore`（已知 Mode A 托管 PID）与 `LaunchdInspector`（活跃 `LaunchAgent` / `application.*` PID）确定候选节点与边界（见第 2 节）。 | 对第 1 步得到的进程表按需读取 `proc_pidpath` 识别 `.app` / `launcher` 边界，避免因缺少路径而把终端或桌面 App 错当普通服务根；通常最终只有 **10–40 个目标树节点**进入第 4 步深度资源读取。 |
| **4. 按需细节与资源采集** | • `proc_pidpath`<br>• `sysctl([CTL_KERN, KERN_PROCARGS2, pid])`<br>• `proc_pidinfo(PROC_PIDVNODEPATHINFO)`<br>• `proc_pid_rusage(pid, RUSAGE_INFO_V4, ...)` | • `proc_pidpath` 缓冲区大小固定为 `4 * MAXPATHLEN`（`4096` 字节），返回长度 `> 0` 才有效。<br>• `PROC_PIDVNODEPATHINFO` 校验返回值 `== MemoryLayout<proc_vnodepathinfo>.stride`。<br>• `proc_pid_rusage` 返回 `0` 才读取 `ri_phys_footprint`（字节）与 `ri_user_time + ri_system_time`（Mach ticks）。 | 1. **`KERN_PROCARGS2` 严格越界解析**：首次 `sysctl` 传入 `nil` 取所需字节大小（加上余量分配），第二次读取真实返回字节数 `actualLen`；在 `[0 ..< actualLen]` 边界内解析：前 4 字节为 `argc: Int32`，跳过 `exec_path\0` 及随后的 `\0` 对齐填充字节，严格最多读取 `argc` 个以 `\0` 结尾的字符串，遇到越界或提前耗尽即停止，**绝不越过 `argc` 把后面的 `environ` 当作命令参数**。<br>2. **采集后身份再核验**：完成第 4 步后，再次校验 `PROC_PIDTBSDINFO` 的 `startTime` 与第 1 步一致，防止采集瞬间发生 PID 复用；若身份变化或返回 `ESRCH`/`EPERM`，将节点标记为 `unverified` 并从控制目标中剔除。<br>3. **CPU% 计算**：进程级缓存中以 `(pid, startTime)` 为主键记录上次采样单调时钟时间戳 `monoNs` 与累计 CPU ticks；使用初始化时缓存的 `mach_timebase_info`（`numer / denom`）将 `Δticks` 换算为 CPU 纳秒再除以 `ΔmonoNs`。若发生系统休眠唤醒等时间跳变或首次采样（无历史基线），`cpuPercent` 记为 `nil`（不报告伪 `0%` 或爆表假尖峰）。<br>4. **内存口径**：全系统统一暴露 `footprintBytes`（物理内存占用 `ri_phys_footprint`），每个 PID 在汇总中仅计入一次。 |

### 1.2 扫描覆盖度标记（`ScanCoverage`）与诚实性契约

`Loft.app` / `loft`（非 `root`）对本用户常规进程可读取完整信息，但**不能假设同 UID 下全部进程必定可读**（例如带受限 entitlement 或瞬时状态进程）。每次扫描结果 `ScanSnapshot` 必须携带公开且统一的 `coverage: ScanCoverage`：

```swift
public struct ScanCoverage: Sendable, Codable, Equatable {
    public let isComplete: Bool                // 当以下所有受限集合/截断标记均为空/false 时为 true
    public let globalProcessListTruncated: Bool
    public let inaccessiblePIDCount: Int       // 第 1 步 BSD 信息读取失败（如 EPERM）
    public let uninspectedSocketPIDCount: Int  // 第 2 步 Socket 读取失败（即使同 UID 也可能发生）
    public let truncatedFDCount: Int           // FD 缓冲区扩容后仍发生截断的 PID 数
    // 内部另保存具体失败 Set<pid_t> 供控制/终止模块精细核对
}
```

**三态端口释放核验契约（禁止用读取失败冒充端口空闲）**：
- `exited`：目标 PID 经 `kill(pid, 0)`（`ESRCH`）及 `startTime` 校验已确认退出；
- `bindingReleased`：扫描覆盖完整（或受限 PID 不影响本地回环探测核验），且目标端口确认不再处于 `LISTEN`；
- `availabilityUnknown`：目标自身或存在未知监听器因 `uninspectedSocketPIDs` / `globalProcessListTruncated` 无法证明全局端口空闲——此时**允许如实报告“目标进程已退出 (`exited`)”，但绝不宣称“端口绝对可用”，而是返回明确受限说明**。

默认后台循环**不 fork `lsof`**。仅当用户在独立窗口开启 `scan.includeSystemPorts` 并手动点击“补充系统级端口探测”时，才在独立后台任务中单次调用只读 `/usr/sbin/lsof -nP -iTCP -sTCP:LISTEN -Fpcn`（带 `3s` 超时与独立线程 drain pipe），且即使运行后若 `lsof` 仍报部分权限受限，依然保留 `coverage` 诚实标记。

### 1.3 分级采样与异步增强隔离

主扫描器（`DarwinProcessScanner`）**不等待**外部网络与命令行工具：

| 模块 | 触发与间隔 | 并发与超时策略 |
| --- | --- | --- |
| **`DarwinProcessScanner`** | 前台（Popover **或** 主窗口任一可见且当前 App 未被隐藏）：`foregroundIntervalSec`（默认 `2s`）；<br>全隐藏后台态：`backgroundIntervalSec`（默认 `8s`） | `ScanCoordinator` single-flight；仅运行纯 Darwin 系统调用（目标 `< 15ms`） |
| **`LaunchdInspector`** | `DispatchSource` 监听 `~/Library/LaunchAgents` 目录事件 + 后台 `60s` / 前台 `10s` 异步刷新；**任何控制或分类依赖强一致操作前，先调用即时刷新** | 独立后台任务调用 `/bin/launchctl list`（`2s` 超时）及对活跃 Job 调用 `launchctl print gui/<uid>/<label>`（`1s` 超时），结果缓存带上 `updatedAt`；若 `launchctl` 失败，明确标为 `availability = .unavailable`，**绝不把“查询失败”当成“不存在”** |
| **`CaddyClient`** | 后台 `routeRefreshSec`（默认 `30s`）/ 前台 `10s` / 手动点击立即刷新 | 独立异步 HTTP 请求 `127.0.0.1:2019`（`500ms` 超时）；主扫描器只读内存最新快照，绝不阻塞主列表 |

---

## 2. 异构进程树归集与两级聚合模型

### 2.1 观察与控制权限分离、边界先行与唯一所有权

为彻底解决“既是启动器边界又是监听宿主（如 IDE/终端自身监听了内部端口）”、“壳包装的 LaunchAgent 被误抓进 Dev 树”、“父子双算内存”等边界问题，树归集严格区分**“观察角色”**与**“控制树根”**：

1. **前置节点角色解析（在构建树前完成每个相关 PID 的最小身份判定，将“宿主身份”与“父子继承关系”严格拆开）**：
   - `selfSupervisor`：`LoftApp` 本体、当前 `loft` CLI 自身及正在执行控制动作的子进程。
   - `managedServiceRoot`：已知由 `Loft`（Mode A）在 `runtime/<id>.pid.json` 记录且经过 `(pid, startTime, executablePath)` 验证的受管服务根。
   - `nonGuiLaunchdJobRoot`：由 `LaunchdInspector` 明确关联到**非 `application.*`** 的用户态后台 `LaunchAgent` 直属根进程（权威性高于任何 Shell 名称启发式，即使其入口为 `/bin/bash -c ...`，也是受保护的 `nonGuiLaunchdJobRoot`，绝不会因名字叫 `bash` 而被当成终端边界把后代漏进 Dev 区）。
   - `guiHostApp`：以下两类桌面宿主**自身**（含 `launchctl` 标记为 `application.*` 的 GUI Job 主进程，以及位于 `.app/Contents/MacOS/` 内的桌面应用主进程）：
     - `launcherHost`：命中 `config.ownership.launchers` 的终端 / IDE / Coding Agent / Shell 宿主（如 `Antigravity`、`Cursor`、`Code`、`Claude`、`Codex`、`Kaku`、`Terminal`、`iTerm2`、`Ghostty`、`Warp`、`Alacritty`、`Herdr`、`tmux`、`zsh`、`bash`、`fish`）。
     - `nonLauncherAppBundle`：未列入 `launchers` 的桌面应用及其内部附属框架/运行时（如 `Magpie.app` 及其拉起的 `magpie-bun`、`Orca.app`、`Metrix.Bar.app`）。
   - **宿主自身无条件只读原则**：`launcherHost` 与 `nonLauncherAppBundle` **自身**永远是受保护只读观察对象；**区别在于它们拉起的后代会话如何对待**——
     - 由 `launcherHost`（含 `Terminal.app -> zsh` 等双层宿主）拉起的独立命令行子进程（如 `bun run dev`）：**开启一棵全新的独立 `ProcessTree`（属于 `My Projects & Dev`）**，不再继承宿主的 `.app` 保护属性；
     - 由 `nonLauncherAppBundle`（如 `Magpie.app`）拉起且不命中 `managedServiceRoot` / `nonGuiLaunchdJobRoot` 的子进程（如 `magpie-bun`）：作为**应用内嵌辅助进程**留在宿主的 `.app` 保护范围内（归入 `Other Ports`）。

2. **确定 `TreeRoot`（双向一致的唯一所有权边界规则）**：
   从每个“触发节点”（TCP LISTEN PID、Mode A 受管根、非 `application.*` 的 `LaunchAgent` 根）向上走 `ppid`（每一步校验父进程 `startTime <= 子进程 startTime` 且未发生身份突变；链条断裂或不一致时标记 `unverifiedChain` 并拒绝自动控制）：
   - **第一优先级边界（穿透 Wrapper Shell 停在权威作业/服务根）**：若祖先链上存在 `managedServiceRoot` 或 `nonGuiLaunchdJobRoot`（例如 `launchdJob(bash) -> node server.js`），**必须穿透中间的 `bash` 等包装 Shell，一直向上停在该 `managedServiceRoot` / `nonGuiLaunchdJobRoot` 本身作为唯一 `TreeRoot`**，其全部后代均归该作业/服务所有，不分裂进 Dev。
   - **第二优先级边界（在宿主之下建立独立会话根）**：若向上遇到 `selfSupervisor`、`launcherHost`（不论该 `launcherHost` 是无 `application.*` 的普通 Shell/`tmux`，还是带 `application.*` 的 `Terminal.app`/`Antigravity.app`）或 `PID 1`/`PID 0`：
     - 若触发节点**自身不是** `launcherHost` 且不是 `nonLauncherAppBundle`：停在宿主**紧邻的下方子进程**作为独立 `TreeRoot`（如 `Terminal.app -> zsh -> bun run dev`，`TreeRoot` 为 `bun run dev`，不向上拉入 `zsh` 或 `Terminal.app`）；
     - 若触发节点**自身就是** `launcherHost`（如 IDE 自身监听了 LSP 端口）或 `nonLauncherAppBundle`（如 `Magpie.app`）：停在该宿主自身，成为只读宿主根（若为 `nonLauncherAppBundle` 拉起的附属运行时如 `magpie-bun`，继续向上合并回其直属 `nonLauncherAppBundle` 本体作为根）。

3. **向下收集异构后代（使用完全对称的边界规则进行剪枝）**：
   - 将所有候选 `TreeRoot` 按拓扑深度**自顶向下排序**，确保外层真树根先占领子树；
   - 从每个 `TreeRoot` 向下 DFS 收集后代：
     - 若当前 `TreeRoot` 是 `nonGuiLaunchdJobRoot` 或 `managedServiceRoot`：**允许穿透内部的包装 Shell（`sh`/`bash`/`zsh`）收集其实际工作进程**，仅在遇到另一个独立的 `managedServiceRoot`、`nonGuiLaunchdJobRoot`、`selfSupervisor` 或 `guiHostApp` 时剪枝；
     - 若当前 `TreeRoot` 是普通 Dev 树根或 `launcherHost` 自身：一旦某条边触及另一个独立边界（`selfSupervisor`、`managedServiceRoot`、`nonGuiLaunchdJobRoot`、`launcherHost`、`nonLauncherAppBundle`），**立即在该边剪枝断链**（确保 `launcherHost` 自身监听树绝不吞并它启动的开发会话，不同开发会话间也互不干扰）；
   - **最终不变量**：系统内任意一个 PID 最多只属于一棵 `ProcessTree`；向上与向下使用完全同一套边界解析结果；`totalFootprintBytes` 为所有成员节点 `footprintBytes` 之和（不重不漏）。

### 2.2 两级聚合主键：`(ProjectKey, Section)`

为解决“同项目多终端并行树合卡（`roso`）”与“同仓库 Prod 与 Dev 隔离（`twin-bridge`）”问题，聚合采用确定性主键 `(ProjectKey, Section)`：

- **`ProjectKey` 确定规则**（独立于端口枚举顺序）：
  1. 命中 `services.json` 定义 → `service:<service.id>`；
  2. 否则由 `TreeRoot` 收集“有效工作目录”（若 `TreeRoot.cwd` 为 `/` 或 `~`，则取按 `pid` 升序排列的首个有效子节点 `cwd`）向上解析仓库根：
     - **先找 `.git` 根目录**（保证 Monorepo 稳定聚合到仓库根）；
     - 若无 `.git`，再找最近包清单（`package.json`、`Cargo.toml`、`go.mod`、`pyproject.toml`、`Package.swift`）；
     - 命中取 `repo:<canonicalRootPath>`；
  3. 否则若为 `LaunchAgent` → `launchd:<label>`；
  4. 否则若为桌面 `.app` / `launcherHost` → `app:<bundleIdentifierOrCanonicalPath>`；
  5. 兜底 → `pid:<TreeRoot.pid>:<startTimeEpoch>`。
- **卡片元数据与单树隔离**：
  - 同一 `(ProjectKey, Section)` 下的多棵树合并成同一张 `ServiceGroup` 卡片（展示整组汇总内存与端口）；
  - **独立控制与告警保持单树粒度**：卡片内记录 `trees: [ProcessTree]`，支持查看和停止整组，也支持单独对其中某一棵树操作；`AlertEvaluator` 的告警防抖与 `clean --agent-idle` 始终以**单棵 `ProcessTree`** 为基本判定和清理单元，绝不把 `Agent` 拉起的树和同项目手动终端树混为一谈。

---

## 3. 五级互斥生命周期判定真值表

所有 `TreeRoot` / `ServiceDefinition` 严格按以下**自上而下短路顺序**归入 4 个界面分区（`Services` / `My Projects & Dev` / `Background` / `Other Ports`）：

| 优先级 | 归属分区（`Section`） | 精确判定条件（自上而下短路匹配） | 无监听端口时可见性 |
| --- | --- | --- | --- |
| **1** | **`Services`** | 命中 `services.json` 定义（Mode A 运行中/外部精确匹配运行中/已停止，或 Mode B 已关联 LaunchAgent）。 | **始终可见**（注：仅当 `scan.showNonListeningManaged == false` 时，隐藏“正在运行但无监听端口的纯守护进程”，但**已定义且处于 `Stopped` 状态待启动的服务依然在 `Services` 展示以便一键启动**）。 |
| **2** | **`Background`** | 未进 `services.json`，且 `TreeRoot` 为已确认的 `nonGuiLaunchdJobRoot`（包含通过 `bash`/`zsh` 包装的后台作业，绝不分裂进 Dev）。 | 若正在运行且无端口，受 `scan.showNonListeningManaged` 控制；未加载/闲置非自有前缀 Job 折叠不占主视图。 |
| **3** | **`Other Ports`**（宿主与系统前置保护） | 未进 `services.json` 且非后台 `nonGuiLaunchdJobRoot`，符合以下任一条件：<br>• `TreeRoot` 自身是 **`launcherHost`**（如监听了端口的 IDE/终端本体）、**`nonLauncherAppBundle`**（如 `Magpie.app` 及内部 `magpie-bun`、`Orca`）或 `application.*` GUI App（注：由 `launcherHost` 拉起且拥有独立 `TreeRoot` 的开发子进程**不满足**此条，会继续流向第 4 条进入 Dev）；<br>• `uid != getuid()` 或可执行路径位于系统目录（`/System/`、`/usr/bin/`、`/usr/sbin/`、`/usr/libexec/`、`/bin/`、`/sbin/`、`/Library/Apple/`）；<br>• `ppid == 1` **且** `LaunchdInspector.availability == .unavailable`（未知 `launchd` 状态保守标为 `.launchdStateUnknown` 保护，绝不武断归为孤儿 Dev！）。<br>**关键顺序**：此条优先于 Dev 启发式，彻底防止 `magpie-bun` 或 `Antigravity` 宿主进程因路径/端口巧合漏进 Dev 区，同时保证 `Terminal.app -> zsh -> bun run dev` 正确流向第 4 条。 | 仅监听端口触发（触发资源异常时在顶部自动浮出告警）。 |
| **4** | **`My Projects & Dev`** | 通过上述前置保护与排除后，满足以下任一条件：<br>• `cwd` 位于 `config.ownership.projectRoots` 内；<br>• 监听端口命中 Caddy 活跃本地反向代理路由；<br>• 祖先链经过 `launcherHost`（`Terminal.app` / `zsh` / `Kaku` / `Antigravity` 等，且 `TreeRoot` 自身不是 `launcherHost`）；<br>• 已确认 `LaunchdInspector.availability == .available` 且不在 `launchctl list` 中的真 `ppid == 1` 孤儿进程。 | 仅监听端口触发。 |
| **5** | **`Other Ports`**（未知来源兜底） | 其余来源不明且无端口以外归属信号的本用户监听进程。 | 仅监听端口触发。 |

### 3.1 `LaunchAgent` 保护属性解析陷阱

- macOS `launchd` 的 `KeepAlive` 可以是布尔值，也可以是条件字典（例如 `SuccessfulExit: false`、`NetworkState: true`、`PathState` 等），本机实测 `io.github.nocoli-microsoft.teams-cli.plist` 即使用 `KeepAlive={'SuccessfulExit': False}`。
- 因此 Loft 不只检查 `KeepAlive == true`：只要进程关联到用户态 `LaunchAgent`，无论是布尔还是字典 `KeepAlive`、或 `launchctl print` 显示 `keepalive` 标记，统一由 `Service` / `Background` 服务控制流走 `launchctl bootout`，**禁用裸 `SIGKILL`**；当 `LaunchdInspector` 不可用且存在 `ppid == 1` 未知态时，同样禁止裸杀。

---

## 4. 通用语义增强管线（异步、非阻塞、零私有耦合）

### 4.1 `ProjectEnricher`
- 与 `ProjectKey` 解耦保持一致：从树有效 `cwd` 向上先找 `.git`，再找最近包清单（`package.json` / `Cargo.toml` / `go.mod` / `pyproject.toml` / `Package.swift`）；
- 提取 `displayName`（优先仓库根目录名，兼顾多包可读性）、直接读取 `.git/HEAD` 获取分支名、读取 `package.json` `scripts` keys，并判定是否位于 `config.ownership.projectRoots` 内（`isOwnProject`）。
- 注意：**`isOwnProject` 与 Caddy 路由命中仅作为展示增强与优先级排序依据，不能凌驾于第 3 节的 `.app`/宿主前置保护之上**。

### 4.2 `LogoEnricher`（纯数据描述，UI 侧渲染图像）
`LoftCore` 不依赖 `AppKit`，`LogoEnricher` 仅计算 `LogoDescriptor`（`Sendable`）：
1. `.customFile(path, mtime)`：来自 `services.json` 的 `logoPath`；
2. `.projectAsset(path, mtime)`：在项目根目录按顺序探测 `logo.{png,icns,jpg,webp}`、`assets/logo.{png,icns,jpg,webp}`、`assets/brand/icon*.{png,icns}`、`assets/icon.{png,icns}`、`public/logo.{png,ico}`、`public/favicon.{png,ico}`、`app/icon.{png,icns}`；
3. `.appBundle(bundlePath)`：桌面 `.app` 交由 UI 侧通过 `NSWorkspace.shared.icon(forFile:)` 获取；
4. `.runtimeBadge(kind)`：根据命令与清单判定 `bun` / `node` / `vite` / `nextjs` / `cloudflare` / `python` / `go` / `rust` / `caddy` / `generic`。

### 4.3 `OriginEnricher`
沿着 `TreeRoot` 向上遍历完整祖先链（最多 12 跳，仅作溯源标签展示）：
- 命中 `config.ownership.codingAgents`（如 `Antigravity`、`Cursor`、`Claude`、`Codex`）→ `.codingAgent(name)`；
- 命中 `config.ownership.launchers` 中**排除 `codingAgents` 后**的终端/IDE/Shell（如 `Kaku`、`Terminal`、`iTerm2`、`Ghostty`、`Warp`、`Alacritty`、`Code`、`Herdr`、`tmux`、`zsh`、`bash`、`fish`）→ `.terminal(name)`；
- 命中 `LaunchAgent` → `.launchd(label)`；
- 命中 `nonLauncherAppBundle` → `.app(name)`；
- `LaunchdInspector` 可用且不在 `launchctl` 的 `ppid == 1` → `.orphan`；
- 其余（含 `launchdStateUnknown`）→ `.unknown`。

### 4.4 `CaddyEnricher`（纯只读静态路由发现）
仅在 `caddy.enabled == true` 时在后台异步任务中请求 `caddy.adminURL`（默认 `http://127.0.0.1:2019`）：
1. **服务器与 TLS 证据**：请求 `GET /config/apps/http/servers`，检查各 server 的 `listen` 端口与 `tls_connection_policies` / `automatic_https`，核对本机 `caddy` 进程实际监听状态，将路由协议标记为 `https`、`http` 或 `unverified`；
2. **嵌套路由递归提取**：沿 `routes[].handle` / `subroute` 向下传递累积 `match[].host`，在 `handler == "reverse_proxy"` 中解析 `upstreams[].dial`：仅当目标地址属于本机回环（`127.0.0.1`、`localhost`、`::1`、`[::1]` 或 `:port`）时标记 `scope = .local` 并与本地端口关联；远程 upstream 标记为 `.remote`，绝不误匹配本机同端口号进程；
3. **只读健康状态**：记录 `isReachable`、`lastSuccessAt`、`routeCount`、`error`；**无任何写入、重载或重启操作**。

---

## 5. 异常侦测与连续有效闲置防抖（`AlertEvaluator`）

### 5.1 采样质量、历史连续性与冷启动 CLI 契约

为了杜绝“缺失 CPU（`cpuPercent == nil`）的空白采样或休眠跨度被计作连续闲置”漏洞，制定严格连续性规则：

- **有效样本连续性约束**：
  - 当一棵 `ProcessTree` 中**任意成员节点出现 `cpuPercent == nil`**（例如该树刚启动新子进程如新 MLX worker 首次入列尚未产出 CPU 增量），或当前扫描距离上次扫描**超过 `2 × 期望采样间隔`（或检测到系统休眠唤醒时间跳变）**时，**整棵树的连续统计状态必须断档重置**：
    - `sustainedHighCPU` 累计时长归零；
    - `agentIdle` 连续有效闲置计数/起算时间重置（等待下一轮全部节点产出有效 CPU 样本后重新起算，绝不把未知负载算作闲置！）；
  - 当且仅当自起算起**连续采样无断档、全节点 CPU 均有有效读数且树总 CPU `< 2.0%`**，同时**树的成员集合未发生结构性新节点加入**，累计有效闲置时长达到 `agentIdleWarnMinutes`（默认 `240 min`）时，才标记为 `agentIdle`。
- **`Loft.app` 在线 vs 离线（冷启动 CLI）**：
  - **在线时**：CLI 通过 `loft.sock` 读取 `Loft.app` 内存中持续记录的时序状态，得到真实 `sustainedHighCPU` 与连续 `agentIdle` 结果；
  - **离线时（冷启动 CLI）**：
    - `highMemory`（达到当前阈值时带 `snapshotOnly: true` 瞬时标记）、`portConflict` 可即时报告；
    - `sustainedHighCPU`（需 `>= 30s` 连续历史）与 `agentIdle`（需 `>= 4h` 连续实测闲置）：即使传入 `--sample 2` 也只能得到 1 次 2 秒 CPU 增量（可用于显示实时 CPU%），**这两项历史规则在离线单次或短采样下统一标为 `insufficientHistory`，绝不误报！**；
    - `caddyUnreachable`：离线单次请求失败标为 `instantUnreachable`（不同于在线模式连续 2 次失败的防抖告警）；
    - `loft clean --agent-idle`：离线时默认拒绝执行（退出码 `2` `INSUFFICIENT_HISTORY`），除非用户显式传入 `--by-uptime` 改按“树根实际启动运行时间（uptime）`>= threshold`”筛选，并在执行前逐棵子树再次复核条件。

### 5.2 异常规则全表（全部以单棵 `ProcessTree` 或独立资源为粒度）

| 异常类型 | 计算粒度 | 触发条件（来自 `config.alerts`） | 防抖 / 状态机 |
| --- | --- | --- | --- |
| **`highMemory`** | **单棵 `ProcessTree`** | `tree.totalFootprintBytes >= memoryWarnMB * 1024 * 1024`（warn）或 `>= memoryCriticalMB * 1024 * 1024`（critical） | 在线连续 `2` 次有效采样触发；离线仅输出瞬时状态 |
| **`sustainedHighCPU`** | **单棵 `ProcessTree`** | 连续有效采样中 `tree.totalCPUPercent >= cpuWarnPercent`（默认 `80%`）累计满 `cpuSustainedSec`（默认 `30s`） | 任意回落、缺失采样或时间跳变即清零重置 |
| **`agentIdle`** | **单棵 `ProcessTree`**（仅限 `My Projects & Dev` 且 `originKind == .codingAgent`） | 无断档有效采样下连续全节点 CPU `< 2.0%` 达 `agentIdleWarnMinutes`（默认 `240 min`） | 新子进程加入、CPU `>= 2.0%`、休眠或采样断档立即重置起算点 |
| **`portConflict`** | **服务绑定端口** | `services.json` 服务声明的 `expectedPorts` 中任意端口正被无关进程监听 | 即时触发（`critical`） |
| **`caddyUnreachable`** | **Caddy Admin API** | `caddy.enabled == true` 且在线连续 `2` 次探测不可达 | 单次失败仅记录诊断态，连续 `2` 次告警 |
