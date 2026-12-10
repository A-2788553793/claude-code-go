# 附件方案对照：0.2.0 独立运行开发版

本工程是按附件分层独立实现的源码版本。**源码已实现、自动测试通过、可安装 APK、真机通过**是四种不同状态，本表不将它们混为一谈。

| 原方案阶段 | 本版已有实现 | 仍需补齐的发布验收 |
| --- | --- | --- |
| Phase 0：官方核心/中转 | 锁定官方 CLI 与 SDK；真实 ARM64 CLI、PTY、SDK 启动；CLI stream-json / SDK / Bridge 三条合成 SSE 路径；真实中转探针 | 使用者中转的交互式 CLI、工具/图片、长请求、取消、错误映射与模型名称实测 |
| Phase 1：CLI 底座 | xterm.dart 终端、真实 node-pty、WS 输入/resize、快捷键；配置档；APK内置独立 PRoot/Ubuntu/Node/Claude/Bridge，离线安装、校验/取消/重试、内部令牌、前台自动启动与鉴权健康检查 | ARM64实体设备/OEM验收、长时后台寿命、系统回收；Android模拟器结果与APK证据单列于验收记录 |
| Phase 2：Desktop/切换 | 图形对话、Markdown/代码/Diff/工具/提问卡；SDK 审批/取消；持久事件回放；停止后恢复、单执行租约 | 官方真实历史在 Desktop/CLI 交替后的完整一致性、异常退出和跨设备状态；目前以注入测试和合成 API 验证为主 |
| Phase 3：普通手机 | 独立官方 MCP stdio 服务；Kotlin 无障碍树/代际节点/手势/输入/按键/应用启动；API30+ 截图转 MCP image | Android 真机观察→动作→再观察、中文输入/OEM；API26–29 MediaProjection、专用 IME 延后 |
| Phase 4：Shizuku | 真实 API + UserService + Binder/AIDL；身份/连接状态、限时/限输出 shell | 真机授予/撤销/服务死亡/系统版本与 OEM 差异 |
| Phase 5：Root | 真实 libsu core/service + RootService + AIDL；Root 独立开关，Bridge 与 Claude 不经特权服务启动；显式 root shell 通道 | Root 管理器/SELinux/UID/后台生命周期；安装管理/调试文件等专用结构化工具可在现有执行器上继续扩展 |
| Phase 6：chroot | 未进入本版；接口保留 PRoot 作为现有运行环境选择 | NDK helper、挂载清单/回收、降权、属主与性能对照全部后续实施 |

## 相对设计选型的有意收敛

- 事件与会话索引先用原子 JSON + JSONL，已有序号、崩溃尾部恢复与断线回放；SQLite 索引/缓存迁移后续实施。Claude 自己的会话仍由官方核心保存。
- Markdown 使用成熟的 Flutter Markdown 组件与代码高亮；保留应用内 Diff 卡，不为复刻选型增加未验证依赖。
- 原生异步任务采用 Android 主线程 Handler 与受控 Executor/Future；没有为了技术栈列表单独引入 Coroutines。
- Root/Shizuku 先以明确通道的有界系统命令打通；不会因为某次调用失联而自动换通道重放。
- 执行结果不明会呈现 outcome_unknown；进程直接子进程的限时退出不等于整棵后代进程树已回收。
- 原生幂等账本覆盖进程存活期；App 进程崩溃后的跨进程持久幂等留待后续。
- 不包含 DSH/dsh-Go 的上游源码、账号配置、二进制或 rootfs；不修改当前运行中的 DSH。

## 复现入口

- [安装与运行](../README.md)
- [验收记录](validation.md)
- [HTTP / WS / 原生协议](protocol.md)
- [Android 实现说明](../apps/mobile/android/README.md)
- [Android 编译证据](../apps/mobile/android/VALIDATION.md)
- [原始附件副本](original-plan.md)
