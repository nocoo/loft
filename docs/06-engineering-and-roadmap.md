# 06 · 工程结构、质量体系与分阶段实施计划

> 状态：`v0.1-reviewed`（2026-12-17，已完成 3 轮 Review 终审收敛）

---

## 1. SPM 工程结构（`Package.swift`）

采用单仓库多产物（Multi-target Swift Package），**零第三方包依赖**，要求 macOS 14+ 与 Swift 6.0+（`LoftCore` 仅依赖 `Foundation` 与 `Darwin`，不引入 `AppKit`）。

为避免大小写不敏感 APFS 文件系统下的产物命名碰撞，**App 可执行产物命名 `LoftApp`（显式指定 SPM `path: "Sources/LoftApp"`），CLI 可执行产物命名 `loft`**：

```text
loft/
├── Package.swift                  # 定义 LoftCore (library), LoftApp (executable App), loft (executable CLI)
├── AGENTS.md                      # 仓库约束、门禁命令与测试隔离规范
├── README.md / docs/README.en.md  # 中英文项目文档
├── docs/                          # 本系列编号架构与设计文档
├── Sources/
│   ├── LoftCore/
│   │   ├── Models/
│   │   │   ├── ProcessModels.swift       # RawProcessInfo, ListeningSocket, ProcessNode, ProcessTree, ScanCoverage
│   │   │   ├── ServiceGroup.swift        # ServiceGroup, ServiceSection, ProjectInfo, OriginInfo, LogoDescriptor
│   │   │   ├── AlertModels.swift         # AlertItem, AlertSeverity, AlertRuleConfig
│   │   │   ├── ServiceDefinition.swift   # ServiceDefinition, ServiceMode, ServiceRuntimeState, RuntimePidState
│   │   │   └── LoftConfig.swift          # LoftConfig 及各子配置结构体
│   │   ├── Scanner/
│   │   │   ├── DarwinProcessScanner.swift # libproc + sysctl 原生系统调用封装 + 覆盖度跟踪
│   │   │   ├── LaunchdInspector.swift    # launchctl list/print 异步快照 + LaunchAgents FSEvent
│   │   │   ├── ScanCoordinator.swift     # single-flight 扫描调度、generation 控制与时序采样历史
│   │   │   └── ProcessTreeBuilder.swift  # 边界先行、唯一所有权归属与 (ProjectKey, Section) 两级聚合
│   │   ├── Enrichment/
│   │   │   ├── ProjectEnricher.swift     # .git 根优先 / manifest / projectRoots 识别
│   │   │   ├── LogoEnricher.swift        # LogoDescriptor 路径发现（不引入 AppKit）
│   │   │   ├── OriginEnricher.swift      # 祖先链启动源识别
│   │   │   ├── CaddyClient.swift         # Caddy Admin API 只读客户端与路由解析
│   │   │   └── AlertEvaluator.swift      # 基于有效连续采样历史的内存/CPU/Agent闲置/冲突防抖
│   │   ├── Control/
│   │   │   ├── FileLock.swift            # 跨进程 flock 锁 (registry/service/app/tokens + 全局 launchd 锁)
│   │   │   ├── SafeTerminator.swift      # ClosePlan, TOCTOU, ForceCloseToken, 逐节点与唯一叶子 --single-pid 终止
│   │   │   ├── ShellPathResolver.swift   # Login shell PATH 探测与覆盖解析
│   │   │   ├── ManagedProcessRunner.swift # Mode A starting 占位、posix_spawn + 文件直写与 tail 追踪
│   │   │   ├── LaunchAgentManager.swift  # Mode B plist 生成/校验、launchctl 控制与可恢复过渡状态机
│   │   │   └── ControlSocket.swift       # Unix Domain Socket 服务端/客户端 (≤103B sun_path 检查)
│   │   ├── Config/
│   │   │   ├── ConfigPaths.swift         # --config-dir > LOFT_CONFIG_DIR > 默认路径 + 全局 launchd 锁路径
│   │   │   ├── ConfigStore.swift         # config.json 受锁原子读写、版本保护与损坏备份恢复
│   │   │   └── ServiceStore.swift        # services.json 受锁原子读写、版本保护与损坏备份恢复
│   │   └── Skill/
│   │       └── EmbeddedSkill.swift       # 编译期嵌入 `loft --skill` 手册与 JSON Schema
│   ├── LoftApp/                          # macOS 菜单栏与统一主工作台 App (target: LoftApp, MVVM)
│   │   ├── AppDelegate.swift
│   │   ├── LoftApp.swift
│   │   ├── Design/
│   │   │   ├── LoftPalette.swift         # Mineral Slate & Sea-Jade 调色板、WindowMaterial 与微动效修饰器
│   │   │   ├── LoftControls.swift        # 自定义按钮、Toggle、带计数分段选择器、下拉菜单、步进器与搜索框
│   │   │   ├── LoftSections.swift        # PageHeader、PreferenceGroup/Row、StatusPill、GroupIconView
│   │   │   ├── LoftTelemetryTrends.swift # 交互式 Bezier 时序趋势图与 SignalFieldView 动态背景波形
│   │   │   └── ProcessGroupRowView.swift # 共享进程/服务行、展开树唯一叶子单杀与强杀倒计时
│   │   ├── MenuBar/
│   │   │   ├── MenuBarPanelController.swift # 无边框 .nonactivatingPanel 与关闭即卸载宿主视图树
│   │   │   └── MenuBarPanelView.swift    # 菜单栏毛玻璃实时看板视图
│   │   ├── Services/
│   │   │   ├── LogoImageCache.swift      # 64×64 CGContext 降采样缩略图与 32 项 LRU 缓存
│   │   │   └── LoginItemReconciler.swift # SMAppService.mainApp.status 对账
│   │   ├── ViewModels/
│   │   │   └── LoftViewModel.swift
│   │   └── Window/
│   │       ├── MainWindowController.swift   # 统一透明标题栏窗口生命周期与激活策略切换
│   │       ├── MainWindowRootView.swift     # 毛玻璃侧边栏（⌘1–⌘5）与底部悬浮通知条
│   │       ├── PortsPageView.swift          # 全量端口台账与遥测趋势页
│   │       ├── ServicesPageView.swift       # 双栏托管服务控制台
│   │       ├── ServiceLogConsoleView.swift  # 实时文件追踪日志终端
│   │       ├── ServiceFormSheets.swift      # 服务保存/新增与 Mode A ↔ B 预览确认弹窗
│   │       ├── CaddyPageView.swift          # Caddy 只读路由与上游在线状态页
│   │       ├── SettingsPageView.swift       # 四段式偏好设置页
│   │       └── AboutPageView.swift          # 动态波形关于与诊断页
│   └── LoftCLI/                          # 零依赖命令行入口 (target: loft)
│       ├── main.swift
│       ├── CommandRouter.swift
│       ├── TargetResolver.swift          # id:/port:/pid: 严格消歧解析
│       ├── OutputFormatter.swift         # 紧凑表格 + JSON 信封 + NDJSON 帧
│       └── Commands/                     # ls, inspect, alerts, stop, kill, clean, service, caddy, config, doctor
├── Tests/
│   ├── LoftCoreTests/                    # L1 单元测试（全 Protocol Mock 隔离）
│   ├── LoftIntegrationTests/             # L3 集成测试（真实本地端口/Socket/文件锁/Caddy 桩）
│   └── LoftE2ETests/                     # L4 CLI 子进程 E2E（消费 B1 构建的 loft 二进制）
└── scripts/
    ├── build.sh                          # 构建 arm64 Release（-Osize + dead_strip + strip）并组装 Loft.app
    ├── install.sh                        # renamex_np 原子替换安装 /Applications/Loft.app
    ├── make-icon.swift                   # CoreGraphics 矢量渲染 + 去重 JPEG2000/PNG 直编 AppIcon.icns
    └── package-release.sh                # 签名并生成 DMG + ditto ZIP + SHA256SUMS.txt（< 10 MB 门禁）
```

---

## 2. 可测试性设计（依赖注入边界）

严禁在单元测试中向真实随机系统进程发送信号或写用户真实 `~/Library/LaunchAgents`。`LoftCore` 所有副作用均抽象为可注入协议：

| 协议边界 | 生产实现 | 测试实现 |
| --- | --- | --- |
| `ProcessSnapshotProvider` | `DarwinProcessScanner` | 构造多语言树、listening IDE + 双会话、shell 包装 LaunchAgent、同树双端口、sibling Mode A、`.app` 路由撞车等内存 Fixture |
| `SignalDispatching` | `Darwin.kill` / 节点轮询 | 记录逐节点 `(pid, signal)` 调用序列（验证不发 `-pgid`），模拟延迟退出、PID 复用与端口抢占 |
| `LaunchctlExecuting` | `/bin/launchctl` | 内存模拟 `launchctl list` / `print`（含字典 `KeepAlive`、`.unavailable` 状态）/ `bootstrap` / `bootout` 失败与恢复 |
| `CaddyTransport` | `URLSession` (`127.0.0.1:2019`) | 嵌套 `subroute`、混合 HTTP/HTTPS、远程 upstream、断连/超时 JSON Fixture |
| `FileSystemProviding` | `FileManager` + `FileLock` | 基于 `/tmp/loft-test-*` 短路径的临时沙箱（满足 `sun_path ≤ 103` 字节）及模拟写盘中断/未来版本号/损坏 JSON |
| `ClockProviding` | `ContinuousClock` / `mach_absolute_time` | 可控单调时钟推进（测试 30s 持续 CPU、4h 有效连续闲置、新子进程加入重置、采样断档重置、120s Token 过期） |

---

## 3. 测试分层与质量门禁（对齐 `system1-quality`）

1. **L1 · 单元测试（`swift test --filter LoftCoreTests`）**：
   - `DarwinProcessScanner` 边界：`proc_listallpids` 缓冲扩容与截断标记、半截 FD 过滤、`KERN_PROCARGS2` 严格边界解析（不溢出读到 `environ`）、同 UID 受限句柄与 `ScanCoverage` 标记、采集后身份再核验；
   - `ProcessTreeBuilder`：向上防爬到 `LoftApp` / 兄弟 Mode A 隔离、监听 IDE 自身与下属会话隔离、shell 包装 `LaunchAgent` 不进 Dev、`.git` 优先 Monorepo 聚合、反转枚举顺序稳定性、五级互斥真值表（`magpie` 路由不进 Dev、非缺失误判孤儿、`LaunchAgent` 字典保活识别）；
   - `AlertEvaluator`：连续 2 次高内存、30s 连续高 CPU 防抖、休眠跳变重置、新子进程入树及长采样间隔中断 `agentIdle`；
   - `SafeTerminator`：逐节点验证（共享 PGID 不误杀兄弟）、唯一叶子 `--single-pid` 不杀父进程且不触碰 Mode B `bootout`、TOCTOU 拦截、`ForceCloseToken` 120s 过期/原子抢占单次消费、监听已死但 worker 仍活凭令牌强杀、及 `PORT_REASSIGNED` 拒杀；
   - `Socket` / 崩溃恢复与对账测试：模拟 `Socket` 发送后断连的只读 `request.status`（`pending`/`completed`/`unknown`）处理、死 `loft.sock` 在 `app.lock` 下的安全回收、跨 profile 过渡崩溃后的所有权核验与 `demote` 未清理 plist 阻止重复启动测试。
2. **L2 / L3 / L4 · 集成与端到端门禁（对齐 `base-ci` 12 槽位）**：
   - `L2: Runtime`：标记 `na`（非 Cloudflare Worker 项目）；
   - `L3: Integration`（`swift test --filter LoftIntegrationTests`）：在短路径临时目录与临时回环端口下验证真实 `DarwinProcessScanner`、`SafeTerminator`、`FileLock`、`ControlSocket`、`CaddyClient` 与 `ManagedProcessRunner` 边界；
   - `L4: E2E`（`LOFT_BIN=<B1产物> swift test --filter LoftE2ETests`）：复用 `B1: Build` 上传的 `loft` 编译产物在 `/tmp/loft-e2e-*` 下端到端执行 CLI 旅程（`--skill`、`schema`、`config`、`ls/inspect/alerts/stop/kill`、`add/start/logs/stop/promote/rm` 与退出码 `0–5`），禁止在 `L4` 重复构建；
   - `P1: Package`（`scripts/build.sh --prebuilt-dir <B1产物> --no-sign`）：复用 `B1` 产物组装 `Loft.app` 并验证 `CFBundleExecutable == LoftApp` 与 `loft --skill` 冒烟。
3. **本机只读烟测（本地开发可选验证，不作为通用 CI 强依赖）**：
   - 在开发者本机 Release 编译模式下单独压测 `DarwinProcessScanner` 纯内核采集耗时（`< 15 ms`），并与异步 Caddy 路由增强后的 `loft ls --json` 端到端输出分开统计与验收。

---

## 4. 打包与分发（`scripts/`）

- **`scripts/build.sh`**：
  1. 执行 `swift build -c release --product LoftApp` 与 `swift build -c release --product loft`（验证大小写不敏感 APFS 卷下两个产物共存无冲突）；
  2. 组装 `build/release/Loft.app`：`Info.plist` 设置 `CFBundleExecutable = LoftApp` 与 `LSUIElement = true`（默认隐藏 Dock 图标，打开主窗口时按需切换激活策略 `NSApp.setActivationPolicy(.regular)`）；
  3. 拷贝 `LoftApp` 与 `loft` 至 `Loft.app/Contents/MacOS/`；
  4. 可选代码签名（`--sign "<identity>"`）并在打包后冒烟验证启动 `Loft.app`、验证 CLI 软链安装与 `Contents/MacOS/loft --skill`。
- **`scripts/package-release.sh` & `scripts/install.sh`**：仅支持 Apple Silicon `arm64`，执行 `strip` 与矢量直编 `AppIcon.icns`，校验包体 `< 10 MB`，签名输出 `Loft-v<version>-macos-arm64.{dmg,zip}` 与 `SHA256SUMS.txt`，并支持 `renamex_np(RENAME_SWAP)` 原子本地安装。

---

## 5. 分阶段实施路线图

| 阶段 | 核心交付 | 验收标准（Exit Criteria） |
| --- | --- | --- |
| **Phase 1：底座与 CLI MVP** | `Package.swift`、`FileLock`、`LoftCore`（`DarwinProcessScanner`、`LaunchdInspector` 只读清单、`ScanCoordinator`、`ProcessTreeBuilder`、四大 `Enricher`、`AlertEvaluator`、`SafeTerminator`、`ConfigStore`、只读 `ServiceStore` 读入、`EmbeddedSkill`）与 `loft` CLI（`ls`/`inspect`/`alerts`/`stop`/`kill`/`clean`/`caddy`/`config`/`doctor`/`schema`/`--skill`） | 1. Phase 1 范围全部 L1 单测与 L2 CLI E2E 测试通过（退出码 `0–4` 与 `ForceCloseToken` 闭环验证）；<br>2. Release 构建下纯 Darwin 扫描 `< 15 ms`；异步增强下本机 `loft ls --json` 正常聚合并展示 Caddy URL。 |
| **Phase 2：双模式服务托管与协同** | `ServiceStore` 写操作（`add/save/rm`）与事务日志、Mode A（`ManagedProcessRunner` + `starting` 占位 + `ShellPathResolver` + 文件日志直写）、Mode B（全局 `launchd` 锁 + `LaunchAgentManager` + `promote`/`demote` 恢复事务）、`ControlSocket`（`loft.sock` 协同与 `requestId` 幂等）、CLI 全量托管命令 | 1. 跑通完整 L2 Phase 2 测试（含退出码 `5` `PORT_CONFLICT`、`add --` 透传、`save` → `stop` → `start` → `logs` → `promote --dry-run`、并发双开与事务故障注入回滚）；<br>2. 验证 Socket 断连 `INDETERMINATE`、长输出 detach 与重启接管恢复。 |
| **Phase 3：原生菜单栏 App 与发布打包** | `LoftApp`（`NSStatusItem` 胶囊、无边框毛玻璃面板四区卡片、进程树展开与唯一叶子单杀、一键 Save Sheet、统一无边框主工作台全量台账/日志终端/Caddy 只读路由表/设置/关于页、`SMAppService` 对账、防打扰通知）、`scripts/build.sh` & `package-release.sh` | 1. 大小写不敏感磁盘构建产物 `LoftApp` 与 `loft` 共存验证通过；<br>2. App 空闲常驻 `phys_footprint < 30 MB`、空闲 CPU `< 0.3%`，整包 `< 10 MB`；<br>3. 与 `loft` CLI 通过 `loft.sock` 双向状态实时同步，成功输出可运行 `Loft.app` 与 DMG/ZIP。 |
