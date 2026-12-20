# 05 · macOS 原生界面与交互设计

> 状态：`v0.1-reviewed`（2026-12-17，已完成 3 轮 Review 终审收敛）

---

## 1. MVVM 架构分层

UI 层（`Sources/LoftApp`）严格遵循单向数据流与 MVVM：

- **App 入口与生命周期（AppKit）**：`AppDelegate` 管理 `NSStatusItem`（菜单栏胶囊与矢量 `LoftStatusIcon`）、`MenuBarPanelController`（无边框 `.nonactivatingPanel` 毛玻璃日常面板，关闭即置空 `panel.contentViewController = nil` 卸载 SwiftUI 宿主视图树）、`MainWindowController`（按需懒加载的统一透明标题栏独立工作台窗口，关闭即置空 `window.contentViewController = nil`、清空 `LogoImageCache` 并切回 `.accessory` 策略）以及菜单栏右键菜单。
- **状态协调者（`LoftViewModel`，`@Observable @MainActor`）**：
  - 持有最新不可变 `ScanSnapshot`、四区聚合列表 `sections`、活跃告警 `alerts`、60 样本时序趋势 `memoryHistoryMB`/`cpuHistoryPercent`、Caddy 只读健康状态 `caddyStatus`、搜索与排序状态；
  - 维护采样调度器：只要 **菜单栏面板打开 OR 独立主窗口可见**，均使用 `foregroundIntervalSec`（默认 `2s`）；两者均关闭后降频为 `backgroundIntervalSec`（默认 `8s`），严格 single-flight 并丢弃过期 generation；
  - 在 UI 侧持有轻量 `LogoImageCache`（根据 `LoftCore` 返回的 `LogoDescriptor` 以 `64×64` `CGContext` 降采样渲染并设 LRU 上限 `32` 张缓存 `NSImage`）；
  - 处理用户意图（`startService`、`stopGroup`、`redeemForceClose`、`killSingleLeaf`、`saveAsService`、`promoteService`、`cleanAgentIdle`）并管理局部加载态（`Stopping...`）与交互确认弹窗。
- **设计系统与 View 层（Mineral Slate & Sea-Jade Telemetry）**：纯声明式 SwiftUI 组件（`Design/LoftPalette`、`LoftControls`、`LoftSections`、`LoftTelemetryTrends`、`ProcessGroupRowView`），结合 `NSVisualEffectView` 原生毛玻璃（`.popover` / `.sidebar` / `.underWindowBackground`）与微动效反馈，仅绑定 `LoftViewModel` 的状态并派发 Intent，不包含任何 `libproc`、`FileManager` 或 `Process` 调用。

---

## 2. 菜单栏胶囊（`NSStatusItem`）

### 2.1 三种可配显示样式（`ui.menuBarFormat`）

| 模式 | 展示样式示例 | 适用偏好 |
| --- | --- | --- |
| `iconOnly` | `[Loft 图标]` | 极简菜单栏 |
| `count` | `[Loft 图标] 6` | 仅关注活跃项目/服务数 |
| `countAndMemory`（默认） | `[Loft 图标] 6 · 30.4G` | 一眼掌握服务数量与总物理内存（`footprintBytes`）消耗 |

### 2.2 告警视觉状态

- **正常态**：单色自适应模板图标（随系统浅色/深色菜单栏自动切换）；
- **警告态**（存在内存/CPU/Agent 遗留/端口冲突告警或 Caddy 连续断连告警）：图标旁附带小圆点提示（琥珀色 `warning` / 红色 `critical`），避免刺眼文字闪烁。

---

## 3. 菜单栏毛玻璃面板（日常 90% 交互，宽 `420pt` × 高 `640pt`）

```text
┌──────────────────────────────────────────────────────────┐
│ Loft   5 My Projects · 1 Service   30.4 GB  [+][⤢][⚙]  │
│ [🔍 搜索项目、端口、域名、PID 或命令...               ] │
│ ⚠ 2 项异常: Kiwy (27.1 GB) · 5 个 Agent 树闲置 > 4h    │ ← 仅异常时出现
├──────────────────────────────────────────────────────────┤
│ ▼ SERVICES (2)                                           │
│ ┌──────────────────────────────────────────────────────┐ │
│ │ [Logo] Raven       ● Loft 托管 · 1d 1h      455 MB   │ │
│ │        ↗ raven.dev.hexly.ai   :7023 :7024            │ │
│ │        4 procs · 0.0% CPU        [日志] [重启] [停止]│ │
│ ├──────────────────────────────────────────────────────┤ │
│ │ [Logo] Speedo      ○ 已停止 · Loft 托管              │ │
│ │        bun run dev · ~/.../speedo          [▶ 启动]  │ │
│ └──────────────────────────────────────────────────────┘ │
│                                                          │
│ ▼ MY PROJECTS & DEV (4) · 29.8 GB     [清理闲置 Agent(4)]│
│ ┌──────────────────────────────────────────────────────┐ │
│ │ [Logo] Kiwy  [My Project] [Antigravity·20h] 27.1 GB  │ │
│ │        ↗ kiwy.dev.hexly.ai  :7070 :37070 +3 workers  │ │
│ │        8 procs · 0.0% CPU   [展开树][收藏][目录][⏹] │ │
│ ├──────────────────────────────────────────────────────┤ │
│ │   └─ bun --watch serve (:37070)             141 MB   │ │
│ │   └─ node vite (:7070)                      518 MB [✕]│ │
│ │   └─ python mlx-audio-jev (:18185) [🔥]   20.8 GB [✕]│ │
│ │   └─ python mlx-fish-atd (:18189)          5.0 GB [✕]│ │
│ └──────────────────────────────────────────────────────┘ │
│                                                          │
│ ▶ BACKGROUND · LAUNCHD (3) · 218 MB                      │
│ ▶ OTHER PORTS · APPS & SYSTEM (14)                       │
├──────────────────────────────────────────────────────────┤
│ Caddy ● 76 routes · :443                   [打开路由表]  │
└──────────────────────────────────────────────────────────┘
```

### 3.1 关键交互细节

1. **顶部异常浮出条**：只要任意分区（包括默认折叠的 `Other Ports`）触发了 `AlertEvaluator` 规则，顶部立刻展示紧凑告警条，点击直接筛选或展开定位到对应进程树。
2. **卡片级信息密度控制**：
   - 第一行：`[24×24 Logo]` + `项目名` + `来源/模式徽章`（如 `Antigravity · 20h` / `Loft 托管` / `外部运行中` / `LaunchAgent`）+ 右对齐 **整组物理内存**（`footprintBytes` 格式化展示，超过 `memoryWarnMB` 呈琥珀色，超过 `memoryCriticalMB` 呈红色，同时标明触发告警的单树明细）；
   - 第二行：Caddy 动态反查的 `↗ https://<domain>`（仅当 Caddy 解析出本地有效协议且路由可达时显示可点击链接，未验证 TLS/远程路由展示纯文本说明）+ 端口药丸（如 `:7070`、`:37070`，全网绑定 `*:` 显示外网暴露提示图标）；
   - 第三行：树节点统计与 CPU% + 右侧高频操作（`停止` / `启动` / `展开树` / `收藏为服务`）。
3. **展开进程树与唯一叶子单杀规则**：点击`[展开树]`显示按子树分组的缩进层级列表（每行显示图标、进程简化名、端口、`footprintBytes`）。**与 `SafeTerminator` 单叶节点契约完全一致**：仅当某个子节点属于 `My Projects & Dev` 分区且是**无存活子进程的叶子节点**（非 `TreeRoot`、非 `launcherHost`、非 `LaunchAgent`）时，才在行尾显示单独 `[✕]` 按钮（例如允许单独关闭 `kiwy` 下的 `mlx-audio-jev` 叶子 worker，而不对中间协调父进程提供单杀按钮）。
4. **优雅停止反馈与令牌强杀升级**：点击停止按钮后立即变为转圈 `Stopping...`；若 `gracefulTimeoutSec`（默认 `3s`）后仍有原始锁定节点存活，行内平滑切换为红色警告态提示 `未响应 · [强制结束 (SIGKILL)]`（绑定落盘的一次性 `ForceCloseToken`，有效期 `120s`）；若原节点已退出但端口被其他进程接管，则提示“原进程已退出，端口已被其他进程占用”并禁止强杀。
5. **搜索秒筛**：在顶部搜索框键入 `7023`、`kiwy`、`dev.hexly.ai`、`mlx`、`launchd` 时，自动跨所有 4 个分区即时过滤匹配项（包括自动展开命中的折叠区）。
6. **底部 Caddy 只读状态栏**：展示 Caddy Admin API 连接状态、有效本地路由数及 443 监听灯；点击打开主窗口的 Caddy 只读路由表面板（不执行写入或重启）。

---

## 4. 独立主窗口（按需打开，不常驻）

点击菜单栏面板右上角展开按钮打开（采用统一透明标题栏 + 红黄绿信号灯对齐毛玻璃侧边栏 + `⌘1–⌘5` 快捷键切换，关闭窗口后立即卸载宿主视图树以保持极低内存）：

| 导航标签 | 核心内容 |
| --- | --- |
| **Ports（全量端口台账，`⌘1`）** | 交互式 Bezier 双曲线遥测趋势卡 + 高密度可排序表格：Port / Address / Protocol / Group / Project / Origin / Mode / Footprint / CPU / Uptime，并展示当前 `ScanCoverage`（若存在权限受限 PID 给出提示条，提供按需补充只读 `lsof` 开关） |
| **Services（服务配置与日志，`⌘2`）** | 左右分栏：左侧已注册服务列表 + 新增服务向导（选目录自动读取 `package.json` `scripts` 下拉快选）；右侧为 **运行控制 + 文件追踪实时日志终端（支持关键字过滤、自动跟随、清空显示、拷贝、打开日志文件）+ 配置编辑器 + Mode A ↔ Mode B 转换 plist 预览确认 Sheet** |
| **Caddy（只读代理与路由表，`⌘3`）** | 实时展示 Caddy Admin API 抓取的所有路由、`https`/`http`/`unverified` 协议状态、`local`/`remote` 上游类型与本机对应端口在线状态 |
| **Settings（偏好设置，`⌘4`）** | 分段管理完整配置：<br>• **General**：菜单栏格式、登录启动（同步展示 `SMAppService` 实际批准状态及“打开系统设置”快捷入口）、退出时 Mode A 策略、CLI `loft` 软链安装状态<br>• **Discovery**：`projectRoots` 目录增删、`ownLaunchdPrefixes`、`defaultLaunchdPrefix`、`launchers` 与 `codingAgents` 列表、`loginPathOverride`<br>• **Alerts & Sampling**：采样间隔、内存/CPU/Agent 闲置阈值、桌面通知与冷却时间开关<br>• **Caddy**：只读监控开关、Admin API URL、路由刷新间隔 |
| **About（关于与诊断，`⌘5`）** | `SignalFieldView` 动态波形背景、品牌矢量徽标、版本与构建架构元数据、配置/Socket/日志路径速览与核心特性摘要 |

---

## 5. 系统通知与防打扰策略

- 依赖 `UNUserNotificationCenter` 发送原生 macOS 通知（与 `owl` 一致：在完整 `.app` Bundle 下启用，SPM 无 Bundle 直跑时安全降级跳过）；
- **冷却去重**：按 `(groupKey, alertType)` 记录上次通知时间戳，在 `alerts.notifyCooldownMinutes`（默认 `30` 分钟）内不重复弹窗；
- **默认通知场景**：单树高内存达到 `critical` 级别、连续高 CPU 异常、App 亲生托管的 Mode A 服务意外非零退出（崩溃提醒；从外部接管的非亲生进程仅标状态不误报崩溃）。
