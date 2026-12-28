# LAN Remote — AI coding guide

本文件是供 Codex、Claude Code、OpenCode 等 AI 编程工具直接读取的项目说明。以当前源码、测试和已确认需求为准，不根据模型猜测改变现有协议行为。

## 项目目标

独立 Android Apple TV 局域网遥控器。保留用户已验收的操作逻辑：发现、PIN 配对、自动重连、iPhone 风格触控/方向键、中文输入法同步、媒体/音量/App 快捷启动。默认浅色、玻璃拟物感；保持深色模式和小屏兼容。不依赖自建云端服务或账号。

## 代码地图

- `lib/main.dart`：Flutter UI、主题、连接状态、触控和输入交互。
- `lib/`：独立业务模块（版本检查等）；保持与遥控主流程隔离。
- `android/app/src/main/kotlin/cn/leo/lanremote/MainActivity.kt`：Flutter 与 Kotlin 原生桥接；MethodChannel `lanremote/control`、EventChannel `lanremote/events`。
- `android/app/src/main/kotlin/cn/leo/lanremote/RemoteController.kt`：发现、配对、重连、指令队列、RTI 文本/焦点状态。
- `android/app/src/main/kotlin/dev/companionremote/app/`：设备发现与凭证存储，保留 Android Keystore 加密。
- `android/protocol/`：MIT CyberRemote 衍生 Companion Link/HAP 加密、帧与 plist 协议、JVM 单元测试。
- `test/`：Flutter widget、输入法和交互回归测试；新增逻辑应补相应测试。
- `.github/workflows/`、`scripts/`：CI、版本校验、APK 构建、签名、GitHub Release。
- `docs/`、`BUILD-VERIFICATION.md`：技术/发布说明、真实验证记录。

## 开发环境

Flutter 3.50.4、Dart 3.14.4（随 Flutter）、JDK 21、Android SDK 36、NDK 28.2.13676358、Gradle Wrapper 9.5.0。Android 8.0+（minSdk 26）。优先按上述已验证版本，升级工具链必须跑重新构建和回归，不随意改依赖。

```sh
flutter pub get
flutter analyze --no-fatal-infos
flutter test
(cd android && ./gradlew :protocol:test)
flutter build apk --release --target-platform android-arm64
```

若本机无签名配置，按 README/CI 说明使用开发签名构建本地测试包。切勿把签名密钥提交到仓库。移动端真机升级的签名必须与已安装应用一致。

## 修改原则

1. 开始前明确目标、只改相关文件，先读取当前实现与测试，避免顺手重构或换框架。
2. Flutter UI 不直接处理配对协议；原生桥接保持参数含义、事件状态字段兼容。Kotlin 指令队列与焦点/输入 revision 不可打乱。
3. 中文 IME composing 期间不提交候选文本；RTI 提交和遥控 Select 分开；新输入框要重新同步焦点与内容。
4. 配对密钥仅保存在设备端 Keystore 加密存储；不打印输入内容、配对凭证、家庭设备地址，不加入遥测。
5. 更新检查仅访问明确发布仓库的 HTTPS 端点，不携带凭证；离线、API 限流或发布不存在不能影响局域网遥控。用户主动确认下载/安装，Android 包签名验证是最后一道门槛。
6. 不伪造测试结论。云端单元/widget 测试不等于真机与 Apple TV 联调。
7. 与上游同步时保留原许可证及来源，不删除 test vectors 和 test-only fixtures。不要未经所有者同意改变项目授权。
8. 不擅自打正式发布 tag 或修改仓库权限。CI 本身自动化不等于可以跳过用户确认。

## 发布和交付

- 正式版以 `pubspec.yaml` 的 `version: X.Y.Z+N` 为准，N 单调增加；tag 必须是 `vX.Y.Z`，指向 main 上已经通过检查的提交。
- 普通 main 推送触发 CI；正式标签触发独立的签名与发行步骤。严格复用同一发布签名，不用临时调试 key 假装可以原地升级。
- 每次变更列出功能、文件、测试结果、无法验证项和新旧风险。更改 UI 时检查 360×740、390×844 和深浅主题；改控制逻辑必须补协议或交互测试。
- 发布材料包括版本说明、ARM64 APK、SHA-256 校验信息和更新清单。发版前确认 README 和变更记录同步。
- 将新提交推送 main 后，由维护者决定是否打 tag。不要为了“测试流水线”发布意外的稳定版本。

## 首次接手时的建议提示词

> 请先阅读 README.md、AGENTS.md 以及相关 docs，理解现有 UI、Flutter/Kotlin 通讯边界和 Companion Link 协议。根据我的任务做最小必要的改动，不重写已验收功能。补充对应单元测试和 widget 测试，运行分析、测试、构建，说明无法验证的真机环节。保持签名、App ID、版本号和正式发布流程兼容，未经同意不打正式版本标签。
