# PixShaft for iOS

[CeuiLiSA/Pixiv-Shaft](https://github.com/CeuiLiSA/Pixiv-Shaft) 的原生 SwiftUI 移植，面向 iOS 17 及以上的 iPhone 和 iPad。

访客可浏览推荐、搜索与排行榜，查看多页作品并保存到本地「稍后再看」。Pixiv 登录与收藏需要配置移动 OAuth 客户端。完整功能范围、构建和验收步骤见 [iOS 开发说明](ios/README.md)。

用 Xcode 16 或更新版本打开 [PixShaft.xcodeproj](ios/PixShaft.xcodeproj)，选择 **PixShaft** scheme 并运行。仓库的 [iOS 工作流](.github/workflows/ios.yml) 会运行 Swift 测试，并分别编译模拟器和真机目标。

移植基线为上游 `classic` 分支的 [64172c8](https://github.com/CeuiLiSA/Pixiv-Shaft/commit/64172c86428eecc54633f4a1d4d597062d38004a)。代码沿用上游的 [GPL v2](LICENSE) 许可证，字体许可证随应用资源提供。
