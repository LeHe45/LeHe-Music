# LeHe Music

LeHe Music 是一款面向 iOS 15 及以上系统的开源 SwiftUI 音乐播放器。它将多个音乐平台、本地歌单、歌词、下载与高度可定制的播放器整合到一个原生应用中。

本仓库为公开的 iOS 客户端源码。

## 下载

最新版未签名 IPA（可用 ESign / 全能签等工具自行签名安装）：

- 下载页：https://github.com/LeHe45/LeHe-Music/releases/tag/v1.8.1
- 直链：https://github.com/LeHe45/LeHe-Music/releases/download/v1.8.1/LeHe-unsigned.ipa

## 亮点

- 网易云音乐、QQ 音乐、酷狗音乐浏览与搜索
- 账号登录、歌单同步、收藏、排行榜、歌手、专辑与最近播放
- 播放队列、随机、循环、倍速、睡眠定时、后台播放与锁屏控制
- 带翻译的歌词、外观调节、滚动跟随与点击跳转
- 多种播放器布局、支持的系统上使用液态玻璃样式、主题、壁纸与均衡器
- 本地歌单、离线文件、可导入的音乐源、原生分享与导出
- 中文与英文本地化

## 工程结构

```
LeHe/
  BeansApp.swift              应用入口
  RootView.swift              标签导航与迷你播放器
  DiscoverView.swift          首页、推荐与排行榜
  SearchView.swift            平台搜索与结果导航
  LibraryView.swift           同步与本地音乐库
  ProfileView.swift           账号、外观、备份与设置
  PlayerView.swift            完整播放器与歌词体验
  PlayerManager.swift         队列、播放、历史与恢复
  NetEaseAPI.swift            网易云音乐接入
  QQMusicAPI.swift            QQ 音乐接入
  KugouMusicAPI.swift         酷狗音乐接入
  UnblockService.swift        用户配置的音源解析
  DownloadManager.swift       音频下载与导出
  Theme.swift                 主题与壁纸状态
  Models.swift                共享模型与枚举
```

注：源码在 `LeHe/` 目录下，这是项目内部的目录名，不影响 App 显示的名字（App 显示为 LeHe Music）。

## 构建

要求：

- macOS
- Xcode 26 或更高版本
- XcodeGen

生成工程并构建未签名应用：

```bash
brew install xcodegen
xcodegen generate
xcodebuild \
  -project LeHe.xcodeproj \
  -scheme LeHe \
  -configuration Release \
  -sdk iphoneos \
  -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  build
```

GitHub Actions 工作流可按需构建未签名 IPA。工作流默认用于测试构建，除非明确启用，否则不会创建发布。

## 开发说明

- 本工程使用 SwiftUI，各平台的网络请求封装在对应的 API 文件中。
- 用户配置的音乐源仅保存在本地，不会随本仓库一起发布。
- 请勿提交凭据、Cookie、API 密钥、个人文件、构建产物或本地配置。
- 改动请保持聚焦，提交拉取请求前请先执行 `git diff --check`。

## 许可证

本项目基于 MIT 许可证发布，详见 [LICENSE](LICENSE)。

音乐、商标与平台服务归各自权利方所有。请合理使用本应用，并遵守各平台的服务条款。
