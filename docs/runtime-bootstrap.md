# 受管本机运行环境（0.2.1）

## 用户体验

完整 ARM64 APK 包含离线环境。首次打开，在首启卡片点击安装并启动；App 展示校验、解压、验证阶段的实际进度与空间信息。安装完成后创建独立 Bridge / Phone RPC 随机令牌并存入安全存储，由原生前台服务启动，经过带 Bearer 的真实健康检查后连接。用户只需再配置模型服务，不需要终端、DSH、Termux 或手填可执行路径。

取消或失败不会把配置标为已完成；再次安装可重试。已启用受管自动启动的配置在 App 重开时恢复；旧的非受管/远程配置不隐式启动本机服务。仅启动进程不等于服务就绪，健康检查失败会显示错误。界面语言继续默认中文，并支持即时中英切换。模型输出、代码与原始终端内容保持原文。

## 布局与可信来源

- APK assets/bootstrap/manifest.json：schemaVersion、runtimeVersion、ABI、归档 SHA256/字节数/解压常规文件总字节数和固定 guest 入口。
- APK assets/bootstrap/runtime.payload（内容为 gzip 压缩 tar）：Ubuntu base 24.04、Node 24.22.1、官方 Claude 2.1.337、Bridge/Phone MCP 生产 bundle、Linux glibc node-pty 及其运行依赖。来源和哈希由 [运行时构建规范](../runtime/README.md) 与锁文件固定。
- APK nativeLibraryDir/libccg_proot.so / libccg_loader.so：由锁定源码使用 Android NDK 为目标 ABI 编译，以此启动 Linux guest；不是把另一个 App 的二进制路径硬编码进新 App。
- 安装目录：本 App filesDir/managed-runtime/versions/<version-id>/rootfs；独立 staging 完整验证后原子发布。
- 持久 HOME：本 App filesDir/runtime 映射到 guest /claude-code-go；其 workspace 映射到 /workspace，升级运行时不以清空用户代码为代价。

归档提取拒绝父路径穿越、设备节点及通过符号链接父目录写入。允许 guest 内需要的合法绝对/相对符号链接，但不把它们当作宿主写入入口。空间预检使用 manifest 中实际归档/解压大小并留余量；未完成的目录不作为可启动版本。显式取消/异常只处置本次 App 管理的临时路径。

## 令牌与服务

Bridge/Phone RPC 令牌各自独立，不是用户 API Key，不出现在启动参数或普通日志。Phone RPC 与 Bridge 均绑定本机回环。模型凭据仍由 App 安全存储，在连接时提交给 Bridge；Bridge 重启后需要重新提交，服务端不落盘存 API Key。

PRoot/loader 来自 APK 安装目录，Node/Bridge/Claude 来自已经校验的私有 Linux guest。PATH 优先 /opt/node/bin；CLAUDE_EXECUTABLE=/opt/claude/bin/claude。Bridge 保存模型设置时保留安装器提供的 CLI 默认路径，避免误用 SDK 的未打包默认执行器。手工指定高级 CLI 路径仍可覆盖。

前台通知负责运行时生命周期，Android 仍可能在用户强制停止、内存压力或系统限制下终止 App；下次明确打开时按受管偏好恢复，不伪称手机上永久运行。停止 Bridge 不删除工作区。Root/Shizuku/无障碍权限不是基础 Linux 工作台的前置要求，仅控制相应的手机工具能力。

## 开发构建与验证

完整参数见 [运行时构建说明](../runtime/README.md)。典型 ARM64 构建：

```bash
pnpm install --frozen-lockfile --ignore-scripts
python3 scripts/runtime-build.py --abi arm64-v8a --ndk "$ANDROID_NDK_HOME"
python3 scripts/runtime-test.py --manifest apps/mobile/android/app/src/main/assets/bootstrap/manifest.json
cd apps/mobile
flutter pub get
flutter analyze --no-pub
flutter test --no-pub
flutter build apk --debug --no-pub --target-platform android-arm64
```

CI 对 ARM64 生成实际交付 APK，另外构建 x86_64 版本在 Android 15 / API35 模拟器运行真实安装、Node、CLI、PTY 与 Bridge 鉴权 smoke，而不是只 mock 方法通道。模拟器运行方式依据 [Android Emulator Runner 文档](https://github.com/ReactiveCircus/android-emulator-runner)。结果见 [验证记录](validation.md)，未运行/失败项目不得写为通过。

开发签名在项目私有 GitHub Actions secret 中固定，后续此系列 debug APK 可保持签名一致。旧 0.1.x 临时 CI debug 证书已经不同，升级到固定签名系列前需自行保存旧版数据；后续不应通过每次卸载来升级。私钥不进入源码、日志、源码包或 APK。
