# Claude Code Go

在 Android 手机上直接运行 Claude Code 的独立 App。安装 APK 后一键装好离线运行环境，就能用图形界面或终端跟 Claude 一起写代码；开启手机能力后，还可以让 AI 帮你操作手机。

> 这是社区独立项目，不是 Anthropic 官方产品。App 内运行的是官方 Claude Code CLI，你需要自己的模型服务地址和 API Key。

[下载最新 APK](https://github.com/A-2788553793/claude-code-go/releases/latest) · [界面预览](docs/mobile-preview.png) · [验证记录](docs/validation.md)

目前还有很多想法没有做出来

## 功能

- **一键安装，离线可用**：APK 自带专用的 Linux（Ubuntu base + PRoot）、Node.js、官方 Claude Code CLI 和后台服务。安装过程会做 SHA-256 校验，取消或失败都可以重试。不需要 Termux，也不需要 Root。
- **两种使用方式，随时切换**
  - **Desktop（图形界面）**：流式对话、工具调用和权限确认卡片、会话列表（支持改名和删除）、浏览工作区文件。
  - **CLI（终端）**：完整的 xterm 终端，带手机快捷键栏（Esc、Tab、Ctrl、方向键等），可以正常使用输入法。
  - 两种方式共用同一个工作目录和 Claude 会话。在 CLI 里聊的内容，退出终端或切回 Desktop 后会自动显示在图形界面里。
- **支持多种模型服务**
  - 协议可选 Anthropic Messages、OpenAI Chat Completions、OpenAI Responses。选 OpenAI 协议时，App 会在本机自动转换格式。
  - 填好地址和 Key 后可以「获取模型」，从列表里多选；还可以单独设置一个辅助小模型。
  - 地址格式写错了会自动纠正，保存前能预览实际请求的地址。
  - Key 保存在系统安全存储里，后台服务只把它放在内存中，不写进日志。
- **让 AI 操作手机（可选）**：App 内置手机控制工具（MCP），按需开启：
  - **无障碍**：读取屏幕上的按钮和文字；帮你点击、滑动、输入；按返回、主页等按键；打开应用。
  - **截屏**：Android 11 及以上开启无障碍后就能用。
  - **Shizuku**：以 ADB 权限执行系统命令。
  - **Root**：以 root 权限执行命令，需要手机已经 root。
- **中英文界面**：默认简体中文，可以在设置里随时切换成 English，不用重启。
- **断线不丢内容**：后台服务会保存会话和事件，断线重连后补回漏掉的输出，不会重复发送你的输入。

## 安装与使用

**系统要求**：Android 8.0 及以上，ARM64 手机（近几年的手机基本都是）。截屏功能需要 Android 11 及以上。首次安装运行环境会占用一定存储空间，App 会显示具体需要多少。

1. 到 [Releases](https://github.com/A-2788553793/claude-code-go/releases/latest) 下载 `claude-code-go-*-arm64.apk` 并安装。
2. 打开 App，点「安装并启动」，等它解压并校验内置环境。这一步不需要联网。
3. 按引导填写模型服务：
   - 选择协议（用官方服务或 Anthropic 兼容中转就选 Anthropic）；
   - 填写服务地址（用官方服务可以留空）和 API Key；
   - 点「获取模型」挑选模型，或者手动输入模型名。
4. 保存后 App 会自动启动后台服务并连接。之后就可以在 Desktop 页面对话，或切到 CLI 页面用终端。
5. （可选）想让 AI 操作手机的话，到 设置 →「手机能力」里按说明开启。一般只开「无障碍」和「截屏」就够了。

使用提示：

- 模型请求需要联网，也会消耗你账号的额度。基础的对话和编程功能不需要 Root 或 Shizuku。
- 后台运行时会显示一条常驻通知，停止服务后本机连接会断开。
- 覆盖安装同一签名的新版本会保留数据；卸载 App 会清除它的工作区、运行环境和配置。
- 正式版（Release）APK 目前使用项目固定的调试签名，以后的版本可以直接覆盖安装。

## 工作原理

```text
Flutter 界面（Desktop / CLI）
      ↕  HTTP / WebSocket（仅本机 127.0.0.1，带令牌）
Bridge 后台服务（Node.js：Agent SDK + node-pty + OpenAI 协议转换）
      ↕
官方 Claude Code CLI  ──  Phone MCP（stdio）──  Android 原生执行器（无障碍 / Shizuku / Root）
      ↑
运行在 App 私有目录里的 Ubuntu（PRoot），与其他 App 隔离
```

## 工程结构

```text
apps/mobile/             Flutter 界面（Material 3）
apps/mobile/android/     Kotlin 原生宿主、运行时安装、手机 RPC 与权限通道
apps/mobile/third_party/ 打过补丁的 xterm 4.0.0（见其中 PATCHES.md）
packages/bridge/         Bridge 服务：Fastify + Agent SDK + node-pty
packages/phone-mcp/      手机工具 MCP 服务（stdio）
runtime/, scripts/       离线运行环境构建、校验和调试脚本
docs/                    协议契约、运行时说明、验证记录等
```

## 从源码构建

需要 Linux（推荐 Ubuntu 24.04）、Node.js 24、pnpm 10、Python 3、make、g++、g++-aarch64-linux-gnu、JDK 17、Flutter 3.50.2、Android SDK 和 NDK 28.2.13676358。

```bash
# Bridge：安装依赖、类型检查、构建、测试
pnpm install --frozen-lockfile
pnpm typecheck && pnpm build && pnpm test

# 生成内置离线运行环境和原生执行文件
python3 scripts/runtime-build.py --abi arm64-v8a --ndk "$ANDROID_NDK_HOME"

# 构建 APK
cd apps/mobile
flutter pub get
flutter analyze --no-pub && flutter test --no-pub
flutter build apk --debug --no-pub --target-platform android-arm64
```

APK 输出在 `apps/mobile/build/app/outputs/flutter-apk/app-debug.apk`。也可以 fork 本仓库，在 GitHub Actions 里运行 **Build and test** 工作流，然后从 Artifacts 下载 ARM64 APK。

如果连 pub.dev 很慢，可以先设置 `PUB_HOSTED_URL=https://pub.flutter-io.cn`。

运行时的打包、安装和更新细节见 [受管运行时说明](docs/runtime-bootstrap.md)，接口约定见 [协议文档](docs/protocol.md)。

## 开发调试：在电脑上单独运行 Bridge

```bash
./scripts/install-claude.sh                         # 把官方 Claude Code CLI 装到 .runtime/claude
export CLAUDE_CONFIG_DIR="$HOME/.claude-code-go"    # 可选：与你自己的 Claude 配置隔离
pnpm start                                          # 监听 127.0.0.1:8765
node scripts/start-bridge.mjs --print-token         # 查看连接令牌
```

在 App 的高级设置里填写 Bridge 地址和令牌即可连接；手机连电脑调试可以用 `adb reverse tcp:8765 tcp:8765`。**不要把 Bridge 暴露到公网。**

其他脚本：

- `pnpm doctor`：环境诊断。
- `pnpm test:fixture`：用本地模拟的模型服务，验证 CLI、SDK、Bridge 三条链路。不会调用付费 API。
- `node scripts/probe-relay.mjs --run`：用你自己的中转服务做一次真实请求，检查兼容性（会产生费用）。

## 已知限制

- 目前只提供 ARM64 APK。
- Android 10 及以下不支持截屏（无障碍可以正常用）。银行、支付等受保护的页面可能截不到。
- 专用输入法通道、chroot 模式等还没做。

## 许可

本项目的原创代码以 [MIT](LICENSE) 许可发布。依赖库、xterm 补丁版和官方 Claude Code 组件各自遵循自己的许可证。
