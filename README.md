# 神牛 RAW 相机 · iOS

独立的 SwiftUI 工程，适用于 **iOS 17 及以上、后置主摄向 AVFoundation 开放 RAW 输出的 iPhone**。支持 Apple ProRAW 时优先保存 ProRAW DNG，其他支持 RAW 的机型使用标准 Bayer DNG。同时支持两种格式的机型可以在设置页手动切换。相机支持实时取景、点按对焦、手动 ISO 和快门，以及 **X3Pro 蓝牙**。取景页的分享按钮可以导出最近一张 DNG，原件也可以从**文件 → 我的 iPhone → 神牛 RAW 相机 → Captures**取出。 [Apple RAW 与 ProRAW 拍摄接口](https://developer.apple.com/documentation/avfoundation/capturing-photos-in-raw-and-apple-proraw-formats)

## 不在 Windows 安装 Xcode

1. 解压下载的源码 ZIP，把解压后**里面的文件**上传到一个 GitHub 仓库的根目录。根目录要能看到 `GodoxRawIOS.xcodeproj`、`Package.swift` 和 `.github/workflows/build-ios.yml`。如果 GitHub 网页上传时漏掉 `.github`，用 **Add file → Create new file** 在根目录手动建出同名路径，把工作流文件原样粘进去。签名时也要上传 `.github/scripts/build-ipa.sh`。
2. 打开仓库 **Actions → Build iOS**。推送源码会自动触发，也可以点 **Run workflow**。默认任务在 GitHub 的 macOS 环境执行 Xcode 构建和 Swift 协议及时序测试。 [GitHub macOS 运行器](https://github.com/actions/runner-images)
3. 成功后，在任务详情的 **Artifacts** 下载 `GodoxRawIOS-unsigned`。其中是供编译验证的未签名 iPhone `.app`，安装到 iPhone 前需要签名。

## 给朋友安装

有 Apple Developer 账号时，先在 Apple 开发者后台登记朋友的 iPhone UDID，为明确的 App ID 创建 **Ad Hoc 描述文件**，并导出与其对应的 Apple Distribution 证书及私钥为 `.p12`。在 GitHub 仓库 **Settings → Secrets and variables → Actions** 添加下列 Secrets。 [Apple Ad Hoc 描述文件说明](https://developer.apple.com/help/account/provisioning-profiles/create-an-ad-hoc-provisioning-profile) · [GitHub 证书配置说明](https://docs.github.com/en/actions/how-tos/deploy/deploy-to-third-party-platforms/sign-xcode-applications)

| Secret | 内容 |
|---|---|
| `IOS_CERTIFICATE_BASE64` | `.p12` 文件的 Base64 文本 |
| `IOS_CERTIFICATE_PASSWORD` | 导出 `.p12` 时设置的密码 |
| `IOS_PROFILE_BASE64` | Ad Hoc `.mobileprovision` 文件的 Base64 文本 |

Windows 可通过 PowerShell 生成单行 Base64，例如 `[Convert]::ToBase64String([IO.File]::ReadAllBytes('D:\证书目录\distribution.p12'))`。把结果直接填进 Secret，证书和描述文件放在本机私密目录。

手动运行 **Build iOS** 时勾选 **signed_ipa**。签名步骤使用描述文件里的 App ID，无需改源码。成功后下载 `GodoxRawIOS-signed-adhoc` 里的 `GodoxRawIOS.ipa`，通过 Apple 支持的方式安装到已登记设备。TestFlight 另走 App Store Connect 分发流程。 [Apple 测试设备安装说明](https://developer.apple.com/documentation/xcode/distributing-apps-to-your-development-devices)

## X3Pro 首次试拍

1. 打开 X3Pro 蓝牙，在相机齿轮设置里扫描、选择设备并输入机身的六位设备密码。先点**试闪**，确认灯具出光，再开启**快门联动引闪**。
2. 选择手动曝光，建议从 **ISO 100、1/15 秒**开始。没有可复用时序时，拍一张 DNG 用来记录请求到照片时间戳的间隔。相近快门复用已记录的时序。
3. 用均匀浅墙确认 DNG 是否整幅出光，再调补偿。iOS 提供照片时间戳，首行开曝和逐行时差需要实拍校准。设置里也可用毫秒手动指定按快门提交后的发包时点。ProRAW 可融合多张影像，引闪效果以拍摄结果为准，需时可切换标准 Bayer RAW 对照。切换 RAW 格式后分别记录同步数据。 [Apple 照片时间戳说明](https://developer.apple.com/documentation/avfoundation/avcapturephoto/timestamp)

源码工程需要在 Xcode 环境编译。iPhone 上的 RAW 能力、蓝牙配对以及实际闪光同步以真机测试为准。
