# Android CI / 发布说明

## 流水线

GitHub Actions: `.github/workflows/android.yml`。

- Pull request、`main` 推送：解析版本、检查 Dart、运行 Flutter 及 Kotlin Companion 协议测试，生成 ARM64 **DEV** APK（仅 Actions Artifact，7 天保留；临时 debug 签名，通常不能覆盖正式版本）。
- 推送稳定标签 `vX.Y.Z`：必须与 `pubspec.yaml` 的 `version: X.Y.Z+N` 一致，标签指向已在 `main` 上的提交。先通过检查和测试，再单独构建、使用固定证书签名、验证包名/版本/ABI/签名/SHA-256，最后通过 GitHub CLI 发布 Release。
- Release 附件：`LAN-Remote-vX.Y.Z-arm64.apk`、`update.json`、`SHA256SUMS.txt`。新版 App 通过 GitHub Release 获取更新，不需要在客户端内置访问令牌。官方仓库需保持公开才能匿名更新。

测试环境固定 Flutter 3.50.4 / Dart 3.14.4、JDK 21、Android SDK 36、NDK 28.2.13676358；Gradle 版本、校验值由仓库 wrapper 固定。支持 Android ARM64，Android 8.0+。

## 首次配置发布签名（仓库管理员）

正式发布使用同一套 Android 签名才能让系统覆盖安装、保留配对记录。原 v0.2.0 已安装版本的证书 SHA-256 是
`8e91068255ce8c44e3c12a54d8f69a8b8e43bf9c419f65b55b57a82ab1cade8d`。

CI 的发布 Job 需要在 GitHub 仓库 **Settings → Secrets and variables → Actions** 中配置：

| 类型 | 名称 | 内容 |
| --- | --- | --- |
| Secret | ANDROID_KEYSTORE_BASE64 | 私有 keystore 文件的 Base64（无换行） |
| Secret | ANDROID_KEYSTORE_PASSWORD | keystore 密码 |
| Secret | ANDROID_KEY_ALIAS | 签名 alias |
| Secret | ANDROID_KEY_PASSWORD | alias 密码 |
| Variable（可选） | ANDROID_SIGNING_CERT_SHA256 | 与官方 v0.2.0 不同的签名证书 SHA-256；不配置则使用上述原证书指纹 |

只在 GitHub 加密 Secrets 存放私钥及口令（不要提交、复制到普通日志或项目文档，也不要在聊天中传播）。签名必须在 Tag 构建中启用，缺少任何 Secret 或签名指纹不一致会失败，不会发布 debug 签名的正式版本。建议限制 `main` 和 `v*` 标签的写权限，检查 CI 修改；能修改发布工作流的账户有能力影响签名和发版。不要让其他 fork/PR 获得签名 Secrets。

独立 fork 使用自己的 keystore 和证书指纹；CI 通过 `--dart-define=LAN_REMOTE_UPDATE_REPOSITORY=$GITHUB_REPOSITORY` 自动设置自己的更新仓库地址；不同证书不能覆盖官方已安装 APK。若正式项目决定从原测试证书换为新证书，现有安装通常需要一次卸载重装，原配对记录可能丢失；之后保持新签名不变。不要公开旧测试 key 文件。

## 发版示例

先把 `pubspec.yaml` 中的 `version: 0.3.0+3` 改成下一版本（例如 `0.4.0+4`，版本号和 build number 均递增），测试后提交并推送，再从目标 commit 创建标签：

```sh
git switch main
git pull --ff-only
# 更新代码/版本；本地完成验证
git add .
git commit -m "Release v0.4.0"
git push origin main
git tag -a v0.4.0 -m "LAN Remote v0.4.0"
git push origin v0.4.0
```

在 GitHub Actions 查看 tag 流水线。完成后，[Releases/latest](https://github.com/Gitleonan/lan-remote/releases/latest) 指向最新稳定版本。更新元数据以 Android 版本号 `versionCode` 比较是否需要升级，SemVer 用于显示；脚本拒绝不递增的稳定版本及 versionCode。各次正式发布均应保留 `update.json`；若已有旧的手动 Release 缺失它，先人工确认版本号，再补齐可信的旧发布元数据。不要为了重试覆盖已发布标签或 APK。对于签名未配置导致的失败，配置签名后可从 Actions 重跑失败的 Job；若 GitHub CLI 在上传阶段留下草稿，先检查草稿并移除失败草稿，再重跑，不要删已发布正式版。建议一次只推送一个稳定 tag。

## 更新协议

`update.json` schema 1 示例（SHA/大小只是字段示意，以真实生成结果为准）：

```json
{
  "schemaVersion": 1,
  "version": "0.3.0",
  "versionCode": 3,
  "tag": "v0.3.0",
  "assets": {
    "arm64": {
      "name": "LAN-Remote-v0.3.0-arm64.apk",
      "sha256": "<64 位 SHA-256 小写十六进制>",
      "size": 20123456,
      "url": "https://github.com/Gitleonan/lan-remote/releases/download/v0.3.0/LAN-Remote-v0.3.0-arm64.apk"
    }
  }
}
```

仅稳定版本进入 latest；GitHub 的下载链接可能重定向到 CDN。APK SHA-256 与 Android 安装时的签名校验互为补充，版本号升级保留原配对凭证。App 无需用户登录 GitHub；GitHub 网络不可用时，本地遥控继续工作。

参考：
- [GitHub Actions 工作流语法](https://docs.github.com/en/actions/reference/workflows-and-actions/workflow-syntax)
- [GitHub CLI Release 发布](https://cli.github.com/manual/gh_release_create)
- [Flutter Android 构建与签名](https://docs.flutter.dev/deployment/android)
