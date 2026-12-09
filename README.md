# Claude Code Go

基于用户架构方案独立实现的 Android Claude Code 工作台。**Desktop 指 App 内图形界面，CLI 指内嵌终端；Root 是独立能力开关。** 此工程不是官方 Anthropic 产品，也没有修改当前 DSH App。

当前定位：**开发版 MVP 源码**。本机测试证据见 [验证记录](docs/validation.md)，逐阶段完成度见 [附件方案对照](docs/plan-coverage.md)；源码已实现、编译通过、中转实测和真机验收分别记录。

## 工程结构

```text
apps/mobile/             Flutter Material 3 双模式界面
apps/mobile/android/     Kotlin 原生宿主、手机 RPC 与权限通道
packages/bridge/         Fastify + Agent SDK + node-pty
packages/phone-mcp/      官方 MCP SDK stdio 手机工具
scripts/                启动、诊断、中转兼容验证
docs/protocol.md         跨层接口契约
docs/original-plan.md    用户提供的架构方案副本
```

## 已实现的开发链路

- 默认简体中文界面，设置中即时切换中文 / English，语言选择独立保存并在重启后恢复。
- 流式图形对话、工具/权限卡片、会话列表、只读工作区浏览。
- xterm 终端、PTY 输入/输出/resize、手机控制键栏。
- SDK 和 CLI 共用工作目录和 Claude 会话；切换前停止当前执行器，单会话单租约。
- 回环 Bridge Bearer 鉴权、WebSocket 事件序号、重连回放、会话与事件持久化。
- 中转地址、模型以及 API Key/Bearer 二选一；Bridge 仅在内存持有凭据，App 用安全存储。
- 独立 stdio Phone MCP，经带令牌的回环 RPC 请求 Android 执行器。
- 无障碍控件树、点击/滑动/文本/全局按键、应用列表/打开与 Android 11+ 截图路径。
- Shizuku / Root 原生服务集成；实际权限和设备能力以运行时探测为准。

## 界面语言

首次打开默认使用**简体中文**，不跟随手机语言自动变成英文。点击顶栏设置按钮，在最上方的「语言 / Language」中选择「简体中文」或「English」即可立即切换，无需保存连接配置或重启 App。语言偏好不与连接配置绑定，重启后保持上次选择；旧版升级后若尚未保存语言选择，也使用中文。

切换会同步更新已打开页面和 Material 系统控件，保留当前会话与未保存的设置。用户输入、Claude 回复、代码、文件内容及路径、模型标识和 CLI 原始输出保留原文，避免本地化改动实际任务数据。

## 界面预览

[查看手机界面 PNG](docs/mobile-preview.png)：真实 Flutter widget 渲染，全部为带水印的离线示例数据，不是真机或真实模型会话。顶部切换按钮的文字在测试字体环境下显示占位字形，路径、消息、Diff 和示例水印均可读；生产 UI 未为截图修改。

## 1. 构建 Bridge（Linux / Ubuntu ARM64）

需要 Node.js 24、pnpm 10、Python 3、make、g++。node-pty 在目标架构编译。不要在 Android 共享存储中执行 npm 安装：共享存储的符号链接与执行权限不适合 node_modules。先解压到 Linux 工作区。

```bash
pnpm install --frozen-lockfile
pnpm typecheck
pnpm build
pnpm test
./scripts/install-claude.sh
```

安装脚本将官方 `@anthropic-ai/claude-code@2.1.337` 放进本工程 `.runtime/claude`，不改全局 npm 和既有 Claude 配置。安装脚本与 npm 下载的官方组件遵循其自身分发条件。源码包不附带官方执行文件或 Ubuntu 镜像。SDK 锁定 `0.3.337`，完整依赖见 lockfile。

## 2. 启动 Bridge

```bash
# 可选：隔离本应用的官方 Claude 配置
export CLAUDE_CONFIG_DIR="$HOME/.claude-code-go"
# 可选：限制 App 文件浏览和新会话目录范围
export BRIDGE_WORKSPACE_ROOT="$HOME/projects"
pnpm start
```

默认监听 `127.0.0.1:8765`。首次启动创建 `.state/bridge.token`（权限 0600）；在自己的终端显式查看后填入 App「Bridge Token」：

```bash
node scripts/start-bridge.mjs --print-token
```

在 App 设置中填写 Bridge 地址 `http://127.0.0.1:8765`、该 Token、中转 URL、鉴权类型、凭据和模型，然后保存连接。Bridge 重启后由 App 重新提交凭据；日志/会话事件不持久化凭据。要用电脑上的 Bridge 调试手机 App，可使用 `adb reverse tcp:8765 tcp:8765`。不要将服务直接绑定到公网。

原生 Phone RPC 与 Bridge 需持有相同的 `PHONE_RPC_TOKEN`。App 管理的本机运行时会传递该配置；手工启动 Bridge 时应显式设置环境：

```bash
export PHONE_RPC_URL=http://127.0.0.1:8766/rpc
export PHONE_RPC_TOKEN="在本机原生设置中配置的实例令牌"
pnpm start
```

## 3. 构建 Android App

基线 Flutter stable 3.50.2 / Dart 3.14.2、JDK 17 和 Android SDK。Android 最低 API 26 / ARM64。

```bash
cd apps/mobile
flutter pub get
flutter analyze --no-pub
flutter test --no-pub
flutter build apk --debug --no-pub --target-platform android-arm64
```

APK 输出位置：`apps/mobile/build/app/outputs/flutter-apk/app-debug.apk`。仓库带 GitHub Actions：推送自己的仓库或手工执行 Build and test 工作流后，从 Artifacts 下载 ARM64 debug APK。Release 签名和应用商店分发未在首版配置。

## 4. 本机运行时与手机权限

若 pub.dev 连接缓慢，可先执行 `PUB_HOSTED_URL=https://pub.flutter-io.cn flutter pub get`，依赖就绪后检查与构建加 `--no-pub`，避免重复解析。

App 中配置 Node 可执行文件、Bridge 编译入口、可选 PRoot / Ubuntu rootfs 路径后启动运行时；也可先在自己的现有 Ubuntu 环境手工启动 Bridge。**首版源码不包含一键 Ubuntu/rootfs 下载器或预打包 Linux 运行时。** Android 私有目录隔离意味着独立 App 不能直接借用另一个 App 的私有执行文件；请为本应用准备独立可访问的运行时。

无障碍由用户在系统设置中开启；截图根据系统实际 API 返回能力；Shizuku 与 Root 分别由其管理器授予。PRoot 的模拟 root 身份不是 Android 宿主 Root。动作返回未知状态时先读屏，不自动换通道重复动作。旧控件树的节点 ID 在新一轮树读取后失效。

Android 8–10 的 MediaProjection、专用输入法通道、一键 PRoot/rootfs 分发、SQLite App 缓存迁移与 chroot helper 为后续工作。当前 Bridge 采用原子 JSON 索引 + JSONL 事件，而非 SQLite。旧版截图若缺少能力会返回明确状态，不用空白图冒充成功。

## 5. 本地合成端点验证

安装官方 CLI 后运行 `pnpm test:fixture`。测试会启动临时回环 Anthropic Messages 合成服务，再真正启动官方 CLI 的 stream-json、Agent SDK 和 Bridge HTTP → SDK 三条路径；使用隔离的临时配置与测试密钥，结束即清理。成功说明官方核心到此合成端点的协议链路可用，不代表你的真实中转、手机权限或生产模型已经验收。

## 6. 中转兼容验证（显式发起真实请求）

以下命令会请求你配置的模型。默认运行测试不会调用付费 API，也不会猜测或复用其他应用的凭据。

```bash
export CLAUDE_EXECUTABLE="$PWD/.runtime/claude/node_modules/.bin/claude"
export ANTHROPIC_BASE_URL="https://YOUR_RELAY"
export ANTHROPIC_API_KEY="YOUR_KEY"
# Bearer 类型改用 ANTHROPIC_AUTH_TOKEN；两种变量只设置一种
export ANTHROPIC_MODEL="YOUR_MODEL"
node scripts/probe-relay.mjs --run
# 包含人工交互 PTY 验证：
node scripts/probe-relay.mjs --run --interactive
```

脚本分别报告 stream-json / SDK；交互 CLI 需人工确认模型确实回复。文本通过后继续按原方案验证图片、工具、取消、跨模式恢复与长请求；这些不由单次 hello 探针替代。

## 数据与退出

Bridge 的索引/事件在 `.state` 或 `BRIDGE_STATE_DIR` 下，Claude 原生会话由 `CLAUDE_CONFIG_DIR` 管理。两者都需备份才能完整迁移。终止 Bridge 前应先中断活跃回合；断线只重连输出，不重发输入或工具动作。配置文件不保存中转密码；本机 Token 仍应视为凭据。

## 许可

本项目原创源码采用 MIT；依赖和官方 Claude 组件各自保留其许可。没有复用 dsh-Go 源码。用户方案是参考资料，未在此重新授权。
