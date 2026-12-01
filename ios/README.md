# PixShaft for iOS

这是 [CeuiLiSA/Pixiv-Shaft](https://github.com/CeuiLiSA/Pixiv-Shaft) 的原生 SwiftUI 移植。本仓库包含 iOS 工程，沿用上游的 Pixiv 请求路径、作品数据模型、应用图标和 Montserrat 字体。

## 构建与运行

需要 macOS、Xcode 16 或更新版本，以及 iOS 17 或更新版本的 iPhone / iPad 或模拟器。

在 Xcode 打开 [PixShaft.xcodeproj](PixShaft.xcodeproj)，选择 **PixShaft** scheme 和一个模拟器，按 **Run**。真机运行时，在 **Signing & Capabilities** 选择自己的开发团队，并按需修改 Bundle Identifier。

从仓库根目录也可以执行：

```sh
swift test --package-path ios
xcodebuild -project ios/PixShaft.xcodeproj -scheme PixShaft \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

真实网络冒烟检查会加载 Pixiv 的访客推荐与缩略图，并请求 FANBOX 的公开创作者、投稿与赞助方案：

```sh
PIXSHAFT_LIVE_TEST=1 swift test --package-path ios --filter liveGuest
```

## 已移植功能

- 发现页通过原版的访客推荐端点加载公开作品。登录后切换到个性化推荐。
- 插画与漫画支持日榜、周榜、月榜和历史日期，支持标签、关键词和类别搜索，以及通过作品 ID 或 Pixiv 链接直达详情。访客排行与搜索走 Pixiv 网页接口，登录后使用 App API，并可浏览最新投稿。列表支持下拉刷新和分页。
- 作品详情、作者、标签、多页图片、全屏翻页和缩放，以及分享到 Pixiv 作品链接。作品提供原图时，可从全屏查看器导出到「文件」。
- 本地「稍后再看」。登录后能查看公开和私密收藏，在详情中添加或移除 Pixiv 收藏。新添加的收藏为私密。
- 小说支持公开搜索和链接直达。登录后可浏览推荐、最新投稿、日周月榜、系列章节与收藏。
- 小说阅读器提供目录、跳页、插图、进度记忆、本地书签、字号、行距和阅读主题。可保存正文到本地书库、导出 TXT，或从「文件」导入 TXT。正文可离线阅读，在线插图需要网络。
- 漫画可按从左到右、从右到左或纵向滚动阅读，并在设备上记忆页码。登录后可打开漫画与小说系列目录，添加或取消追更，从追更列表打开最新章节。
- Pixiv 动图支持按帧时长播放、变速、逐帧查看、标记、导出单帧，以及导出完整或片段 GIF。
- 插画与漫画可整部下载原图，也可从「稍后再看」批量加入队列。队列支持暂停、重试、离线查看和分享，重新打开应用后可从未完成的页继续。
- 支持画师主页、画师搜索、插画/漫画/小说分类、公开或私密关注、关注动态和粉丝列表。登录后可查看相关插画，以及浏览、发表、回复和删除自己的 Pixiv 作品评论。
- 发现页提供热门标签与 Pixivision 特辑。插画、小说与画师搜索各自保留本地历史，可固定常用搜索或删除记录。
- FANBOX 支持无需登录的创作者推荐、主页查询、公开投稿列表和赞助方案。pixiv COMIC 登录后提供首页推荐和近期更新。阅读、登录或赞助会打开相应服务的官方页面。
- 登录后可保存多个 Pixiv 账号，在「我的 → 账号管理」切换或移除；访客模式可保留已添加的账号。
- 当前版本展示全年龄作品。动图 MP4 导出、FANBOX 登录后的原生关注流、社区、单页内的字节级续传和 Android 专属能力仍待移植。

## 可选的 Pixiv 登录配置

未配置时应用以访客模式运行。若已有获准用于 Pixiv 移动 OAuth 流程的客户端配置，在 `ios/Local.xcconfig` 写入以下本机构建设置：

```xcconfig
PIXIV_CLIENT_ID = …
PIXIV_CLIENT_SECRET = …
PIXIV_CLIENT_HASH_SALT = …
```

该文件已被 Git 忽略。以上值会进入构建产物，仅适用于允许分发到移动客户端的配置。账号认证在系统浏览器会话中进行，PKCE 登录回调由应用验证，刷新令牌储存在此设备的钥匙串中。

## 模拟器验收

1. 首次启动选择访客模式浏览首页，打开一张作品，查看大图，尝试双指缩放和「稍后再看」。
2. 在「我的」确认保存的作品，退出并重开应用确认记录保留。
3. 试用搜索、切换榜单和加载下一页。Pixiv 网页接口可能因网络或服务端限制返回 HTTP 403，此时应用提供错误和重试。
4. 如已配置 OAuth，在「我的」登录，检查私密收藏的新增、移除与退出。确认深色、大字体及横屏布局可用。
5. 从「小说」打开本地书库并导入 TXT。打开阅读器，改变字号或主题，添加书签，再退出重开确认进度保留。有 Pixiv 登录时可进一步验证在线小说系列和收藏。
6. 打开多页漫画，切换阅读方向，再关闭查看器并用「继续阅读」回到之前的页码。有 Pixiv 登录时可打开系列目录，在「我的 → 追更」检查添加与移除。
7. 打开 Pixiv 动图，暂停并逐帧检查位置，导出单帧或 GIF 到「文件」。
8. 从作品详情开始下载整部作品，在「我的 → 下载」暂停后重试。关闭应用再打开，确认已完成的页不会重新下载。使用「稍后再看 → 批量下载」验证多部作品排队。
9. 登录后从作品进入画师主页，验证作品分类、关注与动态。打开作品评论，检查回复列表和本人评论的操作。
10. 从「发现 → 热门与特辑」打开 FANBOX 与 COMIC。试用 FANBOX 推荐和创作者查询，并用已登录的账号验证 COMIC 首页列表。

iOS 构建工作流位于 [ios.yml](../.github/workflows/ios.yml)。项目遵循仓库的 [GPL v2](../LICENSE)，随应用打包的字体使用 [SIL OFL 1.1](App/Fonts/OFL-Montserrat.txt)，动图 ZIP 解包使用 MIT 许可的 [ZIPFoundation](App/Licenses/ZIPFoundation.txt)。
