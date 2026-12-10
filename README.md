# Kinetic

**Live wallpapers for macOS.** Play videos, web pages and Wallpaper Engine scenes on your desktop, with a different wallpaper on each display.

![Platform](https://img.shields.io/badge/macOS-13%2B-lightgrey)
![Apple silicon](https://img.shields.io/badge/Apple%20silicon-arm64-black)
[![Release](https://img.shields.io/github/v/release/Wuyeh/Kinetic)](https://github.com/Wuyeh/Kinetic/releases/latest)
[![License](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

**[Download the latest release](https://github.com/Wuyeh/Kinetic/releases/latest)** · [中文说明](#中文)

![Displays page with a live preview of the wallpaper and per-display settings](docs/screenshots/en-display.webp)

## Main features

- **Video, web and scene wallpapers.** MP4 and MOV videos (H.264, HEVC, HDR), any web page, and Wallpaper Engine scenes rendered with Metal, including audio-reactive effects.
- **Every display on its own.** Each display gets its own wallpaper and settings, with a live preview before anything reaches the desktop.
- **Steam Workshop built in.** Browse and search the Workshop inside Kinetic, then download and apply a wallpaper in one click. Sign in by scanning a QR code with the Steam Mobile App.
- **Desktop widgets.** Weather, a Nixie-tube clock, now playing with synced lyrics, CPU and memory, and particle effects such as snow, rain and sakura. Kinetic also adds widgets to the macOS widget gallery.
- **Saves energy.** Smart Pause stops playback when the wallpaper can't be seen (full-screen apps, locked screen, sleep) and lowers the frame rate on battery or when the Mac runs hot.
- **Playlists and schedules.** Rotate wallpapers or change them by time of day, with global shortcuts and menu bar control.
- **English and Simplified Chinese**, switchable at any time in Settings.

| Local library | Steam Workshop |
|---|---|
| ![Local library with video, scene and web wallpapers](docs/screenshots/en-library.webp) | ![Steam Workshop browsing with search](docs/screenshots/en-workshop.webp) |

## Install

1. Download the DMG from [Releases](https://github.com/Wuyeh/Kinetic/releases/latest) and drag Kinetic to Applications.
2. The app is not notarized, so macOS blocks it the first time. On macOS 15 or later, open **System Settings › Privacy & Security** and click **Open Anyway**. On macOS 13 or 14, Control-click Kinetic and choose **Open**.

**Requirements:** a Mac with Apple silicon and macOS 13 or later (widget gallery widgets need macOS 14). The Steam Workshop needs your own Steam account, and scene wallpapers need an account that owns Wallpaper Engine.

## Privacy

- Kinetic never saves your Steam password. You can sign in with a QR code and type no password at all.
- Every system permission is optional and only asked for when you turn on the feature that needs it.
- No analytics, no tracking, no Kinetic account or server.

To report a security problem, see [SECURITY.md](SECURITY.md).

## Build from source

You need Xcode 26 or later and an Apple ID in Xcode (a free Personal Team is enough).

```sh
git clone https://github.com/Wuyeh/Kinetic.git
cd Kinetic
open Kinetic.xcodeproj
```

Select the **Kinetic project**, set **Development Team** in Build Settings to your own team, then choose the **Kinetic** scheme and press ⌘R.

## Acknowledgements

- The scene engine that renders Wallpaper Engine scenes (`Packages/KineticSceneRuntime/Sources/KineticWPEEngine`) is inspired from [macos-wallpaperengine](https://github.com/Paradox07127/macos-wallpaperengine) by Paradox07127 and the Loomscreen contributors, under the MIT License. Thank you for making it open source. The license text is kept in [`UPSTREAM_LICENSE.txt`](Packages/KineticSceneRuntime/Sources/KineticWPEEngine/UPSTREAM_LICENSE.txt), with the copyright notice in [`NOTICE.md`](Packages/KineticSceneRuntime/NOTICE.md).
- Updates use [Sparkle](https://sparkle-project.org) (MIT License).
- Steam sign-in and downloads use [DepotDownloader](https://github.com/SteamRE/DepotDownloader) by SteamRE (GPL-2.0). It is not bundled: Kinetic downloads the official release at first use and runs it as a separate program. See [`DepotDownloader-NOTICE.txt`](Kinetic/Resources/Acknowledgements/DepotDownloader-NOTICE.txt).
- Weather data comes from [Open-Meteo](https://open-meteo.com) and synced lyrics from [LRCLIB](https://lrclib.net).

## License

[MIT](LICENSE) © [Wuyeh](https://github.com/Wuyeh)

---

## 中文

**macOS 动态壁纸。** 在桌面上播放视频、网页和 Wallpaper Engine 场景壁纸，每块显示器都可以用不同的壁纸。

**[下载最新版本](https://github.com/Wuyeh/Kinetic/releases/latest)**

![显示器页面：壁纸实时预览与每块显示器的设置](docs/screenshots/zh-display.webp)

### 主要功能

- **视频、网页和场景壁纸。** 支持 MP4、MOV 视频（H.264、HEVC、HDR）、任意网页，以及用 Metal 渲染的 Wallpaper Engine 场景，包括随音乐律动的效果。
- **每块显示器各自独立。** 每块显示器有自己的壁纸和设置，应用到桌面之前可以先实时预览。
- **内置 Steam 创意工坊。** 在 Kinetic 里浏览和搜索创意工坊，一键下载并应用。用 Steam 手机应用扫码即可登录。
- **桌面小组件。** 天气、辉光管时钟、正在播放和同步歌词、CPU 与内存，以及雪、雨、樱花等粒子效果。还可以把 Kinetic 的小组件加到 macOS 小组件库里。
- **节省电量。** 智能暂停会在壁纸看不见时（全屏 App、锁屏、睡眠）停止播放，使用电池或 Mac 发热时自动降低帧率。
- **轮播和定时切换。** 壁纸可以轮播，也可以按时段自动切换，支持全局快捷键和菜单栏控制。
- **简体中文和英文界面**，可随时在设置中切换。

| 本地资料库 | Steam 创意工坊 |
|---|---|
| ![本地资料库：视频、场景和网页壁纸](docs/screenshots/zh-library.webp) | ![浏览和搜索 Steam 创意工坊](docs/screenshots/zh-workshop.webp) |

### 安装

1. 从 [Releases](https://github.com/Wuyeh/Kinetic/releases/latest) 下载 DMG，把 Kinetic 拖到「应用程序」文件夹。
2. 这个 App 没有经过 Apple 公证，所以第一次打开时 macOS 会拦截。macOS 15 及以上：打开 **系统设置 › 隐私与安全性**，点 **仍要打开**。macOS 13 或 14：按住 Control 点按 Kinetic，选择 **打开**。

**要求：** Apple 芯片的 Mac，macOS 13 或更高版本（macOS 小组件库里的小组件需要 macOS 14）。使用创意工坊需要你自己的 Steam 账号，场景壁纸需要账号拥有 Wallpaper Engine。

### 隐私

- Kinetic 不会保存你的 Steam 密码。可以扫码登录，全程不用输入密码。
- 所有系统权限都是可选的，只在你打开需要它的功能时才会询问。
- 没有统计分析，没有追踪，也没有 Kinetic 自己的账号或服务器。

报告安全问题请看 [SECURITY.md](SECURITY.md)。

### 从源码构建

需要 Xcode 26 或更高版本，并在 Xcode 里登录一个 Apple ID（免费的个人团队就够了）。

```sh
git clone https://github.com/Wuyeh/Kinetic.git
cd Kinetic
open Kinetic.xcodeproj
```

选中 **Kinetic 项目**，在 Build Settings 里把 **Development Team** 改成你自己的团队，然后选择 **Kinetic** scheme，按 ⌘R 运行。

### 致谢

- 渲染 Wallpaper Engine 场景的场景引擎（`Packages/KineticSceneRuntime/Sources/KineticWPEEngine`）灵感来自 Paradox07127 与 Loomscreen contributors 的 [macos-wallpaperengine](https://github.com/Paradox07127/macos-wallpaperengine)，该项目使用 MIT 许可证。感谢他们开源。许可证全文保存在 [`UPSTREAM_LICENSE.txt`](Packages/KineticSceneRuntime/Sources/KineticWPEEngine/UPSTREAM_LICENSE.txt)，版权声明见 [`NOTICE.md`](Packages/KineticSceneRuntime/NOTICE.md)。
- 更新功能使用 [Sparkle](https://sparkle-project.org)（MIT 许可证）。
- Steam 登录和下载使用 SteamRE 的 [DepotDownloader](https://github.com/SteamRE/DepotDownloader)（GPL-2.0）。它不随 App 分发：Kinetic 在第一次使用时下载官方发布版本，作为独立程序运行。详见 [`DepotDownloader-NOTICE.txt`](Kinetic/Resources/Acknowledgements/DepotDownloader-NOTICE.txt)。
- 天气数据来自 [Open-Meteo](https://open-meteo.com)，同步歌词来自 [LRCLIB](https://lrclib.net)。

### 许可证

[MIT](LICENSE) © [Wuyeh](https://github.com/Wuyeh)
