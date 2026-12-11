# 修改计划

> 记录准备做的修改。每一项写清楚：改什么、为什么改、改哪些文件、怎么验收。
> 状态：**待做** / **进行中** / **已完成**

---

## 修改 1：在设置页说明四个「手机能力」的用途 · 待做

### 为什么改

设置页「手机能力」里有四张卡片：无障碍、截屏、Shizuku、Root 服务。现在每张卡片下面只有一行技术说明，普通用户看不懂开了有什么用：

| 能力 | 现在的说明（中文） | 问题 |
| --- | --- | --- |
| 无障碍 | 界面元素树、手势和系统按键 | 用户不知道"界面元素树"是什么 |
| 截屏 | 无障碍截图或 MediaProjection | MediaProjection 其实还没实现，这句话会误导用户 |
| Shizuku | 可选的 Shell 身份 UserService | 全是术语 |
| Root 服务 | 可选的 Android 主机 root · 非 PRoot root | 看不出它和 App 里的 Linux 环境有什么区别 |

用户也不知道这几项之间有依赖：截屏要先开无障碍，Shizuku 要先装 Shizuku App。

截屏卡片还会让人误以为要单独申请。实际上，截屏权限在申请无障碍时已经一起申请了（`accessibility_service.xml` 里写了 `canTakeScreenshot="true"`）。在 Android 11 及以上，开了无障碍，截屏就自动能用。截屏卡片上的「请求」按钮也不会申请任何权限，只是查一下当前状态。截屏卡片保留，但说明里要讲清楚这一点。

### 改成什么样

1. **把卡片上的一行说明改成大白话**，一眼能看懂用途：

   | 能力 | 新的一行说明（中文） | 英文 |
   | --- | --- | --- |
   | 无障碍 | 让 AI 看懂屏幕内容，并帮你点击、滑动、输入文字 | Lets the AI read the screen and tap, swipe and type for you |
   | 截屏 | 让 AI 截图查看屏幕。Android 11+ 开启无障碍后自动可用，无需单独申请 | Lets the AI take screenshots. On Android 11+ it turns on with Accessibility; no separate permission needed |
   | Shizuku | 可选：让 AI 以 ADB 权限执行系统命令，需要安装 Shizuku | Optional: run system commands with ADB-level access; needs the Shizuku app |
   | Root 服务 | 可选：让 AI 以 root 权限执行命令，需要手机已 root | Optional: run commands as root; requires a rooted phone |

   卡片前面仍然显示「可用 · 」或「未启用 · 」。

2. **每张卡片加一个「ⓘ」按钮**，点开后弹出底部面板（BottomSheet），内容分三段：

   - **开启后 AI 能做什么**
   - **开启前需要准备什么**
   - **注意事项**

   四个面板的内容：

   **无障碍**
   - 能做什么：读取当前屏幕上的按钮、文字和输入框；点击、滑动；往输入框里填文字；按返回、主页、最近任务、下拉通知栏。
   - 需要准备：在系统「无障碍」设置里找到 Claude Code Go 并打开。
   - 注意：这是让 AI 操作手机的基础。不开的话，点击、滑动、输入、截屏都用不了。

   **截屏**
   - 能做什么：截取当前屏幕给 AI 看。适合按钮没有文字、只能看图判断的情况。
   - 需要准备：只要开启无障碍就行，不用再单独申请截屏权限。手机系统需要 Android 11 或更高。
   - 注意：Android 10 及以下可以开无障碍，但不支持截屏。银行、支付等受保护的页面可能截不到。

   **Shizuku**
   - 能做什么：以 ADB 调试身份执行系统命令，比如安装/卸载应用、修改系统设置、查看系统状态。
   - 需要准备：安装 Shizuku（v13 或更高）并让它保持运行，然后在 Shizuku 里给本 App 授权。
   - 注意：权限比普通 App 大。不需要执行系统命令就不用开。

   **Root 服务**
   - 能做什么：以 root（最高权限）执行命令，几乎可以修改系统的任何东西。
   - 需要准备：手机已经 root（比如装了 Magisk），并在弹窗里允许本 App。
   - 注意：这是真正的手机 root，和 App 内 Linux 环境里模拟出来的 root 不是一回事。权限最大、风险最高，不需要就别开。

3. **分组说明顺便补一句**，放在「手机能力」标题下面现有说明之前：

   - 中文：开启后 AI 才能操作你的手机。一般只开「无障碍」和「截屏」就够了。
   - 英文：These let the AI operate your phone. Accessibility and Screen capture are enough for most uses.

### 要改的文件

| 文件 | 改动 |
| --- | --- |
| [apps/mobile/lib/ui/settings_screen.dart](../apps/mobile/lib/ui/settings_screen.dart) | `_capability()` 多接收一个「详细说明」参数，在操作按钮前加 `IconButton(Icons.info_outline)`，点开 `showModalBottomSheet` 显示说明；四处调用改用新文案 |
| [apps/mobile/lib/l10n/translations.dart](../apps/mobile/lib/l10n/translations.dart) | 加上新的英文文案和对应中文；删掉不再使用的旧文案（约第 112–120 行） |

不改原生代码（Kotlin），也不改各项能力的实际行为。

### 验收

- 中文和英文界面下，四张卡片的说明都是新文案，没有漏翻译的英文。
- 点每张卡片的「ⓘ」都能弹出对应说明，内容和上面一致，可以滑动关闭。
- 截屏卡片的说明里写明：Android 11+ 只需开启无障碍，不用单独申请。
- 「ⓘ」按钮在 App 忙碌（`c.busy`）时也能点；原来的「打开设置 / 请求」按钮行为不变。
- 小屏手机上卡片不溢出：标题、说明、ⓘ 和操作按钮都能显示完整。
- `flutter analyze` 和 `flutter test` 通过。

---

## 修改 2：CLI 终端里的文字全部带下划线 · 待做

### 现象

切到 CLI 模式后，Claude Code 输出的几乎所有文字下面都有下划线，颜色也偏暗。截图里的 `Claude Code v2.1.337`、`hello`、`Hi! What can I help you with today?` 都是这样。

### 原因

问题在终端组件 `xterm` 4.0.0，不在我们自己的代码里。

- Claude Code 启动时会发一条终端控制指令 `ESC [ > 4 ; 2 m`，意思是"开启增强按键模式"（xterm 的 modifyOtherKeys）。这一步是推断，需要抓一次原始输出确认，见下面的「做法」第 3 步。
- xterm 4.0.0 解析时把开头的 `>` 记了下来，但处理末尾 `m` 的函数 `_csiHandleSgr` 完全不看这个前缀，把这条指令当成普通的「设置文字样式」，参数是 4 和 2：
  - 4 = 下划线
  - 2 = 变暗
- Claude Code 之后改样式时只改颜色，不会发"全部重置"，所以下划线和变暗一直留着，整屏文字都受影响。

相关代码（pub 缓存里的 xterm-4.0.0）：
- `lib/src/core/escape/parser.dart` 第 222–226 行：记下前缀 `>`
- 同一文件第 279 行：`m` 直接交给 `_csiHandleSgr`
- 同一文件第 410 行起：`_csiHandleSgr` 没有检查 `_csi.prefix`

### 做法

1. 把 xterm 4.0.0 复制到 `apps/mobile/third_party/xterm/`，在 `apps/mobile/pubspec.yaml` 里用 `dependency_overrides` 指向它。修改 3 也要改 xterm，两个修改共用这一份副本。
2. 在副本的 `_csiHandleSgr` 开头加一个判断：如果 `_csi.prefix != null`（也就是 `>`、`?` 这类带前缀的指令），直接忽略，不改文字样式。
3. 动手前先确认原因：在 [terminal_pane.dart:99](../apps/mobile/lib/ui/terminal_pane.dart#L99) 临时把收到的原始数据打到日志里，看里面是否有 `\x1b[>4;2m`。如果不是这条，就按实际看到的指令调整第 2 步。
4. 在副本目录里写一个 `PATCHES.md`，记录改了什么、为什么改，方便以后升级 xterm 时对照。

备选做法：不复制 xterm，在 [terminal_pane.dart:99](../apps/mobile/lib/ui/terminal_pane.dart#L99) 写入终端之前，先把 `ESC [ > … m` 这类指令过滤掉。缺点是一条指令可能被拆在两段数据里，要自己拼接，容易漏。而且修改 3 无论如何都要改 xterm，所以不推荐。

### 要改的文件

| 文件 | 改动 |
| --- | --- |
| `apps/mobile/third_party/xterm/`（新增） | xterm 4.0.0 副本，修好 `_csiHandleSgr` |
| [apps/mobile/pubspec.yaml](../apps/mobile/pubspec.yaml) | 加 `dependency_overrides: xterm: path: third_party/xterm` |
| [apps/mobile/lib/ui/terminal_pane.dart](../apps/mobile/lib/ui/terminal_pane.dart) | 只在第 3 步临时加日志，确认后删掉 |

### 验收

- 进入 CLI，Claude Code 的欢迎界面、输入的内容和 AI 回复都没有下划线，也不再整体变暗。
- 本来就该有下划线的地方，比如链接，仍然显示下划线。
- 给副本加一个单元测试：写入 `\x1b[>4;2m` 后再写文字，文字没有下划线；写入 `\x1b[4m` 后再写文字，文字有下划线。
- `flutter analyze` 和 `flutter test` 通过。

---

## 修改 3：CLI 终端弹出的是「安全键盘」，改成普通键盘 · 待做

### 现象

在 CLI 里点终端打字，输入法会切成安全键盘（密码键盘）：没有联想、中文不好打，有的输入法还会提示"正在输入密码"。安全键盘只应该出现在填 API Key 这类隐私内容的地方。

### 原因

还是 xterm 4.0.0 的问题。它在 `lib/src/ui/custom_text_edit.dart` 第 162–169 行把输入框写死成：

```dart
autocorrect: false,
enableSuggestions: false,
enableIMEPersonalizedLearning: false,
```

而我们在 [terminal_pane.dart:241](../apps/mobile/lib/ui/terminal_pane.dart#L241) 传的 `keyboardType: TextInputType.text` 改变不了这几项。

在安卓上：
- Flutter 遇到 `enableSuggestions: false`，会给输入框加上「可见密码」类型（`TYPE_TEXT_VARIATION_VISIBLE_PASSWORD`）。
- `enableIMEPersonalizedLearning: false` 会加上「无痕模式」标记。

国内大多数输入法（搜狗、讯飞、系统自带输入法等）看到这两个标记，就会切成安全键盘。

### 做法

1. 在修改 2 的 xterm 副本里，给 `TerminalView` 和 `CustomTextEdit` 加两个参数：
   - `enableSuggestions`，默认 `true`
   - `enableIMEPersonalizedLearning`，默认 `true`

   `autocorrect` 保持 `false`，避免输入法自动改词，把错的内容发给终端。
2. 把这两个参数透传到 `TextInputConfiguration`。
3. [terminal_pane.dart:236](../apps/mobile/lib/ui/terminal_pane.dart#L236) 的 `TerminalView` 不用额外改，用默认值即可。如果想写清楚，可以显式传 `enableSuggestions: true`。
4. API Key 等隐私输入框不动，继续用安全键盘：[model_connection.dart:388](../apps/mobile/lib/ui/model_connection.dart#L388) 和 [settings_screen.dart:726](../apps/mobile/lib/ui/settings_screen.dart#L726) 已经用 `obscureText` 处理过了。

### 要改的文件

| 文件 | 改动 |
| --- | --- |
| `apps/mobile/third_party/xterm/lib/src/ui/custom_text_edit.dart` | 新增两个参数，透传到 `TextInputConfiguration` |
| `apps/mobile/third_party/xterm/lib/src/terminal_view.dart` | `TerminalView` 新增同名参数，传给 `CustomTextEdit` |
| `apps/mobile/third_party/xterm/PATCHES.md` | 记录这次改动 |

### 验收

- CLI 里点终端，弹出的是普通键盘，有联想，不提示"正在输入密码"。至少在两种输入法上试过，比如搜狗和系统自带输入法。
- 中文拼音能正常上屏；英文、数字、退格、回车都正常。
- 选中联想词后，终端里不会出现重复字符或多余的退格。
- 底部的 Ctrl、Esc、Tab、方向键等快捷键行为不变。
- 设置页和模型连接页的 API Key 输入框仍然是安全键盘。

---

## 修改 4：删除「Bridge restarted」提示 · 待做

### 现象

会话里出现英文提示：

> Bridge restarted; prior executor state is unknown. Inspect running Claude processes before resuming explicitly.

后台服务被杀掉几次，就会叠几条一样的提示。

### 为什么删

- **出现得很频繁**：后台服务（Bridge）被直接杀掉时就会出现，比如 App 被划掉、被系统省电清理、更新或强行停止。在手机上这很常见。
- **建议没法照做**：它让用户"先检查还在运行的 Claude 进程"，但手机用户做不到。而且 Bridge 被杀时，它带着的 Claude 进程也已经一起结束了，没什么可检查的。
- **没有翻译，还会重复**，看起来像出了大问题。
- **删了不影响使用**：代码里没有地方读这条提示，测试也没用到它。会话被标成出错后，也照样能继续发消息、开 CLI。

### 做法

只删 [packages/bridge/src/store.ts:93](../packages/bridge/src/store.ts#L93) 这一行：

```ts
this.append(s.id, 'system', {message: 'Bridge restarted; prior executor state is unknown. Inspect running Claude processes before resuming explicitly.'});
```

第 92 行（把会话状态从「正在运行」改成「出错」）和第 94 行（通知界面状态变了）**保留**。删了这两行，被杀掉的会话会一直显示「正在运行」，看起来像卡住了。

已经存进会话记录里的旧提示不处理，只是以后不再产生新的。

### 要改的文件

| 文件 | 改动 |
| --- | --- |
| [packages/bridge/src/store.ts](../packages/bridge/src/store.ts) | 删除第 93 行 |

### 验收

- 在会话运行中（比如开着 CLI）把 App 从最近任务划掉，再打开：不再出现这条提示，会话可以继续发消息、开 CLI。
- 会话状态不会一直停在「正在运行」。
- 在 `packages/bridge` 下运行 `pnpm test`，测试通过。
