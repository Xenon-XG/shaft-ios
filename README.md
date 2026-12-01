# PixShaft for iOS

[CeuiLiSA/Pixiv-Shaft](https://github.com/CeuiLiSA/Pixiv-Shaft) 的原生 SwiftUI 移植，面向 iOS 17 及以上的 iPhone 和 iPad。

支持插画、漫画和小说的推荐、排行、搜索与收藏，多账号、画师关注、评论、通知、连载和本地书库。还提供原图续传、批量归档、动图 GIF 和 MP4 导出、漫画文字识别、图片工具和 iPad 双栏。已实现功能、服务配置及验收步骤见 [iOS 开发说明](ios/README.md)。

用 Xcode 16 或更新版本打开 [PixShaft.xcodeproj](ios/PixShaft.xcodeproj)，选择 **PixShaft** 运行。GitHub Actions 会运行 Swift 测试、编译两种目标并尝试在 iPhone 模拟器启动。运行页面的 `PixShaft-iOS-builds` 产物提供模拟器应用和未签名真机应用。 [GitHub Actions](https://github.com/Xenon-XG/shaft-ios/actions/workflows/ios.yml)

移植基线为上游 `classic` 分支的 [64172c8](https://github.com/CeuiLiSA/Pixiv-Shaft/commit/64172c86428eecc54633f4a1d4d597062d38004a)。代码沿用上游的 [GPL v2](LICENSE) 许可证，字体许可证随应用资源提供。
