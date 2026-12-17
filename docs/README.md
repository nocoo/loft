# Loft · 设计与架构文档索引

> 遵循编号文档规范：`NN-title.md` 严格递增排序；本文件为所有顶层架构与设计文档的唯一入口。

**Loft** 是一款面向 macOS（14+）的极低开销原生端口监控、资源异常侦测与轻量服务启停器，提供原生菜单栏应用（`Loft.app` / `LoftApp`）与 Agent 友好的命令行工具（`loft` CLI）。它以本机监听 TCP 端口为第一入口，向下穿透还原完整异构进程树与真实物理内存占用（`footprintBytes` / `phys_footprint`），并通过通用目录启发式、Logo 自动发现与 Caddy Admin API 只读动态路由，对开发者自有项目提供满血识别与控制体验。

---

## 顶层文档

| 编号 | 主题 | 状态 | 核心内容摘要 |
| --- | --- | --- | --- |
| [01](./01-overview-and-architecture.md) | 项目概述、设计原则与系统架构 | `v0.1-reviewed` | 核心痛点、产品定位与非目标、三层解耦架构、开源调研取舍、Swift 6 零依赖技术栈 ADR（`LoftApp`/`loft` 命名分离）与独立性能预算 |
| [02](./02-scanning-enrichment-and-alerts.md) | 端口扫描引擎、进程树聚合、语义增强与异常侦测 | `v0.1-reviewed` | Darwin `libproc`/`sysctl` 零 fork 精确采集与覆盖度标记、观察与控制权分离（双向对称边界）、两级聚合、五级互斥真值表、连续有效采样防抖 |
| [03](./03-service-management-and-termination.md) | 双模式服务托管、安全关闭协议与配置体系 | `v0.1-reviewed` | 跨进程与全局 `launchd` 锁序、`starting` 占位、Mode A/B 所有权可恢复过渡事务、精确外部身份谓词、`SafeTerminator` 唯一叶子与 `ForceCloseToken` 协议、配置原子恢复 |
| [04](./04-cli-and-skill-protocol.md) | `loft` CLI 规范、JSON 协议与内置 `--skill` 手册 | `v0.1-reviewed` | 产物分离、全量命令矩阵、统一多宿主端口基数校验与目标消歧、统一 `--json` 信封/NDJSON 流与退出码 `0–5`、`--skill` 编译期嵌入与可执行手册 |
| [05](./05-ui-and-interaction-design.md) | macOS 原生界面与交互设计 | `v0.1-reviewed` | MVVM 状态分层、`NSStatusItem` 菜单栏胶囊、Popover 四区卡片与唯一叶子控制、独立主窗口、设置与 `SMAppService` 对账、防打扰通知 |
| [06](./06-engineering-and-roadmap.md) | 工程结构、质量体系与分阶段实施计划 | `v0.1-reviewed` | SPM 三目标工程布局（`LoftCore`/`LoftApp`/`loft`）、协议化 DI 测试边界、Phase 1/2 门禁拆解、`.app`/CLI/DMG 打包分发与里程碑 |

---

## 推荐阅读路线

1. **快速对齐全局定位与边界**：先读 [01-overview-and-architecture.md](./01-overview-and-architecture.md)。
2. **理解核心采集与判别算法**：精读 [02-scanning-enrichment-and-alerts.md](./02-scanning-enrichment-and-alerts.md)。
3. **落地服务托管与命令行协议**：并读 [03-service-management-and-termination.md](./03-service-management-and-termination.md) 与 [04-cli-and-skill-protocol.md](./04-cli-and-skill-protocol.md)。
4. **开发界面与排期推进**：参考 [05-ui-and-interaction-design.md](./05-ui-and-interaction-design.md) 与 [06-engineering-and-roadmap.md](./06-engineering-and-roadmap.md)。

---

## 目录约定

| 目录 | 用途 |
| --- | --- |
| `docs/*.md` | 顶层编号设计与架构文档 |
| `docs/archive/` | 后续演进中被取代或废弃的历史设计文档 |
