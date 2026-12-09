# Claude Code Go 架构与实现方案

> 参考 `dsh-Go` 分层架构，使用官方 Claude Code 执行核心，支持 **Desktop / CLI 双模式切换**、**免 Root 手机操控**与 **Root 高权限增强模式**。中转站对交互式 CLI、非交互模式和 Agent SDK 的兼容性在开发第一阶段分别验证。

**模式定义**：Desktop 指手机 App 内的图形工作台；CLI 指内嵌终端。Root 是独立权限开关，两种界面都可使用。首版以 Android 8.0+（API 26）、ARM64 为目标，Claude Code 在 Linux 用户态环境中运行；兼容性以真机验证结果为准。

---

## 一、总体架构（四层模型）

```text
1. Flutter / Dart 界面层
   Desktop：图形对话、文件、Diff、工具卡片
   CLI：xterm.dart 终端、手机快捷键栏
                 ↕ HTTP / WebSocket
2. Node.js / TypeScript 本地桥接层
   Fastify、进程管理、会话管理、事件转换
                 ↕ Agent SDK / node-pty
3. 官方 Claude Code 执行层
   交互式 CLI / SDK 会话 → 中转站
                 ↕ MCP stdio（独立 Node.js 工具进程）
4. Kotlin / Android 原生执行层
   无障碍、Intent、截图、Shizuku、RootService
```

Flutter 通过 MethodChannel / EventChannel 与 Kotlin 交换运行时状态和原生调用；MCP 工具进程通过带会话令牌的本机回环 RPC 请求 Kotlin 执行器。原生侧维护设备能力与任务状态，返回执行结果。

---

## 二、 核心模块设计

### 1. 中转站兼容与双模式切换

* **官方执行核心**：
  在 Ubuntu ARM64 环境安装并锁定官方 Claude Code Linux 二进制。可使用官方原生安装方式，或通过 `@anthropic-ai/claude-code` npm 包安装。通过 `ANTHROPIC_BASE_URL` 设置中转地址；鉴权按中转要求选择 `ANTHROPIC_API_KEY`（`x-api-key`）或 `ANTHROPIC_AUTH_TOKEN`（Bearer），每个配置档明确选择一种。
* **兼容性验证**：
  官方 CLI 是接入基础，但中转站仍可能区别处理交互式 CLI、`claude -p` 和 Agent SDK。先验证三条调用路径，再验证流式输出、工具调用、图片输入、模型名称映射、错误响应和长请求。实际通过验证的路径才进入对应模式的发布范围。
* **CLI 模式**：
  使用 Flutter `xterm` 包渲染终端，Ubuntu 内的 `node-pty` 创建真实 PTY 并启动 `claude`。输入输出与窗口尺寸通过 WebSocket 转发，支持 `Ctrl+C`、`Tab`、`Esc` 和方向键。`node-pty` 在 Linux ARM64 环境编译并随运行时交付。
* **Desktop 模式**：
  首选 `@anthropic-ai/claude-agent-sdk` TypeScript SDK，并用 `pathToClaudeCodeExecutable` 指向经过验证的官方 Claude Code 二进制。Bridge 将结构化消息转换为图形界面的流式文本、代码块、Diff、工具状态和提问卡片；按 SDK 权限配置，通过 `canUseTool` 接入需要用户响应的工具请求，通过 `interrupt()` 接入打断。
* **协议备用路径**：
  保留 `claude -p --output-format stream-json --input-format stream-json --verbose --include-partial-messages` 的兼容性验证。若中转仅接受该路径，先核实锁定 CLI 版本提供的审批、提问和取消接口，再决定图形模式的支持范围；单向读取输出流只解决事件展示。
* **双模式互通**：
  统一 Claude 配置目录、工作目录、MCP 配置、模型配置和会话 ID，采用“结束当前执行、持久化、恢复到另一界面”的切换方式。SDK 使用 `resume`，CLI 使用 `claude --resume <session_id>`；同一会话同时只允许一个执行进程持有。跨模式恢复需验证文件修改、工具结果和中断状态。

### 2. 手机操控能力（MCP Server 桥接）

使用官方 MCP TypeScript SDK 实现独立的 Phone MCP Server，通过 stdio 同时供 CLI 和 Agent SDK 调用，再以本机 RPC 转发给 Kotlin 执行器。

* **基础感知工具**：
  * `phone_ui_tree`：通过 AccessibilityService 获取控件树，规范化为 JSON。
  * `phone_screenshot`：返回 MCP 图片内容，交由 Claude 识图。
  * `phone_app_list`：通过 Android PackageManager 获取可见应用列表；按系统版本处理应用可见性限制。
* **基础动作工具**：
  * `phone_tap`、`phone_swipe`、`phone_input`、`phone_key`、`phone_open_app`；优先元素选择器，必要时使用截图坐标。
  * 输入优先使用控件的设置文本动作；遇到自绘控件时，专用输入法通道作为后续扩展。
* **普通通道**：
  AccessibilityService 负责控件树、手势和全局按键；可由系统 Intent 完成的动作优先使用 Intent。
* **截图通道**：
  Android 11+ 可评估 Accessibility 截图 API；较旧版本或其他适用场景使用 MediaProjection，按系统要求取得屏幕采集权限并管理前台服务。受保护窗口、OEM 差异和系统版本都需纳入能力探测。
* **Shizuku 增强通道**：
  使用 Shizuku API + UserService，经 Binder/AIDL 执行 shell 身份可用的系统操作。ADB 启动的服务通常为 shell 身份；具体能力按服务实际身份、Android 版本和 OEM 实测确定。
* **执行状态**：
  每次动作记录任务 ID、调用 ID、所用通道和结果。已执行但回执丢失的动作先核对页面状态，防止切换通道后重复提交。

### 3. Root 模式专属能力设计

Root 模式独立于 Desktop / CLI 界面。检测 `su` 并取得设备 Root 管理器授予的权限后，由独立服务提供增强能力，分两步落地。

1. **优先实现 Root 手机服务**：
   * 使用 `libsu` 的 core/service 模块创建和管理 RootService，Kotlin 经 Binder/AIDL 发起结构化请求。
   * 提供应用安装与管理、系统日志、指定应用的调试文件、系统命令及设备输入等能力；实际可用范围取决于 SELinux、OEM 和 Root 管理器实现。
   * Claude、Node.js Bridge 和界面保持普通身份，Root 操作集中由特权服务执行。PRoot 内的模拟 root 身份与 Android 宿主 Root 分别记录。
2. **随后实现可选 chroot 加速**：
   * 采用小型 C/NDK helper 管理挂载、进入 chroot、进程启动及退出清理，减少 PRoot 的系统调用转译开销；性能收益以实测为准。
   * 只挂载运行需要的系统接口与明确选定的工作目录；挂载清单、目录属主和运行 UID/GID 保持可追踪。
   * helper 完成特权初始化后，清理附加组和 capabilities，并降权启动 Bridge 与 Claude。降权后的目录访问和系统策略需做真机验证。
   * Root 手机服务上线可继续使用 PRoot。chroot 的启动失败、挂载回收和切回 PRoot 独立验收。
3. **原生权限与生命周期控制**：
   * Kotlin/RootService 校验调用方、任务归属、操作类型、参数和目标路径；文件操作解析规范路径，限制访问范围。
   * 支持取消、超时、输出限额、日志脱敏和服务断连恢复。破坏性操作通过明确的产品权限流程处理，命令正则只作为辅助校验。
   * 截图、底层输入和系统属性等按设备能力暴露；设备具有 Root 与所有操作均可执行分别验证。

---

## 三、工程落地路线（分阶段）

1. **Phase 0：CLI / SDK 与中转兼容验证**
   * 在 Ubuntu ARM64 + PRoot 中验证官方 CLI、非交互流式模式和 TypeScript Agent SDK。
   * 验证文本、图片、工具调用、打断、恢复与长请求；形成可用版本组合和中转配置档。
2. **Phase 1：CLI 模式最小可用底座**
   * Flutter + Kotlin 工程集成 PRoot Ubuntu、Node.js 和官方 Claude Code。
   * `xterm` + `node-pty` 跑通终端，完成中转 URL / Key 配置、工作目录和前台运行时服务。
3. **Phase 2：Desktop 图形模式与会话切换**
   * 实现 TypeScript Agent SDK Bridge、结构化事件、消息流、Diff、工具请求和用户提问。
   * 验证 Desktop / CLI 停止后恢复、断线重连、进程退出与数据持久化。
4. **Phase 3：普通手机操控**
   * 接入 MCP SDK、Kotlin 无障碍、Intent 与截图通道。
   * 跑通观察、操作、再次观察的闭环，验证元素定位、中文输入和动作结果。
5. **Phase 4：Shizuku 增强**
   * 接入 Shizuku UserService + Binder/AIDL，验证权限状态和服务失效恢复。
6. **Phase 5：Root 服务**
   * 接入 libsu RootService、结构化系统能力与原生权限控制；继续使用既有 PRoot 运行时。
7. **Phase 6：可选 chroot 加速**
   * 验证 C/NDK helper、挂载、降权、UID/GID 一致性和退出清理；与 PRoot 对照性能后决定发布范围。

## 四、各模块技术栈

整体基线为 **Flutter/Dart + Kotlin + Node.js/TypeScript + 官方 Claude Code**。下表属于设计选型，尚未代表集成完成或真机验证通过。

| 模块 | 技术栈 | 职责与边界 |
|---|---|---|
| App 界面 | Flutter + Dart | 图形对话、设置、文件树、工具卡片、手机和平板布局 |
| 状态管理 | Riverpod 3 | 会话状态、连接、配置、运行时与设备能力状态 |
| 消息与代码展示 | gpt_markdown + re_highlight + Flutter 自定义 Diff 组件 | Markdown、代码高亮、文件修改对比；Diff 组件先采用应用内实现 |
| CLI 终端 | xterm.dart（Flutter `xterm` 包）+ node-pty | Dart 渲染终端，Linux PTY 启动 Claude，WebSocket 转发输入输出和 resize |
| Claude 执行核心 | 官方 Claude Code Linux ARM64 二进制 | 模型请求、代码工具、上下文和原生会话管理 |
| Desktop 控制 | `@anthropic-ai/claude-agent-sdk` TypeScript SDK | 结构化消息、工具请求、提问、打断与恢复 |
| 本地桥接服务 | Node.js 24 LTS + TypeScript | 管理 Claude / PTY 进程、会话、事件转换与配置注入 |
| 应用桥接 API | Fastify + WebSocket + Zod | HTTP 接口、事件推送、请求和响应校验、连接恢复 |
| Flutter 与 Android 通信 | MethodChannel / EventChannel + Kotlin Coroutines | 原生调用、运行时事件和设备状态 |
| 手机工具协议 | 官方 MCP TypeScript SDK + stdio | 独立 MCP 工具进程，同时供 CLI 与 SDK 会话使用 |
| MCP 到原生执行器 | Node.js 本机 RPC 客户端 + Kotlin 回环 RPC 服务 | 绑定本机地址，校验实例令牌、会话和任务归属 |
| 普通手机操控 | Kotlin AccessibilityService + Android Intent | 控件树、元素动作、手势、按键、应用和系统功能入口 |
| 截图 | Accessibility 截图 API / MediaProjection | 按系统版本选择，按系统要求管理屏幕采集权限 |
| Shizuku 增强 | Shizuku API + UserService + Binder/AIDL | shell 身份下可用的系统能力与服务生命周期 |
| 免 Root Linux 环境 | PRoot + Ubuntu 24.04 ARM64 | 运行 Claude、Node.js、Git 与开发工具 |
| Root 权限通道 | libsu core/service + Kotlin + Binder/AIDL | 独立 RootService、结构化系统操作和执行结果 |
| 可选 Root 运行时加速 | 小型 C/NDK helper + chroot + bind mount | 管理挂载、降权启动和清理，独立于 Root 手机服务发布 |
| 数据索引与缓存 | SQLite（Dart sqlite3） | App 会话索引、事件缓存、任务状态；Claude 原生会话记录保持原格式 |
| 普通偏好 | shared_preferences | 界面设置、连接偏好和非敏感配置 |
| 密钥存储 | flutter_secure_storage + Android Keystore | 保存中转凭据，启动时按需交给执行进程，日志脱敏 |
| 后台生命周期 | Kotlin Foreground Service + 按需 WakeLock | 管理运行时、通知、退出和恢复；同时处理系统回收及电池策略 |
| 构建与依赖 | Flutter SDK + Gradle Kotlin DSL + pnpm + Android NDK（后续阶段） | APK、原生层和 TypeScript 构建，锁定依赖与工具链 |
| 自动化验证 | flutter_test + TypeScript 协议/集成测试 + Kotlin JUnit/设备测试 + GitHub Actions | 模块检查、桥接协议、进程生命周期和设备操作验证 |

### 通信链路分工

* **Flutter ↔ Bridge**：HTTP 负责查询和控制，WebSocket 负责流式事件和终端数据。请求 ID、事件序号与终端/会话 ID 用于关联和重连。
* **Flutter ↔ Kotlin**：MethodChannel 发起原生请求，EventChannel 推送运行时与设备状态。
* **Bridge ↔ Claude**：Desktop 使用 Agent SDK；CLI 使用 node-pty 管理交互式进程。
* **Claude ↔ Phone MCP Server**：标准 MCP stdio，工具进程的 stdout 专用于协议，日志写入 stderr。
* **Phone MCP Server ↔ Kotlin**：带实例令牌的本机回环 RPC，原生侧负责实际执行和结果归属。
* **Kotlin ↔ Shizuku / RootService**：Binder/AIDL，权限状态与服务生命周期分别管理。

## 五、关键技术决策

1. **Agent SDK 优先，流式 CLI 保留验证路径**：SDK 提供结构化控制接口；底层执行二进制、SDK 和配置统一锁定为已测组合。中转兼容性实测后确定图形模式实际采用的后端。
2. **Root 服务与 Claude 执行隔离**：模型工作进程保持普通身份，特权服务按类型执行请求；Root 手机能力先落地，chroot 加速后置。
3. **会话切换采用停止后恢复**：统一配置目录、工作目录与会话 ID；原生记录交给 Claude 管理，SQLite 保存 App 侧索引和缓存。
4. **版本以集成验证为准**：Flutter/Dart、Kotlin/Gradle/JDK、Node.js、Claude CLI、Agent SDK、MCP SDK、node-pty、Shizuku 和 libsu 使用可复现的锁定版本。Flutter 稳定版须满足 Riverpod 3 等依赖约束；准确补丁版本在工程初始化和兼容验证后记录。
5. **参考 dsh-Go 的分层，逐模块决定复用**：Flutter 界面、运行时管理与手机执行器可评估复用；引擎相关接口适配到 Claude。若分发包含上游源码的衍生版本，按仓库 AGPL-3.0 许可处理源码及版权声明；Claude Code 的安装、更新与再分发方式单独核对官方条件。

## 六、首轮验证与验收清单

| 验证项 | 通过标准 |
|---|---|
| Ubuntu / PRoot / ARM64 | 官方 Claude 可启动，Node.js Bridge 和 node-pty 可运行 |
| 中转鉴权 | 指定 URL、凭据类型和模型后，CLI / 非交互模式 / SDK 分别记录成功或具体错误 |
| 文本与图片 | 流式文本完整，截图以 MCP 图片内容进入模型并获得正确理解 |
| 工具与提问 | 可读写测试工作区，工具请求和提问完整往返至界面 |
| 取消与恢复 | 可打断当前回合、恢复持久化会话，进程退出状态可追踪 |
| 双模式切换 | Desktop 与 CLI 交替恢复同一测试会话，历史和工具结果一致，无并发写入 |
| 手机动作闭环 | 控件树、截图、点击、滑动、中文输入、按键和打开应用可验证结果 |
| 权限与通道变化 | 无障碍关闭、截图权限失效、Shizuku/Root 服务退出时返回明确状态 |
| 后台生命周期 | 应用切后台与进程回收后，能识别运行状态并恢复连接或会话 |
| Root 与 chroot | 特权服务边界清晰；可选加速通过挂载回收、降权、目录属主和性能对照验证 |

开发顺序：**中转与执行核心验证 → CLI / Desktop 双模式 → 普通手机操控 → Shizuku → Root 服务 → 可选 chroot 加速**。

## 七、参考资料

* [dsh-Go 项目](https://github.com/ccch1mneyyy/dsh-Go)
* [dsh-Go 架构](https://github.com/ccch1mneyyy/dsh-Go/blob/main/docs/architecture.md)
* [dsh-Go Flutter 依赖](https://github.com/ccch1mneyyy/dsh-Go/blob/main/app/pubspec.yaml)
* [Claude Code 安装与平台要求](https://code.claude.com/docs/en/setup)
* [Claude Code CLI 参数](https://code.claude.com/docs/en/cli-reference)
* [Claude Agent SDK](https://code.claude.com/docs/en/agent-sdk/overview)
* [TypeScript SDK API](https://code.claude.com/docs/en/agent-sdk/typescript)
* [SDK 用户输入与工具请求](https://code.claude.com/docs/en/agent-sdk/user-input)
* [中转站连接与鉴权](https://code.claude.com/docs/en/llm-gateway-connect)
* [MCP TypeScript SDK](https://github.com/modelcontextprotocol/typescript-sdk)
* [Shizuku API](https://github.com/RikkaApps/Shizuku-API)
* [libsu](https://github.com/topjohnwu/libsu)

