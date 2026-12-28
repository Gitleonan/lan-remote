# 遥控 · LAN Remote / Android

面向 Apple TV 的独立 Flutter 遥控器。核心通信来自 MIT 开源 CyberRemote，
没有云端服务、账号、广告、自动更新或联网遥测。

## 功能
- 局域网发现、电视 4 位 PIN 配对，密钥仅保存在 Android Keystore 加密的本地存储。
- 触控板、方向键、点击、长按、主屏、播放/暂停、音量、休眠/唤醒。
- 电视输入框聚焦时同步手机输入法（中文、emoji、系统语音听写）。
- 应用清单、内置系统应用图标与快捷启动。记忆上次设备，打开 App 自动重连，电视端口变化时重新发现。
- 默认浅色、渐变玻璃界面，触控布局接近 iPhone 遥控器；可切换深色并记忆选择。
- 独立回车/提交键，通过 RTI 发送换行，而非模拟遥控 Select；切换输入框时自动刷新文本。

## 构建
使用 Flutter stable（开发时 3.50.4）、JDK 17/21、Android SDK。Android 原生模块为 Kotlin。
```sh
flutter pub get
flutter analyze
flutter test
flutter build apk --release --target-platform android-arm64
```
APK 路径 build/app/outputs/flutter-apk/app-release.apk。测试更新必须复用同一个测试签名，不要将签名文件提交到源码。
Android 8.0 (API 26) 起；目标及编译 SDK 见 android/app/build.gradle.kts。
新版 Android 的局域网权限要求变化，若目标 SDK 37+ 需适配 ACCESS_LOCAL_NETWORK。

## 验收（必须在同一局域网的手机和 Apple TV 上完成）
1. 打开电视，手机连接同一 Wi-Fi / 局域网；搜索并配对。
2. 依次测试轻触、四向滑动、长按主屏、播放/暂停和音量。
3. 打开电视搜索框，输入中文拼音、emoji、删除、粘贴，观察是否同步，并测试提交搜索、表单下一项，确认不会误选电视候选词。
4. 应用列表能加载和启动应用。
5. 关闭应用再打开，检查是否无需重新输入 PIN 和点击设备；关闭/恢复手机 Wi-Fi、电视休眠/唤醒、APP 前后台切换，检查重连。
6. 如果找不到设备，检查路由器组播与访客网络隔离；可手动输入当前 Companion 地址和端口。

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
