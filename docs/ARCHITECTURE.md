# 项目结构与维护边界

## 数据流

```mermaid
flowchart TD
    UI["Flutter 遥控界面 / 输入法"] --> BR["MethodChannel + EventChannel"]
    BR --> RC["Kotlin RemoteController"]
    RC --> DIS["局域网 mDNS 发现"]
    RC --> KEY["Android Keystore 加密配对信息"]
    RC --> CP["Companion Link / HAP / RTI"]
    CP --> TV["Apple TV （同一局域网）"]
    UI -.版本检查与用户主动更新.-> REL["GitHub Releases HTTPS"]
```

- 控制链路与版本更新链路彻底独立；GitHub 无法访问时，遥控功能保持可用。
- 配对、发现、指令、IME 同步均不经过云服务器；配对信息加密保存在本机，禁止外传。
- 电视的协议与版本由设备实际行为决定，不能以 UI 模拟测试替代真机兼容性验证。

## 关键约束

| 边界 | 实现和风险 |
|---|---|
| 设备发现 | 使用本地组播；访客 Wi-Fi、隔离 VLAN 会导致找不到电视。可使用手动地址。 |
| 配对 | HAP PIN 与会话密钥；密钥使用 Android Keystore 加密。签名或 App ID 变化可能破坏更新及存储连续性。 |
| 指令 | 已连接会话中排队发送；避免阻塞输入与焦点同步。 |
| 文本 | 系统输入法、Unicode、表单提交换行、电视 RTI 焦点 revision；禁止把候选确认当作提交。 |
| 版本 | `pubspec.yaml` → Android versionName/versionCode → Release 元数据；构建必须一致。 |
| 更新 | 只读取公开发布元数据；不发送用户本地文件、控制指令、设备标识或凭证。下载由用户主动发起，Android 检查签名。 |

## 本地复现路线

1. 用 Flutter widget test 模拟原生事件与操作，对 UI、IME、自动重连状态做回归。
2. 用 Kotlin JVM tests 验证模拟电视、配对、密码学和协议序列化。
3. 构建真实 APK，检查包名、SDK、版本、ABI、签名和内容完整性。
4. 有运行中的 Android 模拟器时安装测试；最终家庭真机验证由同一网络手机与 Apple TV 完成。
5. 发版时固定发布签名与版本号，检测更新、下载、原地安装、保留配对记录是独立验收项。
