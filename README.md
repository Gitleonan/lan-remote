# 遥控 · LAN Remote / Android

面向 Apple TV 的独立 Flutter 遥控器。核心通信来自 MIT 开源 CyberRemote，
没有自建云端服务、强制账号、广告或联网遥测。版本检查与 APK 发布走 GitHub Releases，局域网遥控不依赖互联网。

<img src="docs/assets/launcher-icon.png" alt="LAN Remote 遥控器图标" width="128" />

<img src="docs/assets/release-v0.4.0.png" alt="LAN Remote v0.4.0 发布纪念图：iPhone 遥控式布局、大转盘方向键与小米超级岛" width="720" />

## 功能
- 局域网发现、电视 4 位 PIN 配对，密钥仅保存在 Android Keystore 加密的本地存储。
- 触控板、方向键、点击、长按、主屏、播放/暂停、音量。电源键单击直接切换唤醒/睡眠（按电视上报状态或上次操作推断，睡眠时带月亮角标），长按可手动选择唤醒或睡眠。
- 电视输入框聚焦时同步手机输入法（中文、emoji、系统语音听写）。
- 应用清单、内置系统应用图标与快捷启动。记忆上次设备，打开 App 自动重连，电视端口变化时重新发现。
- 深靛蓝到青渐变上的白色线条修长遥控启动图标（底部小苹果标识），Android 自适应图标，支持圆形及方形桌面图标。
- 默认浅色纯色渐变 + 毛玻璃界面，布局仿 iPhone Apple TV 遥控：大触控板/圆形方向转盘双模式（记住选择）、返回/主屏/播放暂停大圆钮、静音与音量同胶囊；每个按钮有按压效果与震动反馈，全面屏沉浸式显示；可切换深色并记忆选择。
- 后台保活：前台服务保持连接，切到后台时小米 HyperOS 超级岛显示「电视 · 已连接」等状态、点岛回 App（App 在前台时不弹横幅）；非小米机型降级为常驻通知。需允许通知、在本应用通知设置里打开「焦点通知 / 超级岛」开关（设置 → 通知与状态栏 → 应用通知 → 遥控），并把省电策略设为「无限制」，App 内有中文引导。注：超级岛最终是否显示还取决于小米平台对本应用的焦点通知权限授予。
- 独立回车/提交键，通过 RTI 发送换行，而非模拟遥控 Select；切换输入框时自动刷新文本。

## 下载与更新

- [GitHub Releases](https://github.com/Gitleonan/lan-remote/releases)：选择对应版本的 ARM64 APK 手动下载安装。
- 应用内自动升级：启动时自动检查新版（每 6 小时最多一次，失败静默不打扰；关于页可手动检查）。发现新版后点「下载更新」，App 内下载 APK 并校验文件大小与 SHA-256，校验通过后调起 Android 系统安装器，由用户最后确认安装，不会静默安装。首次需允许本应用安装未知来源应用，App 内有中文引导。保持相同包名及签名，才能保留原有配对数据并安装升级。
- GitHub 不可达、API 限流或仓库私有时，本地遥控仍可用；若派生项目使用私有仓库，其 Release 需要认证或单独的公开发布通道。APK 不内置 GitHub Token。
- 不要安装来源不明的 APK；发布页提供 SHA-256 校验信息。

## 构建
使用 Flutter 3.50.4、JDK 21、Android SDK 36、NDK 28.2.13676358、Gradle Wrapper 9.5.0（源码自带 Wrapper）。Android 原生模块为 Kotlin。
```sh
flutter pub get
flutter analyze
flutter test
flutter build apk --release --target-platform android-arm64
```
APK 路径 build/app/outputs/flutter-apk/app-release.apk。测试更新必须复用同一个测试签名，不要将签名文件提交到源码。
Android 8.0 (API 26) 起；目标及编译 SDK 见 android/app/build.gradle.kts。
新版 Android 的局域网权限要求变化，若目标 SDK 37+ 需适配 ACCESS_LOCAL_NETWORK。

图标源文件：`docs/assets/launcher-icon.webp`（位图定稿）。更换后执行 `python3 scripts/generate-launcher.py`（需 Pillow）重新生成自适应图标层与各密度图，并用 `--check` 校验资源是否同步。

## CI/CD 自动发版

提交 main 后自动运行分析、测试和 APK 构建；正式版由 `vX.Y.Z` 标签触发。发布前必须更新 `pubspec.yaml` 的 `version: X.Y.Z+N`，其中 N 是递增的 Android versionCode。

```sh
git switch main
git pull --ff-only
# 确认版本文件和提交已完成、CI 已通过后，再打正式标签。
git tag -a v0.3.0 -m "LAN Remote v0.3.0"
git push origin v0.3.0
```

Actions 使用仓库配置的发布签名；未配置或者签名校验失败时禁止正式发布。每次 Release 包含 ARM64 APK、校验值及供 App 检查版本的 update.json。示例版本仅作说明，不要重复已发布标签。详见 [发布流水线说明](docs/CI-RELEASE.md)。

## 使用 AI 接手开发

先让 AI 阅读 [AGENTS.md](AGENTS.md)、[架构与维护边界](docs/ARCHITECTURE.md) 和本 README，说明具体任务。通过 GitHub 仓库即可接手；无需依赖原开发机器。原则是保留现有 Flutter/Kotlin 边界、用测试证明修改、避免把真实凭证或日志提交进仓库。AGENTS.md 包含可复制使用的 AI 开发提示词。

## 验收（必须在同一局域网的手机和 Apple TV 上完成）
1. 打开电视，手机连接同一 Wi-Fi / 局域网；搜索并配对。
2. 依次测试轻触、四向滑动、长按主屏、播放/暂停和音量。
3. 打开电视搜索框，输入中文拼音、emoji、删除、粘贴，观察是否同步，并测试提交搜索、表单下一项，确认不会误选电视候选词。
4. 应用列表能加载和启动应用。
5. 关闭应用再打开，检查是否无需重新输入 PIN 和点击设备；关闭/恢复手机 Wi-Fi、电视休眠/唤醒、APP 前后台切换，检查重连。
6. 新版本检查：确认可检测新 Release、离线不影响遥控，用户确认下载，并验证同签名原地安装后保留原配对。
7. 如果找不到设备，检查路由器组播与访客网络隔离；可手动输入当前 Companion 地址和端口。

## 边界
Companion Link 是苹果私有协议的逆向实现，不是 Apple 官方 SDK；系统更新可能影响兼容性。
深度休眠或外部音响音量取决于设备及 HDMI-CEC。
云端没有真实 Apple TV；不能将编译测试视为家庭真机验证。
应用不记录用户输入文字、不上传配对数据；输入法自己的隐私行为需用户选择。

## 开源来源
- CyberRemote: https://github.com/cyberhandyman/CyberRemote
  上游快照 commit 2d5392ef2d1a7b18236c0040d5a40f7a222944b4，MIT。
  复用 android/protocol/ 及 Android 设备发现/凭证存储类，保留 LICENSE-CyberRemote.txt。
- pyatv: https://github.com/postlund/pyatv 上游协议知识与测试向量出处。
- Flutter / Kotlin / Bouncy Castle 等第三方依赖保留各自授权。
本项目非 Apple 官方产品，仅说明兼容性。
