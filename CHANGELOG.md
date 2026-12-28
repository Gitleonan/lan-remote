# 版本变更

## Unreleased

- GitHub Actions 持续集成：main 推送触发分析、测试和构建；稳定 tag 验证版本号、签名及 APK，生成 GitHub Release。
- App 内版本检查：读取 GitHub Release 的更新清单，发现新版本后由用户主动确认下载；网络不可用不会阻断遥控。
- 补充 README、AI 开发入口 AGENTS.md 以及架构、发布和维护说明。

## 0.2.0

- 浅色拟物遥控 UI、深浅主题记忆、系统应用图标、媒体快捷键。
- 记忆上次设备，自动重新发现和连接。
- 中文输入法候选状态和 RTI 提交/焦点同步优化。
- 7 个 Flutter widget tests、99 个 Kotlin 协议 tests 通过；家庭真机验证待用户反馈。

## 0.1.0

- Android 端通过局域网发现、PIN 配对、触控、方向键、媒体、输入控制；首版家庭实机通过。
