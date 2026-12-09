# 开发验证记录

验证时间：2026-12-10（Asia/Shanghai）。这是独立实现的开发版 MVP，不是全阶段完成或真机验收报告。

## 执行环境

Ubuntu 24.04 / Android proot，Linux ARM64，Node 24.22.1、pnpm 10.33.1、Java 21。CLI 固定 2.1.337，Agent SDK 固定 0.3.337。没有借用现有 DSH 的凭据或修改其源码。

## 0.2.0 当前源码验证

- Flutter 3.50.2 / Dart 3.14.2：`flutter analyze --no-pub` 0 issues；完整Flutter测试59/59通过；29个Dart文件format检查0变化。
- Bridge/Phone MCP：TypeScript typecheck与build通过；Bridge 12/12、Phone MCP 5/5。
- Python运行时构建/源码包：runtime构建测试7/7、源码包测试7/7。ARM64离线归档manifest/哈希验证通过，6,447项、660,751,528 regular bytes。
- ARM64 Linux宿主真实执行打包Node 24.22.1、Claude CLI 2.1.337、node-pty、Bridge鉴权及Agent SDK合成请求；完整smoke报告ok、PTY、Bridge健康与鉴权、SDK标志均true，fixtureRequests=1。这不是Android执行证据。
- 本次最后修改包含Android PRoot子进程回收、Phone RPC随服务停止释放、安装通知取消竞态及API35 instrumentation断言；这些Android改动尚待GitHub CI编译并在x86_64模拟器执行。当前未生成0.2.0 APK，未做真机验收。

## 0.1.x 历史发布证据

| 层级 | 状态 | 验证内容 |
| --- | --- | --- |
| 锁定依赖 | 通过 | frozen-lockfile 安装；node-pty 在 ARM64 本地编译；Flutter 89 个依赖经镜像解析并生成 pubspec.lock |
| 发布打包 | 6/6 通过 | 保留源码/锁文件/Gradle wrapper，排除凭据/运行状态/符号链接/日志/字节码/缓存；真实 ZIP 命名空间/自排除/CRC/校验和与既有文件不覆盖测试通过 |
| TypeScript | 通过 | Bridge 与 Phone MCP typecheck/build；实际启动脚本创建实例令牌，真实 HTTP /v1/health 无令牌 401、有令牌 200，退出正常 |
| Bridge 自动测试 | 11/11 通过 | HTTP/Origin 鉴权、严格参数、环境凭据互斥、目录/符号链接隔离、事件落盘与崩溃恢复、SDK 映射、提问/审批、租约交接、超时不释放、WS 回放、不重复用户消息 |
| Phone MCP 自动测试 | 5/5 通过 | 回环 URL/令牌、工具参数、截图 MCP image、RPC ID 对应、未知结果不重放；官方 MCP Client 真正启动 stdio 进程并握手/listTools/callTool |
| 本地原生 PTY | 通过 | 实际 node-pty 启动 shell 输出 pty-ok；实际 PTY 启动官方 CLI --version 并正常退出 |
| 官方 CLI stream-json | 合成端点通过 | 真正运行官方 CLI，接收临时回环 Messages SSE；10 条 CLI 事件 |
| 官方 Agent SDK | 合成端点通过 | 真正运行官方 SDK/CLI 子进程并得到合成回答；10 条 SDK 消息 |
| Bridge → 官方核心 | 合成端点通过 | 真 Fastify HTTP handlers → 实际 Agent SDK → 官方 CLI → 回环 SSE，恢复出 user_message/text_delta/assistant_message/result 等 12 条持久事件 |
| Flutter | 44/44 通过 | Flutter 3.50.2 / Dart 3.14.2；0.1.1 完整 flutter test --no-pub --concurrency=1 为 44/44，纯 Dart reducer smoke 和 25 个 Dart 文件格式检查通过；覆盖原有 reducer/HTTP/Controller 与中英手机、平板布局。0.1.0 的完整静态分析为 0 issues；本次静态分析由 CI 完整执行 |
| 界面语言 | 新增 22/22 通过 | 13 个偏好存储/回退/并发用例，6 个词库/占位符用例，3 个真实 widget 用例：英文系统下默认简体中文、390×844/1280×900 双向切换、Material 控件语言、重启恢复、无效 URL 不妨碍切换、未保存设置/连接/凭据/用户与模型原文保持 |
| 界面预览 | 1/1 通过 | 独立 Flutter capture test 实际渲染 860×1864 PNG，标注 OFFLINE PREVIEW / SYNTHETIC DATA；截图专用字体加载不进入生产 App |
| Kotlin 原生 | API 参考编译通过 | kotlinc 2.1.0 + Android 14 API 参考 jar + 同引擎真实 Flutter embedding + Shizuku 13.1.5 + libsu 6.0.0 + AIDL 生成接口；只有 aapt 生成的 R.drawable 常量使用编译占位，不替代业务 API。纯 JVM JUnit 9/9，XML 解析通过；这不是 APK/真机验证 |
| Android APK | 0.1.0 CI 通过 | [GitHub Actions 48367134280](https://github.com/A-2788553793/claude-code-go/actions/runs/48367134280)（提交 abb133b）已完成 ARM64 Debug 打包和真实 Gradle 原生单元测试；下载后 APK v2 签名、包名、API 26 下限、ARM64 引擎 ELF、ZIP CRC 与 SHA-256 校验通过。Flutter 3.50.2 / AGP 9.3.1 / Kotlin 2.4.20 / Gradle 9.5.0；本机仍未安装完整 Android SDK，这不是系统权限/真机功能验收 |

本地合成测试只发起三个到测试服务的 POST /v1/messages，不是用户真实中转、真实模型响应或 Android 系统权限执行证据。测试令牌固定为无效的 fixture 值；配置目录临时隔离并在退出时清理。

## 0.1.1 语言实现补充

- 界面默认简体中文，设置首项提供「简体中文 / English」，即时生效并单独保存语言偏好；不触发连接配置保存、表单校验或 Bridge 重连。
- 中文词库含 163 个界面模板，覆盖工作区、设置、文件页、工具审批、状态与终端控制标签；参数一次替换，保留路径、代码、消息正文和原始 PTY 内容。
- 本机限定目录静态分析连续 9 分钟只显示进度、没有源码诊断，已结束进程而未调整 SDK 或分析规则；不将这次中断计作通过，以 GitHub CI 的完整 analyze 结果为准。

## 可复现命令

以下命令在工程根目录执行：

~~~bash
pnpm install --frozen-lockfile
pnpm typecheck
pnpm build
pnpm test
pnpm test:packaging
./scripts/install-claude.sh
pnpm test:fixture
BRIDGE_TOKEN=diagnostic-token-at-least-24-chars pnpm run doctor
~~~

## 仍需验收 / 后续阶段

- 真实中转的 API Key/Bearer、工具调用、取消和限流行为。使用 scripts/probe-relay.mjs 显式运行，不自动读取其他应用配置。
- 真机无障碍服务开启/关闭、节点过期、截图窗口限制，以及 Root/Shizuku 授予、撤销、服务死亡与超时。
- 真 CLI 交互和 Desktop/CLI 来回切换后的实际历史连续性。单租约和 UUID 保持已有注入测试，不能等同于官方跨模式真会话落盘验证。CLI 仅分配 UUID 而未保存历史时会明确报告恢复错误并保留 ID。
- Android 8–10 MediaProjection、专用 IME、chroot helper、SQLite 迁移、Release 签名及长时后台功耗仍待后续；0.2.0完整APK的离线 PRoot/rootfs 安装与自动启动由当前CI待验。
- 真实模型中转、手机权限、Android 8–10截图与实体设备OEM行为尚未验收。源码包包含可复现构建脚本，不含已构建Linux镜像或官方二进制；完整APK由CI生成。
