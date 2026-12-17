# 04 · `loft` CLI 规范、JSON 协议与内置 `--skill` 手册

> 状态：`v0.1-reviewed`（2026-12-17，已完成 3 轮 Review 终审收敛）

---

## 1. 定位与打包分发

`loft` CLI 与 `Loft.app` 共享同一套 `LoftCore` Swift Package，无任何外部运行时依赖（不依赖 Node/Bun/Python）。

- **产物命名与位置**（规避大小写不敏感 APFS 冲突）：
  - App 可执行产物为 `LoftApp`，CLI 可执行产物为 `loft`；
  - 打包后位于 `Loft.app/Contents/MacOS/LoftApp` 与 `Loft.app/Contents/MacOS/loft`；
  - 开发态通过 `swift build` 生成 `.build/debug/loft`（或 `release/loft`）；
  - `Loft.app` 设置页与 `loft doctor` 提供一键创建符号链接到 `/opt/homebrew/bin/loft` 或 `/usr/local/bin/loft` 的能力。
- **零外部文件依赖的 `--skill`**：
  内置操作手册在编译期直接作为 Swift 字符串常量写入 `Sources/LoftCore/Skill/EmbeddedSkill.swift`，因此无论在任何 `cwd`、只读目录或打包成单二进制后执行 `loft --skill`，都能即时稳定输出。

---

## 2. 完整命令矩阵

全局标志（在无 `--` 分隔符的子命令中任意位置有效；在 `loft add ... -- <cmd...>` 中，所有属于 `loft` 自身的标志必须放在 `--` 之前，之后原样透传给被保存的启动命令）：
- `--json`：输出稳定结构的 JSON 信封（或 NDJSON 流），禁止输出 ANSI 颜色或进度动画；
- `--config-dir <path>`：临时覆盖配置根目录（优先级高于 `LOFT_CONFIG_DIR` 环境变量）；
- `--quiet` / `-q`：仅保留关键结果或报错信息；
- `--help` / `-h`：查看命令帮助。

### 2.1 端口扫描与异常诊断

| 命令 | 参数 / 选项 | 功能说明 |
| --- | --- | --- |
| `loft ls`（别名 `ps`） | `[--mine] [--dev] [--managed] [--background] [--all] [--alerts] [--sort mem\|cpu\|port\|age] [--flat] [--no-caddy] [--sample <sec>] [--json]` | 默认展示 `Services` + `My Projects & Dev` 聚合树卡片（`--all` 含 `Other Ports`；`--flat` 展开全部监听端口明细；`--sample` 在离线态额外等待一次采样输出瞬时 CPU% 增量） |
| `loft inspect <target>` | `[--sample <sec>] [--json]` | 输出目标的完整树形拓扑、每个子进程 PID/`footprintBytes`/CPU/命令/CWD、祖先启动链、Caddy URL、`ScanCoverage` 与 `LaunchAgent` 详情 |
| `loft alerts` | `[--sample <sec>] [--json]` | 输出当前触发异常规则的对象；**若 `Loft.app` 不在线，即使传了 `--sample 2`，`sustainedHighCPU`（30s）与 `agentIdle`（4h）等需长时序历史的规则依然逐条明确标为 `insufficientHistory`，绝不误判** |

### 2.2 安全关闭与批量清理

| 命令 | 参数 / 选项 | 功能说明 |
| --- | --- | --- |
| `loft stop <target>` | `[--timeout <sec>] [--single-pid <pid>] [--dry-run] [--json]` | 执行 `SafeTerminator` 整树优雅停止（或针对选定 Dev 树内单个 verified 叶子节点 `--single-pid`）；遇 Mode B 服务（且未传 `--single-pid`）走 `launchctl bootout`；遇保护目标拒绝并返回退出码 `3`；超时仍有原锁定节点存活则返回退出码 `4` 与一次性 `forceToken` |
| `loft kill` | `--force-token <token> [<target>] [--yes] [--json]` | **以 `--force-token` 为唯一权威强制强杀入口**（取消易产生歧义的独立无令牌 `--force` 路径）：消费一次性的 120s `ForceCloseToken`（从 `$LOFT_CONFIG_DIR/tokens/` 原子认领并核销，仅作用于仍在存活的原锁定节点子集）。`<target>` 可省略；若传入仅用于与令牌保存的标签做一致核对，**豁免实时端口查找，即使原主监听端口已死只剩 worker 存活，也可凭令牌准确强杀**。无有效令牌时一律拒绝强杀。 |
| `loft clean` | `--agent-idle [duration] [--by-uptime] [--dry-run] [--yes] [--json]` | 清理 `My Projects & Dev` 中由 Coding Agent 拉起的闲置**单棵子树**（默认需 `Loft.app` 在线提供的连续实测有效闲置时长 `4h`；离线默认返回退出码 `2` `INSUFFICIENT_HISTORY`，除非显式传 `--by-uptime` 改按树根运行时间筛选）。执行前逐棵子树复核，绝不触碰 `Services`、`LaunchAgent` 与 `Other Ports` |

### 2.3 服务托管（Mode A / Mode B）

| 命令 | 参数 / 选项 | 功能说明 |
| --- | --- | --- |
| `loft start <id>` | `[--takeover] [--json]` | 启动已保存服务（Mode A 优先通过 `loft.sock` 交由 `LoftApp` 启动，不在线则由 CLI 在锁与 `starting` 占位保护下脱钩拉起；Mode B 调 `launchctl bootstrap` / `kickstart`；端口冲突返回退出码 `5`；`runningExternal` 时默认返回已运行态，传入 `--takeover` 方可停止外部进程并由 Loft 重新拉起） |
| `loft restart <id>` | `[--takeover] [--json]` | 重启已保存服务（Mode A 先整树 `stop` 再拉起；Mode B 调 `launchctl kickstart -k`；遇到 `runningExternal` 时同样需 `--takeover` 授权才接管重启） |
| `loft save <target>` | `--id <id> [--name <name>] [--mode loft\|launchd] [--takeover] [--json]` | **一键收编**：从当前运行中的 `<port\|pid\|port:p\|pid:n>` 提取规范化实际启动 `cwd`、完整命令、同树监听端口与图标写入 `services.json`。当指定 `--mode launchd` 时：默认先保存为 `mode: "loft"`（待手动 `promote`）；仅当同时传 `--takeover` 且校验无冲突时才立即执行完整 `promote` 事务流接管 |
| `loft add` | `--id <id> --cwd <dir> [--name <name>] [--mode loft\|launchd] [--label <label>] [--port <p>...] [--url <u>] [--env K=V...] [--json] -- <cmd...>` | 手动注册可启停服务（所有自身选项置于 `--` 之前；当指定 `--mode launchd` 时同步校验/生成规范 plist 并写入 `plistPath` 与 `label`，确保状态立即可用无“无 plist 悬空态”） |
| `loft rm <id>` | `[--unload] [--delete-plist] [--yes] [--json]` | 默认仅从 `services.json` 移除定义（不动正在运行的外部/launchd 进程及 plist）；仅当传 `--unload` 时对 Mode B 执行 `bootout`；仅当 `ownedByLoft == true` 且传 `--delete-plist` 时才删除自建 plist（外部 plist 始终保留） |
| `loft promote <id>` | `[--label <label>] [--takeover] [--no-start] [--dry-run] [--json]` | Mode A → Mode B：按 `--label > service.launchd.label > defaultPrefix+id` 解析标签；预览 plist（`--dry-run`），或带跨进程所有权过渡快照执行接管（传 `--no-start` 时强制生成 `RunAtLoad=false`/`KeepAlive=false` 且暂不 `bootstrap`，若与显式 `keepAlive: true` 冲突直接报错返回 `2`） |
| `loft demote <id>` | `[--delete-plist] [--json]` | Mode B → Mode A：`bootout` 卸载、先更新注册表再归档/按需删除自建 plist |
| `loft logs <id>` | `[-n <lines>] [-f] [--json]` | 输出或实时跟踪服务日志：`-n` 默认 `100`；`-f --json` 时逐行输出 NDJSON 事件帧（`{"event":"line","ts":...,"line":...}`，结束或出错输出 `event:"end"`/`"error"`） |

### 2.4 Caddy 只读监控、完整配置管理与自省

| 命令 | 参数 / 选项 | 功能说明 |
| --- | --- | --- |
| `loft caddy status` | `[--json]` | 显示 Caddy Admin API 可达性、443 监听状态、配置地址与路由总数（**只读**） |
| `loft caddy routes` | `[--port <p>] [--json]` | 列出实时解析的 `域名 ↔ 上游端口` 路由表（标明 `https` / `http` / `unverified` 与 `local` / `remote`） |
| `loft config show` | `[--json]` | 打印当前完整有效配置（含默认值填充状态） |
| `loft config get <key>` | `[--json]` | 点分路径读取（如 `alerts.memoryWarnMB`、`ownership.projectRoots`、`ownership.loginPathOverride`） |
| `loft config set <key> <val>` | `[--json]` | 点分路径校验并原子写入 `config.json`（数组值统一采用 JSON 数组语法传递，如 `loft config set ownership.projectRoots '["~/workspace","~/work"]'`；`nullable` 字段传 `null` 清除覆盖；若 `LoftApp` 在线通过 Socket 通知热重载） |
| `loft config reset` | `[--yes] [--json]` | 恢复默认 `config.json` |
| `loft config path` | `[--json]` | 完整打印全部生效路径：`configDir`、`configFile`、`servicesFile`、`logDir`、`socketPath`（含 UTF-8 字节数与 103B 上限校验）、`runtimeDir`、`locksDir`、`globalLaunchdLockDir`、`tokensDir`、`archiveDir` |
| `loft doctor` | `[--json]` | 诊断 Darwin API 权限、Caddy Admin API、CLI PATH 软链、Socket 路径长度与状态、配置合法性、`transition-*` 过渡残留与孤儿运行时文件 |
| `loft schema` | `[--target config\|services\|output]` | 输出 `config.json`、`services.json` 或主要 CLI 命令 `--json` `data` 负载的 JSON Schema |
| `loft --skill`（别名 `skill`） | — | 输出嵌入二进制的自包含 Agent 操作手册 |
| `loft --version` / `--help` | — | 版本号与帮助（`--help` 末尾显式提示 `Agent? Run: loft --skill`） |

---

## 3. `<target>` 寻址消歧规范

`inspect`、`stop`、`save` 等需要定位实时目标的命令，其 `<target>` 参数遵循**宁可明确拒绝绝不猜错**原则（注意：`loft kill --force-token <token>` 的可选 `<target>` 豁免实时查找，仅作保存标签比对）：

1. **显式前缀（最高优先级，强制推荐用于脚本）**：
   - `id:<service-id>` → 严格匹配 `services.json` 的服务 ID；
   - `port:<number>` → 严格匹配监听 TCP 端口；
   - `pid:<number>` → 严格匹配进程 PID。
2. **统一多宿主基数校验（同时适用于显式 `port:<number>` 与无前缀端口号！）**：
   - 无论传入 `port:7070` 还是无前缀 `7070`，在解析出监听该端口的绑定集合后，统计其所属的**不重复 `ProcessTree` 数量**：
     - `0` 棵树 → 目标不存在（退出码 `1` `NOT_FOUND`）；
     - `1` 棵树（例如单进程或同棵树同时监听 IPv4/IPv6 双栈）→ 唯一命中该树；
     - `>= 2` 棵互相独立的进程树（例如两个不同进程分别绑定同一端口的 IPv4 与 IPv6）→ 对于破坏性命令（`stop`/`save`）**直接返回退出码 `2` `AMBIGUOUS_TARGET` 要求改用 `pid:<n>` 指定**（只读 `inspect` 列出所有所属树）。
3. **无前缀纯数字与文本自动消歧**：
   - 若完全匹配 `services.json` 中的 `id` → 命中该服务；
   - 否则若为 `1...65535` 整数：同时检查“监听端口集合”与“活跃 PID 集合”——仅命中端口走第 2 步端口基数校验；仅命中 PID 命中该 PID；**同时命中端口与另一个不同 PID 时，破坏性命令直接返回退出码 `2` 要求显式前缀 `port:<n>` / `pid:<n>`**；
   - 否则按不区分大小写的项目名 / `GroupKey` 子串匹配（仅唯一命中执行；多命中返回候选列表并退出码 `2`）。

---

## 4. 统一 JSON 信封、Schema 与退出码契约

### 4.1 统一 JSON 信封

所有命令（除 `logs -f --json` 走 NDJSON 事件帧外）传入 `--json` 时均输出单条 JSON 到 `stdout`：

```json
{
  "ok": true,
  "command": "ls",
  "generatedAt": "2026-12-17T07:30:00Z",
  "data": {
    "coverage": {
      "isComplete": true,
      "globalProcessListTruncated": false,
      "inaccessiblePIDCount": 0,
      "uninspectedSocketPIDCount": 0,
      "truncatedFDCount": 0
    },
    "groups": [ ... ],
    "caddy": { "reachable": true, "routeCount": 76 }
  },
  "error": null
}
```

### 4.2 退出码契约（全链路严格对齐）

| 退出码 | 语义 | `error.code` 示例 | 典型场景 |
| --- | --- | --- | --- |
| `0` | 成功 | `null` | 查询完成、目标已确认退出（如覆盖不完整则附带 `availabilityUnknown` 提示）、服务启动/预览成功 |
| `1` | 通用运行时错误 | `NOT_FOUND` / `RUNTIME_ERROR` / `INDETERMINATE` / `PORT_REASSIGNED` | 目标不存在、Socket 通信中断状态不明、优雅关闭期间原进程退出但端口被他人抢占、`launchctl` 执行失败 |
| `2` | 参数或配置校验错误 | `INVALID_ARGS` / `AMBIGUOUS_TARGET` / `INSUFFICIENT_HISTORY` / `SOCKET_PATH_TOO_LONG` / `LABEL_CONFLICT` / `UNSUPPORTED_SCHEMA_VERSION` | 非法参数、目标或双所有者歧义、离线无历史执行 `clean`、`sun_path > 103B`、`LaunchAgent` Label 冲突、不支持的未来配置版本 |
| `3` | 目标受安全规则保护（拒绝操作） | `TARGET_PROTECTED` | 试图 `stop/kill` 系统进程、桌面 `.app`、`launcherHost`、`LaunchAgent`、未知 `launchd` 态目标或非叶子 `--single-pid` |
| `4` | 优雅关闭超时（仅当原始锁定节点仍在存活） | `GRACEFUL_TIMEOUT` | `SIGTERM` 后超出宽限期仍有原节点存活（随返回有效 `forceToken`） |
| `5` | 启动端口冲突 | `PORT_CONFLICT` | 执行 `start` 或 `promote` 时发现 `expectedPorts` 已被其他无关进程监听 |

---

## 5. `loft --skill` 内置手册全文草案

以下代码即编译期嵌入 `EmbeddedSkill.swift` 的标准文本（每条示例均为可执行语法，可直接纳入 CLI 解析与单元测试校验）：

```markdown
# loft — Local Port, Process Tree & Service Manager (macOS)

You are operating `loft`, a native macOS port scanner, heterogeneous process-tree manager, and dual-mode service runner (`loft` lightweight process groups + `launchd` LaunchAgents).

Always pass `--json` for programmatic parsing. Never guess PIDs or blindly `kill -9`.

## Decision Tree

1. **Inspect running ports, memory, Caddy routes, and alerts**
   - Focused view (services + your project dev trees): `loft ls --json`
   - Include third-party apps & system ports: `loft ls --all --json`
   - Only alerts (note: cold CLI marks long-window CPU/idle rules `insufficientHistory` when Loft.app is offline):
     `loft alerts --json`
   - Deep-dive one target: `loft inspect port:7070 --json`

2. **Stop or clean up dev processes safely**
   - Always try graceful tree shutdown first:
     `loft stop port:7070 --json`
   - Only if `stop` exits with code `4` and returns a `forceToken` for surviving PIDs (token is authoritative even if main listener exited):
     `loft kill --force-token <token> --yes --json`
   - Stop a single verified leaf child worker inside a dev tree without killing its parent:
     `loft stop port:7070 --single-pid <leaf-pid> --json`
   - Clean idle Coding Agent dev trees (requires Loft.app online or explicit `--by-uptime`; always `--dry-run` first):
     `loft clean --agent-idle 4h --dry-run --json`
     `loft clean --agent-idle 4h --yes --json`

3. **Manage saved services (Mode A: `loft` / Mode B: `launchd`)**
   - Start / stop / restart: `loft start <id> --json`, `loft stop id:<id> --json`, `loft restart <id> --json`
   - Save a running terminal server into Loft: `loft save port:7023 --id <id> --json`
   - Register manually (all `loft` flags MUST come BEFORE `--`):
     `loft add --id <id> --cwd <dir> --json -- bun run start`
   - Read logs (`-f --json` emits NDJSON event lines): `loft logs <id> -n 100`
   - Promote Mode A -> LaunchAgent: `loft promote <id> --dry-run --json`, then without `--dry-run`
   - Demote LaunchAgent -> Mode A: `loft demote <id> --json`

4. **Caddy (Read-only) & Configuration**
   - Check Caddy health & discovered routes: `loft caddy status --json`, `loft caddy routes --json`
   - Show paths & modify config: `loft config path --json`, `loft config set alerts.memoryWarnMB 4096 --json`
   - Verify environment & socket health: `loft doctor --json`

## Exit Codes & Safety Rules

- `0`: Success.
- `1`: Runtime error, target not found, `INDETERMINATE`, or original exited while port was reassigned (`PORT_REASSIGNED`).
- `2`: Invalid usage, ambiguous target (`id:<name>`, `port:<num>`, `pid:<num>`), label collision, or insufficient cold-CLI history.
- `3` (`TARGET_PROTECTED`): Target is a system binary, `.app` bundle, launcher host, `LaunchAgent`, or non-leaf `--single-pid`. Do NOT bypass with raw `kill -9`.
- `4` (`GRACEFUL_TIMEOUT`): Original node(s) survived `SIGTERM`; escalate ONLY by redeeming the returned `forceToken`.
- `5` (`PORT_CONFLICT`): Another process holds an expected port during startup; inspect with `loft inspect port:<p> --json`.
```
