# 改进清单

> 目标：用户打开 App 后选择图形界面或 CLI，填入官方或中转站的地址和 Key，就能直接使用。
>
> 来源：用户提出的需求（标注 **【需求】**）和代码审查发现（标注文件与行号）。审查只读了代码，没有在设备上运行验证。

优先级：**P0** 阻碍"填完就能用"，**P1** 明显影响体验或稳定性，**P2** 细节优化。

---

## 一、新功能需求

### 1.1 API Key 输入框加「粘贴」按钮【需求】 · P0

- 位置：`apps/mobile/lib/ui/settings_screen.dart` 的 `_field('credential', …)`，以及 API 地址输入框。
- 做法：在输入框 `suffixIcon` 里放两个按钮：粘贴（`Clipboard.getData(Clipboard.kTextPlain)`）和显示/隐藏。
- 粘贴时自动 `trim()`，去掉首尾空格和换行。从网页复制的 Key 经常带空格。
- 粘贴后显示一个 SnackBar「已粘贴」。剪贴板为空时提示「剪贴板没有文本」。
- 可选：如果粘贴的内容像 URL，而当前在 Key 框里，提示「这看起来是地址，是否填到 API 地址？」。

### 1.2 支持更多协议：Anthropic / OpenAI Chat Completions / OpenAI Responses【需求】 · P1

**背景：** 官方 Claude Code CLI 和 Agent SDK 只会发 Anthropic Messages 格式的请求（`POST {base}/v1/messages`）。要接 OpenAI 兼容的中转，需要在本地做协议转换。

**方案：** 在 Bridge 里加一个本地协议适配层。

```
Claude Code CLI / Agent SDK
      │  Anthropic Messages (ANTHROPIC_BASE_URL=http://127.0.0.1:<随机端口>)
      ▼
Bridge 内置适配器（仅监听 127.0.0.1，带随机令牌）
      │  按配置转换为：
      ├─ anthropic      → 原样转发
      ├─ openai-chat    → POST {base}/v1/chat/completions
      └─ openai-responses → POST {base}/v1/responses
      ▼
官方 / 中转站
```

- 图形界面和 CLI 底层都是同一个 CLI，所以一个适配器就能覆盖两种模式。
- 配置结构改动：
  - `packages/bridge/src/config.ts`：在 `profileSchema` 里加 `protocol: 'anthropic' | 'openai-chat' | 'openai-responses'`，默认 `anthropic`。
  - Flutter 端：`ConnectionProfile`（`apps/mobile/lib/models.dart`）和 `toPublicJson` 加同名字段。
  - 设置页：加「协议」下拉框。选择 OpenAI 类协议时，认证方式固定为 Bearer，并隐藏「认证方式」下拉框。
- 转换需要覆盖的内容（任何一项缺失，CLI 都会出错）：
  - system / messages / 多模态图片块的映射。
  - 工具定义（`tools` ↔ `functions`/`tools`）、`tool_use` ↔ `tool_calls`、`tool_result` ↔ `role: tool` 或 `function_call_output`。
  - 流式 SSE 事件：把 OpenAI 的 delta 重组为 `message_start` / `content_block_start` / `content_block_delta` / `content_block_stop` / `message_delta` / `message_stop`。工具参数的 JSON 分片要正确拼接。
  - `stop_reason` 映射：`stop`→`end_turn`，`length`→`max_tokens`，`tool_calls`→`tool_use`。
  - usage（input/output tokens），以及 `max_tokens` 和 `max_completion_tokens` 的差异。
  - thinking 块：OpenAI 侧没有对应字段，丢弃或转成 reasoning 摘要。
  - CLI 会调用的 `count_tokens` 接口：对 OpenAI 协议做本地估算，或者直接返回 404 让 CLI 回退。
  - 错误映射：401、429、5xx 转成 Anthropic 错误结构，让 CLI 的重试逻辑正常工作。
- 测试：每种协议准备一组录制好的 SSE fixture（纯文本、单工具、并行工具、中途报错），做单元测试。
- 界面提示：选择 OpenAI 协议时提示「非 Claude 模型的工具调用能力可能较弱，复杂任务效果因模型而异」。

### 1.3「获取模型」按钮 + 多选加入模型列表【需求】 · P0

- 设置页在「模型」区域加「获取模型」按钮。点击后，按当前协议、地址、Key 去请求模型列表：

| 协议 | 请求 | 认证 | 解析 |
|---|---|---|---|
| anthropic | `GET {base}/v1/models?limit=1000` | `x-api-key` 或 `Authorization: Bearer`，加 `anthropic-version: 2023-06-01` | `data[].id`，`has_more` / `last_id` 分页 |
| openai-chat / responses | `GET {base}/v1/models` | `Authorization: Bearer` | `data[].id` |

- 请求直接由 Flutter 发出（已依赖 `http` 包）。这样运行环境还没装好时也能先配模型。超时设为 15 秒。
- 返回后弹出底部面板：
  - 顶部有搜索框，模型多时可以过滤。
  - 列表带复选框。已加入的模型默认勾选。
  - 提供「全选 / 全不选」，以及「只看 claude-*」之类的快捷筛选。
  - 点确认后，把勾选的模型写入配置的 `models: List<String>`。
- 模型输入框改成「下拉选择 + 自定义输入」（Autocomplete 或 DropdownMenu with `enableFilter`）。
  - 选项来自 `models` 列表。
  - 仍允许手填，因为有些中转不提供 `/models` 接口。
- 错误提示要具体：
  - 401/403：「Key 无效或没有权限」
  - 404：「该地址不支持获取模型列表，请手动填写模型名」
  - 网络错误：「无法连接到 API 地址」
  - 返回内容不是 JSON：「地址可能填错了（返回的不是 API 数据）」
- 获取成功本身就证明地址和 Key 有效，可以顺便当作「测试连接」用（见 2.1）。

---

## 二、首次使用流程

### 2.1 Key 不填也能"连接成功" · P0
- 现状：Key 字段不是必填（`settings_screen.dart:394`）。Key 为空时 `connect()` 会跳过向 Bridge 下发配置（`workspace_controller.dart:462`），仍显示「已连接」。之后新建会话或发消息时，Bridge 报英文错误 `Submit profile credentials before starting an executor`。
- 建议：Key 改为必填。保存前做一次「测试连接」（复用 1.3 的模型列表请求，或发一个 `max_tokens: 1` 的请求），失败时直接在表单里提示。

### 2.2 改成三步引导 · P0
现在安装环境、填配置、选模式分散在欢迎页、设置页和新建会话对话框里。建议改成：
1. **安装运行环境**：现有的 `runtime_setup_card.dart`。
2. **连接模型**：协议、API 地址（带「官方」快捷按钮）、Key（带粘贴按钮）、获取模型、测试连接。
3. **选择界面**：图形界面或 CLI，两个大卡片，各配一句说明。选择会被记住，作为新建会话的默认值。

引导完成后直接创建第一个会话并进入。

### 2.3 默认模型两处不一致且过时 · P0
- Flutter 默认 `claude-sonnet-4-5`（`apps/mobile/lib/models.dart:120`），Bridge 默认 `claude-sonnet-4-6`（`packages/bridge/src/config.ts:25`）。
- 统一到一个常量，并结合 1.3 改成下拉选择。

### 2.4 中转只提供一个模型时，辅助模型调用失败 · P1
- Bridge 会清掉所有 `ANTHROPIC_*` 环境变量（`config.ts:64`），用户没办法设置 `ANTHROPIC_SMALL_FAST_MODEL` / `ANTHROPIC_DEFAULT_HAIKU_MODEL`。CLI 的后台任务（生成标题、摘要等）调用 Haiku 时，中转可能报「模型不存在」。
- 建议：加「辅助模型」选项（从 1.3 的模型列表里选），留空时使用主模型。由 Bridge 写入对应的环境变量。

### 2.5 API 地址格式容错 · P1
- 很多中转文档给的地址是 `https://xxx/v1`，可能被拼成 `/v1/v1/messages`（这一点还没对照 SDK 源码确认）。
- 建议：保存时按协议规范化地址，去掉末尾的 `/`。Anthropic 协议去掉末尾的 `/v1`；OpenAI 协议统一保存为不带 `/v1` 的形式，由适配层拼接。
- 输入框下方实时预览最终请求地址，例如「将请求：https://xxx/v1/messages」。

### 2.6 CLI 首次启动卡在初始化提示 · P1
- 配置目录是全新的，用户在手机上要依次处理主题选择、「检测到自定义 API Key」确认、目录信任对话框。
- 建议：Bridge 启动 CLI 前预先写好配置，包括主题、已完成初始化标记、已批准的 Key 后缀、工作区信任，跳过这些交互。

### 2.7 多个内置环境配置之间切换会 401（推断）· P1
- 令牌按配置分别保存，但运行环境只有一个。如果它已经用旧令牌在跑，新配置的健康检查能通过，连接时却会 401（`workspace_controller.dart:318-351`）。
- 建议：Bridge 令牌和 Phone 令牌按安装保存，不按配置保存。

---

## 三、界面与交互

| # | 问题 | 建议 | 优先级 |
|---|---|---|---|
| 3.1 | 设置页太杂：语言、配置切换、环境安装、模型、手机能力、高级设置挤在一页，还有两个保存按钮 | 拆成「模型连接 / 手机能力 / 高级 / 关于」，只留一个主按钮「保存并连接」 | P1 |
| 3.2 | 「图形界面 / CLI」只能在新建会话对话框里选 | 放进引导（2.2），会话顶栏可以一键切换 | P1 |
| 3.3 | 切换配置时未保存的修改直接丢掉；新建的配置保存前不出现在下拉框里，下拉框显示为空 | 有修改时提示「放弃修改？」；新配置立即显示为「未保存的配置」 | P1 |
| 3.4 | 会话不能删除或重命名；不填名称时显示写死的英文 "New session" | 长按会话：重命名、删除。默认标题改成首条消息摘要，或者「会话 + 时间」 | P1 |
| 3.5 | 离开终端后 `claude` 进程仍在运行，开的会话越多占用越多（`packages/bridge/src/server.ts:111`） | 闲置 N 分钟后自动结束，或者限制同时运行的 CLI 数量 | P1 |
| 3.6 | Android 13+ 没有申请通知权限，前台服务通知不显示，用户看不到通知里的「停止」和「取消」按钮 | 首次启动运行环境前申请 `POST_NOTIFICATIONS` | P1 |
| 3.7 | 口号占空间：设置页标题「打造你的工作区」、欢迎页「好想法，随时开始」、侧栏「随时随地，开始构建」 | 换成状态信息（当前模型、连接状态）或者删掉 | P2 |
| 3.8 | 欢迎页「设置连接」和安装卡片里的「模型设置」做的是同一件事 | 只保留一个 | P2 |
| 3.9 | 终端快捷键栏缺少常用键 | 增加 `/`、`Shift+Tab`（切换模式）、`Ctrl+R`、粘贴按钮 | P2 |

---

## 四、界面文本

| 现在 | 问题 | 建议 |
|---|---|---|
| 中转 API 密钥 / 中转认证令牌 / 中转认证 | 官方用户也看到「中转」 | API Key / 认证令牌 / 认证方式 |
| 兼容 Anthropic 的基础 URL | 拗口，而且加了 OpenAI 协议后不准确 | API 地址（官方或中转） |
| 模型标识 | 不够直白 | 模型 |
| Bridge 已就绪 · 尚未选择会话 | 开发术语 | 已就绪，请新建会话 |
| 正在连接 PTY… | 开发术语 | 正在启动终端… |
| 两个界面共享同一个 Claude 会话。同一时间只有一个执行器处于活动状态。 | 难懂 | 图形界面和 CLI 可随时切换，对话记录互通 |
| 独立客户端 · 协议 v1 · 0.2.0 / 以设备验证结果为准 | 开发说明 | 只保留版本号 |
| 图形工作区 vs 图形界面 | 同一概念两种叫法 | 统一为「图形界面」 |
| 通知 "Local Bridge is ready" | 术语，且未翻译 | Claude Code 正在运行 |
| Bridge 报错原文，如 "Request failed schema validation" | 英文，且不说明是哪个字段出错 | Bridge 返回错误码和字段名，App 按错误码显示中文 |

其他：
- `apps/mobile/lib/l10n/translations.dart` 里还留着一条 0.1.0 的过期翻译，需要清理。
- 已核对：界面里通过 `tr()` 用到的文案都有中文翻译。

---

## 五、代码逻辑

### 高优先级（P1）
1. **CLI 会话可能永久打不开**（`packages/bridge/src/executor.ts:120-128`）。新建 CLI 会话后，`--session-id` 生成的 ID 立刻被保存。如果第一轮对话之前就退出，之后每次都用 `--resume` 打开一个不存在的会话，CLI 立即退出。
   - 修复：有了对话记录之后再保存 ID；或者 resume 失败时回退到 `--session-id`。
2. **Bridge 可能永久启动不了**（`packages/bridge/src/store.ts:34-37`）。锁文件为空时 PID 为 0，或者 Android 复用了进程号，都会被当成「另一个 Bridge 正在运行」，一直报 `STATE_LOCKED`，用户自己无法恢复。
   - 修复：PID 为 0、NaN 或 EPERM 时视为失效锁；另外核对 `/proc/<pid>/cmdline`。
3. **每条事件都同步写盘**（`packages/bridge/src/store.ts:91-98`）。每个流式文字片段和每段终端输出都会写文件并 fsync；会话超过 2000 条事件后，每次追加都重写整个文件，手机上会明显卡顿。
   - 修复：批量写入，例如每 200ms 一次；用追加写代替整文件重写；终端输出合并后再写。
4. **本地端口可能被其他应用抢占**（`RuntimeHealth.kt:19-29`、`RuntimeService.kt:63-64`）。如果别的应用先占用 8765，健康检查会把 Bridge 令牌发给它，并判定为「就绪」。写好的 `requireFreePort` 没有被调用。
   - 修复：启动前检查端口，或者使用随机端口；健康检查改成质询-应答。
5. **手机控制调用满 512 次后永久失效**（`RpcPolicy.kt:56-57`、`NativeHub.kt:46,55`）。`CallLedger` 从不清理，执行器又被缓存复用，重启 RPC 也恢复不了。
   - 修复：按时间淘汰旧记录，或者每次启动 RPC 时新建 ledger。
6. **停止后立刻启动会冲突**（`RuntimeService.kt:88-96`）。旧进程还在退出，新的 Bridge 就启动了，可能端口冲突，或者健康检查被旧进程回应。
   - 修复：等旧进程退出（加超时）后再启动。

### 中低优先级（P2）
- **「Replay gap」提示越积越多。** 每次重新完整加载会话，都会新写一条，而且会持久化。
- **没有令牌时仍注册 phone MCP。** 没有手机 RPC 令牌时仍然注册，每个会话都会显示一个失败的 MCP 服务。
- **第二个终端连接被拒。** 同一会话在启动 CLI 的过程中，第二个连接会收到 `EXECUTOR_BUSY`，界面显示「终端连接失败」（`executor.ts:116`）。应让它等待正在进行的启动完成。
- **安装相关的磁盘操作在主线程**，旧版本运行环境升级后也不会被删除。
- **安装进度写盘太频繁。** 每 200ms 带 fsync 写一次状态文件，只在阶段变化时持久化就够了。
- **无障碍点击基本失效。** 节点 ID 在任何界面变化后就失效，有动画的页面上点击基本都会失败。
- **release 构建配置有问题。** 允许明文访问 10.0.2.2，而且没有配置签名。
- **令牌最小长度不一致。** `server.ts:33` 是 16，`start-bridge.mjs:13` 和 `doctor.mjs:19` 是 24。
- **代码重复和写死的值。**
  - 版本号 `0.1.0` / `0.2.0` 写死在多处，应从 `package.json` 读取。
  - 环境变量过滤的正则重复了两次（`config.ts:64`、`config.ts:75`）。
  - MCP 配置 JSON 构建了两次（`executor.ts:121-125`）。
- **启动检查读整个可执行文件。** `start-bridge.mjs:18` 为了检查文件是否存在，把整个 `claude` 可执行文件读进内存，改用 `access()` 即可。

---

## 六、建议实施顺序

1. **第一批（直接提升「填完就能用」）**：1.1 粘贴按钮、1.3 获取模型、2.1 Key 必填 + 测试连接、2.3 默认模型、四 文案。
2. **第二批（中转兼容）**：2.4 辅助模型、2.5 地址规范化、2.6 预先写好 CLI 首次启动配置、2.2 三步引导。
3. **第三批（稳定性）**：五 高优先级 1–6。
4. **第四批（新协议）**：1.2 OpenAI Chat / Responses 适配层。工作量最大，需要单独设计和测试。
5. **其余**：三、五 中的 P2 项。
