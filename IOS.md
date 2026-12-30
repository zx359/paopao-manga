# iOS 构建与安装

1.08 源码包含 iOS Flutter 工程。iOS 包必须在 macOS 上用 Xcode 构建；本仓库提供可手动运行的 GitHub Actions 工作流用于验证编译并生成 **未签名 IPA**。

未签名 IPA 不能直接在普通 iPhone 上点开安装，也不能作为 App Store、TestFlight 或企业分发包。安装到真机前，需要由使用者自己的 Apple 开发者账号完成签名与设备授权；可以在 Mac 上用 Xcode 配置 Team 和 Provisioning Profile 后构建，或使用可为 IPA 重新签名的安装工具。不要把 Apple 账号密码、证书私钥或 Provisioning Profile 提交到仓库。

## 本机签名构建

1. 在 macOS 上安装 Xcode、Flutter 3.50.4 和 CocoaPods。
2. 在 `mobile` 目录执行 `flutter pub get`。
3. 打开 `mobile/ios/Runner.xcworkspace`，在 Runner 的 Signing & Capabilities 中选择自己的 Team、唯一 Bundle ID 和合适的 Provisioning Profile。
4. 用 Xcode 的 Archive / Distribute App 生成针对所选设备或分发方式签名的 IPA。iOS 包内版本为 `1.08.0`，构建号为 `9`。

项目未提供 Apple 签名身份，因此 GitHub Release 若附带 `paopao-1.08-ios-unsigned.ipa`，它仅供有签名条件的用户二次签名。第三方内容源在 iOS 网络环境下的可用性还需真机验证。
