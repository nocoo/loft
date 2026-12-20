# 01 · 项目概述、设计原则与系统架构

> 状态：`v0.1-reviewed`（2026-12-17，已完成 3 轮 Review 终审收敛）

---

## 1. 背景与核心痛点

在本地多项目并行开发的 macOS 工作流中（尤其同时使用 Bun、Node.js、Next.js、Vite、Cloudflare `workerd`、Go、Python MLX worker 与 Coding Agent），长期存在四个典型痛点：

1. **“野端口”与隐形资源黑洞**：
   很多服务表面上只是一个 `bun run dev`，背后却拉起多层异构子进程树——例如主控 `bun` 自身仅占约 `165 MB` 物理内存，但由它拉起的多个 Python MLX worker 和 Vite 子进程合计可吞掉 `27 GB` 内存。传统 `lsof` 或单 PID 端口工具只看得到监听端口的叶子进程或父进程，既算不清整棵树的真实资源消耗，只杀父 PID 还会留下孤儿进程继续占端口和内存。
2. **Coding Agent 遗留残留**：
   由终端或 Coding Agent（如 Antigravity、Cursor、Claude、Codex）拉起的开发服务器在任务结束后往往忘记关闭，在后台空转十几个小时甚至数天，持续占用数 GB 至数十 GB 内存与本地端口。
3. **半常驻服务的“中间态尴尬”**：
   存在一类高频使用但又不到写进 `LaunchAgent` 程度的本地服务（如本地代理 + Dashboard 组合）：不想每次手动去终端开一个 Tab 记住路径敲启动命令，但又希望能一键启动、一键停止、查看日志，并在需要长期保活时能平滑转正为 `LaunchAgent`。
4. **“管理后台”自身不能成为资源负担**：
   用 Electron、浏览器标签页或再常驻一个 Node/Bun Web Server 来管理本地开发进程，本身就会额外吃掉数百 MB 内存并引入端口依赖。管理工具必须极度轻量、原生且零运行时外部依赖。

---

## 2. 产品定位与非目标

### 2.1 产品定位

**Loft** 是一款**通用、极低开销的 macOS 原生端口监控、资源异常侦测与轻量服务启停器**，包含两个共享同一内核的双生形态：

- **`Loft.app`**（可执行体名称 `LoftApp`）：macOS 14+ 原生菜单栏应用（`NSStatusItem` + 无边框毛玻璃悬浮面板 + 按需展开的统一标题栏独立主窗口）。
- **`loft`**（可执行体名称 `loft`）：零依赖原生命令行工具（支持人类表格输出、`--json` 机器协议与 `--skill` 内置 Agent 手册）。

### 2.2 核心设计原则（不可违背的边界）

| 原则 | 说明 |
| --- | --- |
| **1. 通用底座，零私有耦合** | 不在代码或默认规则中硬编码任何私有仓库名、私有项目清单或私有配置文件格式（例如不耦合 `registry.json`）。任何 macOS 开发者开箱即用。 |
| **2. 以监听端口为第一入口** | 全机扫描以“用户态监听 TCP 端口”为入口，顺藤摸瓜还原整棵进程树与资源开销；再单独合流用户已注册服务（`services.json`）及系统用户态 `LaunchAgent` 清单，使已停止或无监听端口的服务依然可见。 |
| **3. 全量可见 + 自有项目语义强化** | 不盲目过滤掉 Node、Go、桌面 App 或第三方监听端口，而是全量可观测、合理分区；同时通过可配置的 `projectRoots`、Git/Manifest 探测、Logo 自动发现与 Caddy Admin API，把“开发者自己的项目”排在前面并赋予完整上下文。 |
| **4. 双模式服务托管** | 同时支持 **Mode A（Loft 轻量进程组托管）** 与 **Mode B（macOS `LaunchAgent` 托管）**，并支持一键可回滚互转（`promote` / `demote`）。 |
| **5. 极低自身资源消耗** | 纯 Darwin 内核 API 采集（避免高频 fork `ps`/`lsof`），同步扫描预算与异步增强解耦，绝不驻留重量级运行时。 |

### 2.3 明确的非目标（Out of Scope）

- **只读对接 Caddy，不做反向代理或配置写入**：不与 Caddy 竞争域名路由职责，也不通过 Admin API 修改 Caddy 配置或执行 `brew services restart`；仅**只读**请求本机 Caddy 标准 Admin API（默认 `http://127.0.0.1:2019`）做健康监控与动态 `域名 ↔ 本地端口` 反查。
- **不监控或控制无关宿主机工具**：不纳管、不监控 `herdr` 等外部会话编排器（仅在祖先链边界识别时将 `herdr` 视为常见终端/启动器边界，不接入其协议或健康状态）。
- **不做重型系统监视器**：不采集硬件温度、磁盘 I/O、Wi-Fi/蓝牙驱动日志或系统级全盘诊断（这些属于系统诊断工具如 Owl 的职责）。
- **不支持非 macOS 平台**：深度使用 Darwin `libproc`、`sysctl` 与 `launchctl`，专注 macOS 14+ 原生体验。

---

## 3. 同类开源项目调研与架构借鉴

设计前系统调研并精读了 GitHub 上代表性 macOS 端口/进程管理项目的核心实现，取其精华并补齐短板：

| 参考项目 | 语言 | 值得借鉴的核心实现 | 存在短板（Loft 的改进方向） |
| --- | --- | --- | --- |
| **`SonghaiFan/leftopen`** | Swift | 1. 按“启动源约束”分类（`PortCategory.swift`），不靠二进制名猜；<br>2. `launchctl list` + `launchctl print` 区分真 `LaunchAgent` 与 `ppid == 1` 孤儿；<br>3. `CloseService.swift` 发信号前做 `(pid, uid, executablePath, startTime)` TOCTOU 校验 + `ForceCloseOffer` 两段式强杀。 | 单 PID/单端口视图，不做异构进程树与项目聚合；无物理内存/CPU 汇总；无自有服务启停托管。 |
| **`productdevbook/port-killer`** | Swift | 1. `sysctl(KERN_PROCARGS2)` 零 fork 读取 argv；<br>2. `proc_pidinfo(PROC_PIDVNODEPATHINFO)` 读取 CWD；<br>3. 实测揭示长驻循环调用 `Process`/`Pipe` 未包 `autoreleasepool` 会导致严重 ObjC 对象内存泄漏。 | 分类靠进程名关键词硬匹配，无法分辨“自有项目”与“App 内嵌运行时”；无 `launchd` 管理；仍高频调用 `lsof`。 |
| **`juansebsol/port-radar-mac`** | Swift | `kinfo_proc` 精确读取 `p_starttime`；从 `cwd` 向上回溯 `.git` 与包清单推断项目根和框架。 | 单 PID 视角，无进程树级联清理与服务托管。 |
| **`gupsammy/PortKiller`** | Rust | 终止前二次核验监听状态；区分 `brew services` 与常规开发端口。 | 固定端口段扫描，不支持全机异常侦测与自由配置。 |
| **`vercel-labs/portless`** | TS | 用稳定本地域名替代记忆端口号的心智模型。 | 自己另起代理层；在已有 Caddy 的机器上属重复造轮子，Loft 直接只读对接 Caddy Admin API 即可。 |

---

## 4. 总体分层架构

```text
┌─────────────────────────────────────────────────────────────────────────┐
│                          Presentation & CLI                             │
│  ┌───────────────────────────────┐  ┌────────────────────────────────┐  │
│  │ Loft.app (`LoftApp` SwiftUI)  │  │ loft CLI (LoftCLI)             │  │
│  │ • NSStatusItem 菜单栏胶囊     │  │ • ls / inspect / alerts        │  │
│  │ • 无边框毛玻璃面板实时看板    │  │ • stop / kill / clean          │  │
│  │ • 统一无边框主工作台（⌘1–⌘5） │  │ • start/save/promote/demote    │  │
│  │ • LoftViewModel (@Observable) │  │ • config / caddy / --skill     │  └───────────────────────────────┘  └───────────────┬────────────────┘  │
└──────────────────┬──────────────────────────────────┼───────────────────┘
                   │          Unix Domain Socket      │ (App 在线时协同控制
                   │     ($LOFT_CONFIG_DIR/loft.sock) │  离线时直接调 LoftCore)
┌──────────────────▼──────────────────────────────────▼───────────────────┐
│                         LoftCore (Shared Library)                       │
│                                                                         │
│  ┌─── Control & Persistence ──────────────────────────────────────────┐ │
│  │ • SafeTerminator (单节点精确校验 + ForceCloseToken + 整树/单子PID)  │ │
│  │ • ManagedProcessRunner (Mode A: posix_spawn + PGID + 文件日志追踪)  │ │
│  │ • LaunchAgentManager (Mode B: 状态快照事务 + plist + launchctl)    │ │
│  │ • FileLock + ConfigStore / ServiceStore (跨进程互斥 + 原子落盘)     │ │
│  └────────────────────────────────────────────────────────────────────┘ │
│                                                                         │
│  ┌─── Enrichment & Alerting (Async / Non-blocking) ───────────────────┐ │
│  │ • ProjectEnricher (.git 根优先 / manifest / projectRoots 标记)      │ │
│  │ • LogoEnricher (纯数据缓存路径+mtime；UI 侧生成 NSImage)           │ │
│  │ • OriginEnricher (祖先链启动源: Agent / Terminal / launchd / 孤儿) │ │
│  │ • CaddyClient (127.0.0.1:2019 只读动态路由反查 + 健康状态)         │ │
│  │ • AlertEvaluator (基于时序采样历史的内存/CPU/Agent闲置/冲突防抖)    │ │
│  └────────────────────────────────────────────────────────────────────┘ │
│                                                                         │
│  ┌─── Scanning & Grouping (Sync Kernel Budget) ───────────────────────┐ │
│  │ • DarwinProcessScanner (libproc + sysctl 零 fork 采集与覆盖度标记)  │ │
│  │ • LaunchdInspector (launchctl list/print 独立快照 + 目录 FSEvent)   │ │
│  │ • ProcessTreeBuilder (所有权唯一归属树 + (ProjectKey, Section)聚合)│ │
│  └────────────────────────────────────────────────────────────────────┘ │
└─────────────────────────────────────────────────────────────────────────┘
```

---

## 5. 技术栈决策（ADR）与性能预算

### 5.1 技术选型决议

| 维度 | 决策 | 理由 |
| --- | --- | --- |
| **语言与标准** | **Swift 6**（Strict Concurrency） | 原生调用 Darwin C API 零桥接成本，内存安全与并发模型成熟，本机已具备 Swift 6.4+ 工具链。所有跨 Actor 传递模型实现 `Sendable` 不可变值类型。 |
| **UI 框架** | **AppKit（`NSStatusItem` / 窗口生命周期）+ SwiftUI（内容视图）** | 规避纯 SwiftUI `MenuBarExtra` 在复杂弹窗、快捷键、焦点管理与独立窗口切换上的局限；符合严格 MVVM。`LoftCore` 不依赖 `AppKit`（保持纯 `Foundation` + `Darwin`），图标由 `Loft` UI 侧根据 `LogoAsset` 渲染为 `NSImage`。 |
| **产物命名与大小写安全** | App 可执行产物命名为 **`LoftApp`**，打包为 **`Loft.app/Contents/MacOS/LoftApp`**；CLI 产物命名为 **`loft`**，放入 **`Loft.app/Contents/MacOS/loft`** | macOS 默认 APFS 为大小写不敏感（Case-insensitive），若 App 与 CLI 同名 `Loft`/`loft` 会在 `.build/release/` 与 `Contents/MacOS/` 发生覆盖冲突。拆分命名彻底杜绝冲突。 |
| **构建与依赖** | **Swift Package Manager（SPM），零第三方 Swift 包依赖** | 极致可控的二进制体积、零供应链风险、快速编译与简单打包，对标本机成熟 Swift 工具实践。 |
| **最低系统版本** | **macOS 14.0+（Sonoma 及以上）** | 可直接使用 `@Observable` 宏与现代 SwiftUI 性能特性。 |
| **沙盒策略** | **不启用 App Sandbox** | `proc_pidinfo`、`proc_pidfdinfo`、`proc_pid_rusage`、`sysctl(KERN_PROCARGS2)` 及向外部开发进程发送 `SIGTERM`/`launchctl` 均被 App Sandbox 禁止（返回 `EPERM`）；采用开发者签名 + 公证直发（`.app` / DMG）。 |

### 5.2 自身资源与性能预算（剥离外部 I/O 独立考核）

将“纯 Darwin 内核采集”与“异步外部增强/网络超时”解耦后，设定以下可独立压测的性能预算：

| 指标 | 目标预算 | 保障手段 |
| --- | --- | --- |
| **App 常驻物理内存（`phys_footprint`）** | **< 30 MB**（菜单栏面板与主窗口均关闭空闲态） | 零重型运行时；面板与主窗口关闭时均立即置空 `contentViewController = nil` 卸载 SwiftUI 视图树并清空缩略图缓存；Logo 缩略图在 UI 侧按 `64×64` `CGContext` 降采样缓存且设 LRU 上限（最多 32 张）；日志内存缓冲受行数与字节双重封顶。 |
| **后台空闲 CPU 占比** | **< 0.3%** | 菜单栏面板与主窗口均关闭时采用 `8s` 低频采样，按需仅对目标进程集调用 `proc_pidpath` 并跳过非目标进程的参数与 CWD；禁止同时存在多个并发扫描任务（In-flight single-flight 互斥）。 |
| **纯 Darwin 内核单次扫描耗时** | **< 15 ms**（Release 构建，典型 400–600 进程系统） | 仅涵盖 `DarwinProcessScanner` 4 步系统调用（不含 Caddy HTTP、不含 `launchctl` 外部命令）；Caddy（`500ms` 超时）与 `launchctl` 均在独立异步缓存中刷新，**绝不阻塞主扫描路径**。 |
| **CLI 冷启动输出（本地缓存/纯内核态）** | **< 50 ms**（`loft --skill` / `loft ls --no-caddy`） | 原生编译 Mach-O 二进制，`--skill` 编译期嵌入常量；`loft ls` 对 Caddy 与 `launchctl` 采用缓存/可配置短超时并行拉取，不拖慢核心进程扫描。 |
