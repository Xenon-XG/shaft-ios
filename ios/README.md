# PixShaft for iOS

这是 [CeuiLiSA/Pixiv-Shaft](https://github.com/CeuiLiSA/Pixiv-Shaft) 的原生 SwiftUI 移植。本仓库包含 iOS 工程，沿用上游的 Pixiv 请求路径、作品数据模型、应用图标和 Montserrat 字体。

## 构建与运行

需要 macOS、Xcode 16 或更新版本，以及 iOS 17 或更新版本的 iPhone / iPad 或模拟器。

在 Xcode 打开 [PixShaft.xcodeproj](PixShaft.xcodeproj)，选择 **PixShaft** scheme 和一个模拟器，按 **Run**。真机运行时，在 **Signing & Capabilities** 选择自己的开发团队，并按需修改 Bundle Identifier。

GitHub Actions 每次编译都会上传 `PixShaft-iOS-builds`，包括模拟器应用和未签名的真机应用。真机安装需要使用自己的开发团队签名。 [iOS 工作流](https://github.com/Xenon-XG/shaft-ios/actions/workflows/ios.yml)

从仓库根目录也可以执行：

```sh
swift test --package-path ios
xcodebuild -project ios/PixShaft.xcodeproj -scheme PixShaft \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

真实网络冒烟检查会加载 Pixiv 的访客推荐与缩略图，并请求 FANBOX 的公开创作者、投稿列表、正文、评论与赞助方案：

```sh
PIXSHAFT_LIVE_TEST=1 swift test --package-path ios --filter liveGuest
```

## 已移植功能

- 发现页通过原版的访客推荐端点加载公开作品。登录后切换到个性化推荐。
- 插画与漫画支持日榜、周榜、月榜和历史日期，支持标签、关键词和类别搜索，以及通过作品 ID 或 Pixiv 链接直达详情。访客排行与搜索走 Pixiv 网页接口，登录后使用 App API，并可浏览最新投稿。列表支持下拉刷新和分页。首页、最新投稿和当前榜单会先显示设备缓存，再后台刷新；缓存按访客和登录账号分别保存。
- 作品详情、作者、标签、多页图片、全屏翻页和缩放，以及分享到 Pixiv 作品链接。全屏查看器可加载原图、导出图片、应用滤镜、调整曝光和色彩，使用设备上的 Vision 抠图并导出透明 PNG。Core ML 版 Real-ESRGAN 支持本地 2× 和两遍 4× 超分辨率，输出最长边为 3072 像素。支持打开 SauceNAO、TinEye、IQDB 或 Ascii2D 进行以图搜图。
- 长按作品网格中的卡片可从该作品开始循环放映已加载的作品，支持顺序或随机播放、滑动切换和调整停留时间。多页作品逐页播放，优先读取已下载的原图。
- 本地「稍后再看」可从作品详情或长按作品卡片添加。登录后能查看公开和私密收藏，在详情中添加或移除 Pixiv 收藏。快捷收藏默认为私密，也可在「收藏选项」切换公开或私密、管理标签，并在收藏列表里按标签筛选。离线收藏和关注会保存到该账号的操作队列，网络恢复后自动同步，失败记录可在「我的 → 收藏与关注同步」查看和重试。
- 搜索可按匹配方式、排序、投稿日期和收藏数筛选。插画搜索另有画面比例、分辨率和绘画工具，小说搜索支持字数、单词数、预计阅读时间和仅原创。登录后提供联想标签和 Pixiv 返回的语言、绘画工具及小说类型选项，支持 Pixiv 人气预览、收藏量标签和单次搜索的 AI 筛选。完整的人气排序由 Pixiv 会员权限决定。
- 小说支持公开搜索和链接直达。登录后可浏览推荐、最新投稿、日周月榜、系列章节与收藏。
- 小说阅读器提供目录、跳页、插图、进度记忆、本地书签、字号、行距和阅读主题。可保存正文到本地书库、导出 TXT，或从「文件」一次导入多个 TXT 或整个文件夹，可指定 UTF-8、UTF-16、GB18030 或 Shift JIS 编码。正文可离线阅读，在线插图需要网络。登录后可按 Pixiv 页码同步小说书签。
- 漫画可按从左到右、从右到左或纵向滚动阅读，并在设备上记忆页码。阅读器提供页码跳转、书签和反色夜间模式。登录后可从阅读器打开系列目录并切换章节。可使用设备上的 Vision 识别漫画文字。iOS 18 及以上支持通过 Apple 翻译本页或整章，并把译文叠在页面上。登录后可打开漫画与小说系列目录，添加或取消追更，从追更列表打开最新章节。
- Pixiv 动图支持按帧时长播放、变速、逐帧查看、标记、导出单帧，以及导出完整或片段 GIF、MP4。MP4 保留各帧的原始时长，也可直接存到「照片」。2× 和 4× 补帧使用设备上的 Vision 光流，并保留原动画时间轴。
- 插画与漫画可整部下载原图，也可从「稍后再看」批量加入队列。队列支持暂停、重试、离线查看和分享，重新打开应用后会从尚未完成的页继续。图片服务器支持带版本验证的范围请求时，同一页也可断点续传。开启「仅通过 Wi-Fi 下载原图」后，队列会等待 Wi-Fi 并自动继续。已完成的作品可存到「照片」，也可按模板批量命名、附带说明 TXT 并导出 ZIP。下载列表可将选中作品发送给用户配置的 aria2 服务。
- 支持画师主页、画师搜索、插画/漫画/小说分类、公开收藏与作品系列、公开或私密关注、关注动态和粉丝列表。可在画师主页置顶，在「我的 → 置顶画师」管理列表，并导入或导出兼容 Android Shaft 的置顶记录。登录后可查看相关插画，以及浏览、发表、回复和删除自己的 Pixiv 作品评论。
- 发现页提供热门标签与 Pixivision 特辑。插画、小说与画师搜索各自保留本地历史，可固定常用搜索或删除记录。作品和画师浏览记录保存在本机，可导出 JSON，也能导入 Android Shaft 的浏览记录备份和旧版 Shaft-Backup.json。
- FANBOX 支持无需登录的创作者推荐、主页查询、公开投稿列表和赞助方案。公开投稿可在应用内阅读正文、图片、附件链接和服务端提供的评论。遇到赞助限制或接口暂时无法提供正文时可打开官方页面。pixiv COMIC 登录后提供首页推荐和近期更新，阅读入口打开官方页面。
- 登录后可保存多个 Pixiv 账号，在「我的 → 账号管理」切换或移除；访客模式可保留已添加的账号。登录后可浏览 Pixiv 通知、展开分组和按分类查看公告。应用可直接打开 `pixshaft://illusts/作品ID`、`pixshaft://novels/小说ID` 和 `pixshaft://users/画师ID` 链接。
- 设置支持系统/浅色/深色外观、四种主题色、iPad 横屏双栏、AI 作品筛选和屏蔽标签、画师或单件作品。屏蔽列表可用 JSON 导出和合并，支持 Android Shaft 备份。应用锁使用设备的面容、指纹或密码验证。网络设置包括 DNS、Pixiv、图片下载和 FANBOX 检查，可选官方图片来源、三个镜像或自定义 HTTPS 反代。
- 「设置 → 同义词词典」提供原版的 Google Play 词典，可编辑目标标签、同义词和备注，也可导入或导出兼容 Android Shaft 的 `Shaft-SynonymDict.json`。启用后，作品详情和收藏编辑会匹配作品的原文与译文标签。
- 「设置 → 备份与恢复」可导出本地 JSON 或将 gzip 备份传到自己配置的 HTTPS WebDAV，随后从文件或 WebDAV 列表恢复。备份包括外观、屏蔽、搜索、置顶画师和可选的浏览记录。可读取 Android Shaft 的 JSON 和 `.json.gz` 中保存的屏蔽、历史、搜索和置顶画师。iOS 导出使用自己的格式，WebDAV 密码保存在设备钥匙串中。
- 可在保存 WebDAV 连接后启用自动备份。应用以约一天为间隔向 iOS 请求后台执行，实际时间取决于系统调度。自动备份仅使用非计量网络。内容相同且远端上一份文件仍在时跳过上传，设置页显示最近一次运行结果。
- 「排行 → Shaft 扩展榜单」支持收藏、浏览量、趋势、壁纸、画师和系列排名，需配置兼容 Shaft API V2 的 HTTPS 服务。可按年份、月份、标签和 AI 作品筛选收藏榜。
- 当前版本展示全年龄作品。FANBOX 登录后的原生关注流、Shaft 社区和私信、历史云同步以及部分 Android 专属功能仍待移植。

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
3. 试用搜索、切换榜单和加载下一页。Pixiv 网页接口可能因网络或服务端限制返回 HTTP 403，此时应用提供重试和 Pixiv 网页入口。
4. 如已配置 OAuth，在「我的」登录，检查私密收藏的新增、移除与退出。确认深色、大字体及横屏布局可用。
5. 从「小说」打开本地书库并导入 TXT。打开阅读器，改变字号或主题，添加书签，再退出重开确认进度保留。有 Pixiv 登录时可进一步验证在线小说系列和收藏。
6. 打开多页漫画，切换阅读方向，再关闭查看器并用「继续阅读」回到之前的页码。有 Pixiv 登录时可打开系列目录，在「我的 → 追更」检查添加与移除。
7. 打开 Pixiv 动图，暂停并逐帧检查位置，导出单帧、GIF 或 MP4 到「文件」，检查整段和自定义片段。
8. 从作品详情开始下载整部作品，在「我的 → 下载」暂停后重试。关闭应用再打开，确认已完成的页不会重新下载。使用「稍后再看 → 批量下载」验证多部作品排队。
9. 登录后从作品进入画师主页，验证作品分类、关注与动态。打开作品评论，检查回复列表和本人评论的操作。
10. 从「发现 → 热门与特辑」打开 FANBOX 与 COMIC。试用 FANBOX 推荐和创作者查询，打开一条公开投稿验证正文，再试用赞助投稿的官方入口。用已登录的账号验证 COMIC 首页列表。

iOS 构建工作流位于 [ios.yml](../.github/workflows/ios.yml)。项目遵循仓库的 [GPL v2](../LICENSE)，随应用打包的字体使用 [SIL OFL 1.1](App/Fonts/OFL-Montserrat.txt)，动图 ZIP 解包使用 MIT 许可的 [ZIPFoundation](App/Licenses/ZIPFoundation.txt)。


Core ML 模型源自移植基线中的 `app/src/main/assets/models/Real-ESRGANv3-anime/x2.param` 和 `x2.bin`。可用 Python 3、NumPy 和 coremltools 9.0 运行 [模型转换脚本](Tools/convert_realesrgan.py) 重新生成。权重许可见 [Real-ESRGAN](App/Licenses/Real-ESRGAN.txt) 及其 [ncnn 发布项目](App/Licenses/Real-ESRGAN-ncnn.txt)。


## 联调范围

- CI 运行协议和数据处理测试，编译模拟器与真机目标，并在 iPhone 模拟器检查应用能否启动。
- 访客推荐、图片 CDN、FANBOX 公开列表和正文有真实网络检查。登录后的收藏、关注、评论、通知、追更和小说书签使用测试响应验证。
- Pixiv 登录端到端验收需要获准的 OAuth 测试配置。Shaft 扩展榜单需要兼容的 HTTPS 服务地址。社区、私信与云历史需要支持对应账号授权的 Shaft 后端。
- FANBOX 赞助内容和 pixiv COMIC 的阅读入口使用官方网页。漫画自动翻译需要 iOS 18 及可用的 Apple 语言模型。应用使用 Vision 光流补帧和 Core ML 版 Real-ESRGAN。
