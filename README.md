<p align="center"><img src="logo.png" width="128" alt="Loft logo" /></p>
<h1 align="center">Loft</h1>
<p align="center">macOS 原生端口、异构进程树与双模式服务管理器</p>
<p align="center"><a href="docs/README.en.md">English</a> · <a href="docs/README.md">设计文档索引</a> · <a href="docs/04-cli-and-skill-protocol.md">CLI 与 Skill 协议</a></p>
<p align="center"><a href="#技术栈"><img src="https://img.shields.io/badge/Swift-6-orange.svg" alt="Swift 6" /></a> <a href="#开发"><img src="https://img.shields.io/badge/macOS-14%2B-blue.svg" alt="macOS 14+" /></a> <a href="#技术栈"><img src="https://img.shields.io/badge/SwiftPM%20Deps-0-brightgreen.svg" alt="Zero Deps" /></a></p>

## 这是什么

Loft 是面向 macOS 14+ 开发者与 AI Agent 的原生端口、异构进程树与双模式服务管理器，包含原生桌面应用 `LoftApp` 与独立命令行工具 `loft` CLI，零第三方 SwiftPM 运行时依赖。

## 功能

- **全机 TCP 监听视图 + 异构进程树聚合**：基于 Darwin `libproc` / `sysctl` 零子进程轮询扫描全部监听端口，按服务树聚合统计物理内存（`footprintBytes`）、CPU 与子 worker，清晰区分 `Services`、`My Projects & Dev`、`Background · Launchd` 与 `Other Ports`。
- **双模式服务托管（Mode A + Mode B）**：
  - **Mode A (`loft`)**：独立进程组轻量托管，直接重定向文件日志（`~/Library/Logs/Loft/<id>.log`），退出不随父端断流；
  - **Mode B (`launchd`)**：macOS `LaunchAgent` plist 生成与 `bootstrap` / `bootout` / `kickstart` 管理，支持带过渡恢复日志的事务性 `promote` / `demote`。
- **只读 Caddy 路由反查与项目增强**：按需只读访问 Caddy Admin API（`http://127.0.0.1:2019`），自动关联本地域名与上游端口，并识别开发根目录、Git 分支、项目图标与上游 Coding Agent / 终端来源。
- **安全整树关闭协议 (`SafeTerminator`)**：严格保护系统二进制、桌面 `.app`、`launcherHost` 与外部 UID 进程；支持 `--single-pid` 单叶 worker 终止、TOCTOU 身份复核与一次性 120s `ForceCloseToken` 强杀升级。
- **独立 `loft` CLI 与内置 `--skill`**：提供完整的脚本/Agent CLI 与 JSON 信封输出，`loft --skill` 内置自包含操作手册，零外部运行时依赖。

## 使用

```bash
# 聚焦查看已托管服务与个人开发项目（推荐 Agent / 脚本加 --json）
loft ls --json
loft ls --all --json

# 深度查看某端口或服务所属进程树
loft inspect port:7070 --json

# 优雅停止整棵进程树；若超时返回退出码 4 与 forceToken，可凭令牌强杀残存节点
loft stop port:7070 --json
loft kill --force-token <token> --yes --json

# 注册、启停与日志跟踪 Mode A 服务
loft add --id raven --cwd ~/workspace/personal/raven --port 7024 --json -- bun run start
loft start raven --json
loft logs raven -n 100

# 在 Mode A 与 LaunchAgent (Mode B) 之间事务性互转
loft promote raven --dry-run --json
loft promote raven --json
loft demote raven --json

# 查看内置 Agent 操作手册
loft --skill
```

## 开发

环境要求：macOS 14+、Xcode / Swift 6 工具链（若 `xcode-select -p` 指向 CLT，请前缀 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`）。

```bash
# 构建 Debug 产物与命令行
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build

# 构建 Release（arm64 + -Osize + strip）并打包 Loft.app（内置 LoftApp 与 loft CLI）
bash scripts/build.sh --no-sign

# 签名并原子安装至 /Applications/Loft.app（或打包 DMG + ZIP + SHA256SUMS）
bash scripts/install.sh --sign "<Apple Development / Developer ID>"
bash scripts/package-release.sh --sign "<Apple Development / Developer ID>"

# 安装本地 Git Hooks（SwiftLint / gitleaks / actionlint / coverage）
bash scripts/setup-hooks.sh
```

## 测试

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swiftlint lint --strict
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --enable-code-coverage --filter LoftCoreTests
bash scripts/check-coverage.sh 90 90 85
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --filter LoftIntegrationTests
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --filter LoftE2ETests
```

## 技术栈

- **语言与框架**：Swift 6、SwiftPM（零第三方依赖）、SwiftUI / AppKit（`LoftApp`）、Darwin `libproc` / `sysctl`。
- **代码规范与门禁**：SwiftLint、Gitleaks、actionlint、System 1 质量槽位（`.github/workflows/quality-slots.yml`）。

## 文档

- [架构总览](docs/01-overview-and-architecture.md)
- [扫描、进程树聚合、Caddy 与告警](docs/02-scanning-enrichment-and-alerts.md)
- [双模式托管、安全关闭协议与配置体系](docs/03-service-management-and-termination.md)
- [`loft` CLI 规范与 `--skill` 手册](docs/04-cli-and-skill-protocol.md)
- [macOS 原生界面与交互设计](docs/05-ui-and-interaction-design.md)
- [工程约束与测试门禁](docs/06-engineering-and-roadmap.md)

## 许可证

[MIT](LICENSE)
