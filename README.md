<div align="center">

<img src="docs/app-icon.png" width="120" alt="Antunes" />

# Antunes

聚合音乐客户端 · 一处听五家 · Android / iOS

网易云音乐 · QQ 音乐 · 酷狗音乐 · 汽水音乐 · 波点音乐

</div>

## 简介

Antunes 是一个**聚合音乐客户端**：五个平台的曲库收进同一个界面，一套源码同时产出 Android 与 iOS 两端。

一句话版本：**你不需要在五个 App 之间跳来跳去——搜索一次，想听哪首就听哪首；同一个界面里，两端的每一个像素、每一句文案、每一段动画都一样。**

- **一套代码，两端同貌**：界面由同一份 `app.js` / `app.css` 驱动。iOS 是原生 SwiftUI，Android 用 WebView 复刻同一套布局与交互，原生侧只负责音频播放、缓存、下载与系统集成；板块、文案、动画在两端保持一致。
- **五个平台，一个搜索框**：网易云音乐、QQ 音乐、酷狗音乐、汽水音乐、波点音乐各自登录、各自收藏，也能并存多个账号随时切换；播放时按音源优先级自动挑一个能用的地址，某个平台拿不到就换下一个。
- **列表是干活的，不是摆着看的**：任何歌曲列表都能进多选模式，批量下载、批量收藏、批量加入歌单或新建歌单；歌单本身也能改名、换封面、改简介，跨平台一视同仁。
- **听得见的差别**：无损及以上不再交给系统播放器估算位置，而是整曲落盘后按帧播放，拖动进度条后的声音就是那个时间点该有的声音；音质可在播放页进度条下方实时切换，服务端降档时明确标出来。

本项目基于 [missuo/kumone](https://github.com/missuo/kumone) 的 iOS 客户端改造而来，多平台聚合、Android 移植、双端界面统一与后续维护由 [Anyu](https://github.com/Anyu1014) 完成。

## 功能

- **聚合音源**：五个平台的搜索、歌单、专辑、歌手与每日推荐；播放地址按平台优先级回退，单个平台拿不到就换下一个。
- **多账号**：网易云、QQ 音乐与其余平台可各自登录并保存多份凭证，切换账号时曲库、收藏与播放进度一起切换。
- **批量操作**：任意列表进入多选后，可一次下载、收藏、加入歌单或新建歌单。
- **音质**：七档可选（标准 → 超清母带），播放页进度条下方显示**实际在播档位**，服务端降档时带 `↓` 提示；下载可单独设档位。
- **无损播放**：FLAC 走本地整曲缓存 + 按帧解码，跨过系统播放器对 FLAC 的 seek 误差；下载与离线播放同一套文件。
- **歌词**：逐字擦亮，播放页与横屏漫游共用渲染；支持翻译与罗马音，横屏左封面右歌词、当前行贴竖直中线。
- **横屏**：列表与详情左右分区、各自滚动；顶部是自建的渐进模糊，不遮挡内容。
- **玻璃质感**：原生磨砂 / 清透 / 关闭三档；底栏展开收缩、切换板块都是可抢占的独立动画，支持 iOS 26 液态玻璃。
- **离线**：下载（可排序、按大小/时间，标注实际档位）、边播缓存、下载完整性校验、本地歌词、睡眠定时、音效。
- **其它**：私信与评论、听歌排行（周 / 全部）、自建歌单、系统播放器歌词同步。

## 下载

安装包见 [Releases](https://github.com/Anyu1014/Antunes/releases/latest)，附件里同时提供两端：

| 平台 | 文件 | 要求 |
| --- | --- | --- |
| Android | `Antunes-<版本>.apk` | Android 10（API 29）及以上 |
| iOS | `Antunes-<版本>.ipa` | iOS 17 及以上，需自签名安装 |

## 构建

依赖：Xcode 26+、JDK 21、Android SDK 36、Node 22+。

```sh
# iOS
./Scripts/package.sh ios

# Android
./Scripts/package.sh android

# 双端
./Scripts/package.sh all
```

产物落在 `build/latest/`，历史版本自动归档到 `build/history/`，同时复制一份到 `dist/` 供发布使用。

## 致谢

### 上游项目（本项目由此而来）

- **[missuo](https://github.com/missuo)** —— [kumone](https://github.com/missuo/kumone) 作者。Antunes 的 iOS 端、界面设计与绝大部分业务逻辑直接来自他的工作；没有 kumone 就没有 Antunes。
- **kumone 的贡献者与 MOE AI LLC** —— 上游协议实现、歌词与播放内核。

### 参考实现（备用源码）

- **[youshen2](https://github.com/youshen2)** —— [MeloX](https://github.com/youshen2/MeloX) 作者。以下部分参考了 MeloX 的实现思路：
  - **无损播放**：用 `AVAudioEngine` + `AVAudioPlayerNode.scheduleSegment(startingFrame:)` 按帧定位，绕开系统播放器对 FLAC 的 seek 误差；
  - **音质体系**：档位定义、按歌曲可用性逐档回退、以及「实际在播档位」与「设置档位」分开呈现；
  - **首页推荐**：板块槽位的划分方式，以及服务端不下发某些板块时的本地兜底策略。
  MeloX 以 GPL-3.0 发布，相关实现的使用以其许可证为前提。
- **[Wow-CaiCai](https://github.com/Wow-CaiCai)** —— [Coda](https://github.com/Wow-CaiCai/Coda) 作者。本项目「一处听五家」的形态参考了 Coda：
  - **多平台聚合**：网易云音乐 / QQ 音乐 / 酷狗音乐 / 汽水音乐 / 波点音乐 收在同一个入口，多账号登录与切换；
  - **界面组织**：首页、精选、搜索、歌单、正在播放与歌词在同一套 SwiftUI 结构下跨 Mac / iPhone / iPad 的排布方式。
  Coda 以 AGPL-3.0-or-later 发布，相关实现的使用以其许可证为前提。
- **node-qrcode**（Ryan Day、Soldair、Enrico La Monica）—— 二维码渲染，MIT License。

## 许可证

沿用上游协议，本项目以 **LGPL-3.0-only** 发布，详见 [LICENSE](LICENSE) 与 [COPYING](COPYING)。
本项目与各音乐平台官方无关，仅为个人学习与自用。
