# 🔒 Privacy & Permissions · 隐私与权限声明

> [!IMPORTANT]
> **Kinetic never saves your Steam password.** Sign in by scanning a QR code with the **Steam Mobile App**, or with your password, which goes once to **DepotDownloader, the open-source Steam downloader**, and from there straight to Steam. Every system permission is **optional** and used **only for wallpaper features**. **No analytics, no tracking, no Kinetic account or server.**
>
> **Kinetic 不会保存你的 Steam 账号密码。** 可以用 **Steam 手机应用扫码**登录；用密码登录时，密码只交给开源的 Steam 下载工具 **DepotDownloader** 一次，由它直接连到 Steam。所有系统权限都是**可选的**，**只用于壁纸相关功能**。**没有统计分析，没有追踪，也没有 Kinetic 自己的账号或服务器。**

### English

**Steam sign-in**
- Scan the QR code in Kinetic's sign-in panel with the **Steam Mobile App** and approve it there; no password is typed at all. Or type your Steam username and password into Kinetic's form: Kinetic hands the password (and any Steam Guard code) once to **[DepotDownloader](https://github.com/SteamRE/DepotDownloader)**, an open-source Steam downloader by SteamRE, which signs in directly with Steam. The password is then discarded: it is never written to disk, the Keychain or any log, and Kinetic itself never sends it anywhere.
- DepotDownloader is not part of Kinetic. On first use Kinetic downloads the official 3.4.0 release from GitHub, checks its SHA-256, and runs it in Kinetic's separate Steam helper, inside Kinetic's own folder (`~/Library/Application Support/Kinetic Steam/DepotDownloader`). Its saved login stays in that folder, the same way the Steam app keeps one. Kinetic remembers only your account name. **Sign Out** deletes both. Your installed Steam app is never touched.
- Workshop browsing uses your own Steam Web API key, stored in the macOS Keychain. **Get Key from Steam** opens Steam's own key page inside Kinetic: you sign in to Steam and accept Steam's terms there yourself, and Kinetic reads the key from the page and saves it. That page keeps no cookies after it closes, and links to other sites open in your browser.

**System permissions.** Nothing is requested at first launch. Each permission is asked for only when you turn on the feature that needs it (or click Allow in the welcome guide), and everything else keeps working if you decline.

| Permission | Used for | What Kinetic does with it |
| --- | --- | --- |
| Screen & System Audio Recording<br>(Screen Recording before macOS 15) | Audio-reactive wallpapers | macOS puts system-audio capture under this permission. Kinetic takes only the sound playing on your Mac and turns it into a frequency spectrum on the device. It never reads, saves or uploads screen images, never records audio to a file, and never uses the microphone. |
| Location (approximate) | Weather effects and weather widgets, only if you pick "use system location" | One approximate fix (about 1 km), sent to Open-Meteo to get your local forecast. You can type a city instead and never grant this. |
| Automation (Music, Spotify) | Now-playing widgets and synced lyrics, only after you click Connect | Reads the current track, artwork and progress. Playback controls run only when you click them. |

Not needed: Accessibility (global shortcuts use Carbon hot keys), Full Disk Access, microphone, camera, contacts or photos. Kinetic runs in the App Sandbox and only opens the files and folders you import or choose.

**Network use**, only for the feature you use:
- **Steam** (Valve's servers): Workshop browsing, the API key page, sign-in and downloads, including Wallpaper Engine's engine assets, which Kinetic downloads after you sign in if your account owns Wallpaper Engine.
- **GitHub**: DepotDownloader itself, downloaded once from SteamRE's official release.
- **Open-Meteo**: weather forecast and city search (approximate coordinates, or the city name you type). The weather widget in the macOS widget gallery fetches the same forecast itself when Kinetic's copy is more than 15 minutes old.
- **LRCLIB** (`lrclib.net`): song title, artist, album and length, to fetch lyrics while a lyrics widget is shown.
- **Spotify's image server**: artwork of the current Spotify track.
- **Web wallpapers**: the pages you choose to load, with camera, microphone and location blocked.
- **Updates**: the Sparkle updater is built in, but release 1.1.2 has no update address set, so it does not check for updates.

### 中文

**Steam 登录**
- 用 **Steam 手机应用**扫描 Kinetic 登录界面上的二维码并在手机上确认，全程不用输入密码。也可以在 Kinetic 的登录框里输入 Steam 用户名和密码：Kinetic 只把密码（以及 Steam 令牌验证码）交给 SteamRE 开源的 Steam 下载工具 **[DepotDownloader](https://github.com/SteamRE/DepotDownloader)** 一次，由它直接向 Steam 登录。之后密码立即丢弃：不写入硬盘、钥匙串或任何日志，Kinetic 自己也不会把它发送到任何地方。
- DepotDownloader 不是 Kinetic 的一部分。第一次使用时，Kinetic 从 GitHub 下载它的官方 3.4.0 版本并核对 SHA-256，在 Kinetic 独立的 Steam 小助手里运行，位置在 Kinetic 专用的文件夹（`~/Library/Application Support/Kinetic Steam/DepotDownloader`）里。它会像 Steam 客户端一样把登录状态保存在这个文件夹里。Kinetic 只记住你的账户名称。点 **退出登录** 会把两者都删掉。不会动你电脑上已安装的 Steam 客户端。
- 浏览创意工坊用的是你自己的 Steam Web API Key，保存在 macOS 钥匙串里。点 **从 Steam 获取密钥** 会在 Kinetic 里打开 Steam 自己的密钥页面：由你自己登录 Steam、同意 Steam 的条款，Kinetic 从页面上读出密钥并保存。这个页面关闭后不保留任何 Cookie，指向其他网站的链接会在你的浏览器里打开。

**系统权限。** 第一次打开时不请求任何权限。只有当你打开需要某项权限的功能（或在欢迎向导里点「允许」）时才会询问；拒绝后其他功能照常使用。

| 权限 | 用途 | Kinetic 如何使用 |
| --- | --- | --- |
| 录屏与系统录音<br>（macOS 15 之前叫「屏幕录制」） | 随音乐律动的壁纸 | macOS 把"获取系统声音"归在这项权限下。Kinetic 只取 Mac 正在播放的声音，在本机转换成频谱。不读取、不保存、不上传任何屏幕画面，不把声音录成文件，也不使用麦克风。 |
| 定位（大致位置） | 天气效果和天气小组件，仅当你选择「使用系统定位」时 | 获取一次大致位置（约 1 公里精度），发给 Open-Meteo 查询当地天气。你也可以直接输入城市，完全不用授权。 |
| 自动化（音乐、Spotify） | 正在播放小组件和同步歌词，仅在你点「连接」之后 | 读取当前曲目、封面和播放进度。播放控制只在你点击按钮时执行。 |

不需要的权限：辅助功能（全局快捷键用的是 Carbon 热键）、完全磁盘访问、麦克风、摄像头、通讯录、照片。Kinetic 运行在 App 沙盒中，只打开你导入或选择的文件和文件夹。

**联网情况**（只在使用对应功能时）：
- **Steam**（Valve 的服务器）：浏览创意工坊、密钥页面、登录和下载，包括 Wallpaper Engine 的引擎素材：如果你的账号拥有 Wallpaper Engine，登录后 Kinetic 会自动下载。
- **GitHub**：DepotDownloader 本身，从 SteamRE 的官方发布页下载一次。
- **Open-Meteo**：天气预报和城市搜索（发送大致坐标或你输入的城市名）。macOS 小组件库里的天气小组件在 Kinetic 的天气数据超过 15 分钟时，会自己获取同一份天气预报。
- **LRCLIB**（`lrclib.net`）：发送歌名、歌手、专辑和时长，在显示歌词小组件时获取歌词。
- **Spotify 图片服务器**：获取当前 Spotify 曲目的封面。
- **网页壁纸**：只加载你选择的网页，并且禁止它使用摄像头、麦克风和定位。
- **更新**：内置了 Sparkle 更新组件，但 1.1.2 版本没有设置更新地址，所以不会检查更新。

---

# Kinetic

**A native live-wallpaper app for macOS on Apple silicon: video, web and Wallpaper Engine scene wallpapers on every display, with desktop widgets, Steam Workshop integration and careful energy management.**

![Platform](https://img.shields.io/badge/platform-macOS%2013%2B-lightgrey)
![Apple silicon](https://img.shields.io/badge/arch-Apple%20silicon-black)
![Swift](https://img.shields.io/badge/Swift-SwiftUI%20%7C%20AppKit%20%7C%20Metal-orange)
![Tests](https://img.shields.io/badge/tests-1%2C239%20passing-brightgreen)
![Version](https://img.shields.io/badge/version-1.1.2-blue)

Kinetic turns the Mac desktop into a live surface. Each display can run its own video, web page or real-time animated scene, with overlays such as a weather-driven particle layer, a Nixie-tube clock or synced song lyrics on top, all sitting behind the Finder's desktop icons. The app pauses itself when the wallpaper can't be seen or the Mac is short on battery, heat or memory, and recovers on its own from bad files and crashes.

It is a complete product rather than a prototype: it was built in stages against a 62-module specification, from core playback through onboarding, crash recovery, backup, automatic updates and release packaging, and ends in a signed release, now at 1.1.2.

---

## Screenshots

**Displays page.** A live preview of what each display shows, with that display's settings next to it, here the adjustable properties of a scene wallpaper.

![Displays page with a live preview of the wallpaper and per-display settings](docs/screenshots/en-display.webp)

| Local library | Steam Workshop |
|---|---|
| ![Local library with video, scene and web wallpapers](docs/screenshots/en-library.webp) | ![Steam Workshop browsing with search](docs/screenshots/en-workshop.webp) |
| Video, scene and web wallpapers with animated posters. | Browse and search the Workshop, then download or apply in one click. |

| Smart Pause and performance | Permissions |
|---|---|
| ![Performance settings showing why a display is paused](docs/screenshots/en-performance.webp) | ![Permissions center](docs/screenshots/en-permissions.webp) |
| Pauses when the wallpaper can't be seen and shows the current reason. | Each permission is optional and explains exactly what it is used for. |

## Features

### Wallpapers
- **Video:** MP4, MOV and M4V, H.264 and HEVC, with HDR passthrough. Speed, volume, frame-rate cap, brightness, contrast, saturation and color effects per video, with a preload memory budget.
- **Web:** any page in a WKWebView, with optional mouse interaction, a tracker block list, custom CSS, and scale, pan and rotation.
- **Scenes:** Wallpaper Engine scene projects rendered with Metal: image layers, effects and materials, particles, puppet animation, text, camera motion, SceneScript, user-adjustable properties, and audio-reactive effects.
- **Apple Aerial:** the aerial videos macOS has already downloaded can be used as wallpapers.
- **Display fit and custom crop:** fill, fit, stretch, or a user-chosen region of the wallpaper for each display.

### Multiple displays
- A different wallpaper and settings on each display, applied independently, with crossfade transitions.
- A live thumbnail of each display that previews the wallpaper together with its overlays before anything reaches the desktop.
- An optional sync that sets the macOS desktop picture to a still of the current wallpaper while a live wallpaper is playing, which also removes the white fade under the menu bar. Stopping playback, turning it off or quitting Kinetic restores the original picture and deletes the still.

### Library and Steam Workshop
- Local import by drag and drop from Finder or an import panel, with poster-frame selection, favorites, search, filters and user lists. Animated posters in GIF, APNG and WebP.
- Workshop browsing through the Steam Web API: search, tags, filters, author search, pagination with Safari-style two-finger swipes between pages, and opt-in hiding of mature content.
- An Apply button on each Workshop poster: a wallpaper that is not downloaded yet is downloaded first and then applied.
- Steam sign-in like Steam's own: scan a QR code with the Steam Mobile App, or use your password with Steam Guard codes or approval in the app. Downloads go through DepotDownloader, natively on Apple silicon: batch downloads, dependency packs, and engine assets fetched automatically after sign-in, then automatic import into the library.
- The Steam Web API key can be fetched in one step inside Kinetic, without copying and pasting.

### Automation
- Per-display playlists, time-of-day schedules, bookmarks, and saved profiles of the whole setup.
- Global keyboard shortcuts (Carbon hot keys, so no Accessibility permission is needed), menu bar control of every display, and launch at login.

### Energy
- Smart Pause for full-screen apps, a locked screen, sleep, low battery, Low Power Mode, heat, memory pressure, chosen apps, and windows that fully cover the wallpaper.
- Lower frame rates on battery or when the Mac runs hot.

### Desktop overlays and widgets
- A grid widget board with small, medium and large widgets.
- Eight widgets for the macOS widget gallery (overview, CPU, memory, GPU, network, disk, power and weather) in small, medium and large sizes, on macOS 14 or later.
- Particle effects with 12 presets (snow, rain, fireflies, sakura, meteors and more), which can follow the current weather.
- A weather widget using Open-Meteo.
- A Nixie-tube clock.
- Now playing for Apple Music and Spotify, with synced lyrics from LRCLIB.
- CPU and memory widgets, and CPU and memory in the menu bar.
- An agent session widget that shows whether local Claude Code or Codex sessions are working or waiting, read from log metadata only, never prompts or replies.

### Interface
- A redesigned main window with grouped cards, poster captions, large page titles and a floating playback bar in glass.
- Simplified Chinese and English, switchable in Settings at any time without restarting the app.

### App lifecycle
- Interactive onboarding that walks through the real interface with spotlights, a permissions center, crash-loop protection with a "re-enable" banner, and a "recent problems" list.
- Versioned backup and restore of all settings, lists, layouts and assignments, with safety copies and rollback on failure.
- Sparkle 2 updates with EdDSA-signed packages.

## At a glance

| | |
|---|---|
| **Platform** | macOS 13 or later, Apple silicon. Uses Liquid Glass on macOS 26, with system materials on older versions |
| **Stack** | Swift, SwiftUI + AppKit, Metal, AVFoundation, WebKit, ScreenCaptureKit, Accelerate, XPC |
| **Code** | About 39,000 lines of Swift in the app, 3,700 in the scene runtime layer, 84,600 in the ported scene engine and 29,500 in tests |
| **Tests** | 1,239 automated tests (957 app tests, 277 scene engine tests, 5 release tool tests) |
| **UI language** | Simplified Chinese and English, switchable in Settings without restarting. Code comments are partly in Chinese |

## What this project demonstrates

- **Deep macOS system integration.** Wallpaper and overlay windows live at the Finder desktop-icon window level, ordered so the wallpaper stays below widgets and widgets below icons, and they stay visible in macOS "Edit Widgets" mode, across Spaces and through display changes, sleep and wake.
- **Real-time graphics and media.** A Metal scene renderer (ported, see Acknowledgements) with shader translation, particles and skeletal (puppet) animation; an AVFoundation + Core Image video pipeline that keeps HDR (HLG / PQ) intact; and a 64-band stereo audio spectrum computed with vDSP from system audio captured through ScreenCaptureKit.
- **Reliability by design.** Every display runs its own explicit state machine: a new wallpaper is prepared off-screen while the old one keeps playing, and is only crossfaded in once its first frame is ready. Failures keep the current desktop. A launch journal detects a wallpaper that crashed the app soon after being applied and holds it back on the next launch. Writes are atomic, and damaged files are backed up rather than overwritten.
- **Security and privacy in a sandboxed app.** The app runs in the App Sandbox. DepotDownloader runs in a separate XPC helper inside a pseudo-terminal, with its home folder redirected into Kinetic's own folder and its download pinned to a SHA-256; passwords and Steam Guard codes are never logged or stored, and the Steam Web API key lives in the Keychain. Web wallpapers are denied camera, microphone, location, pop-ups and file pickers. Scene scripts run in an isolated, terminable context. Scene files are parsed as untrusted input with bounds and path checks. Updates are verified with EdDSA signatures.
- **Energy awareness.** Smart Pause stops playback for full-screen apps, a locked screen, display or system sleep, low battery, Low Power Mode, thermal or memory pressure, and chosen apps. Adaptive frame rate drops scenes to 15 fps and web wallpapers to 30 fps on battery or when the Mac runs hot.
- **Test and release discipline.** 1,239 automated tests, fakes for every system boundary, generated media fixtures, a 30-minute soak test, and scripts that build, check, sign, notarize and package a release.

## Architecture

```mermaid
flowchart LR
    UI["SwiftUI / AppKit UI<br/>main window, menu bar, settings"] --> RT["Runtime<br/>per-display state machines,<br/>playlists, schedules"]
    RT --> VR["Video renderer<br/>AVFoundation + Core Image"]
    RT --> WR["Web renderer<br/>WKWebView"]
    RT --> SR["Scene renderer<br/>KineticSceneRuntime (Metal)"]
    VR & WR & SR --> DW["Desktop windows<br/>icon level, one per display"]
    OV["Overlays and widgets"] --> DW
    SM["System monitor<br/>Smart Pause, adaptive FPS,<br/>audio FFT, metrics"] --> RT
    SM --> OV
    ST["Steam services<br/>Web API, Keychain"] --> LIB["Local library"]
    ST -- XPC --> HP["KineticSteamHelper<br/>DepotDownloader in a pty"]
    LIB --> RT
```

| Path | Contents |
|---|---|
| `Kinetic/App` | SwiftUI and AppKit UI: main window, display workspace, Workshop store, settings, menu bar, shortcuts, updates |
| `Kinetic/Runtime` | Per-display runtime state machine, multi-display controller, playlist player, scheduler, crash journal |
| `Kinetic/DesktopRuntime`, `Kinetic/Crossfade` | Desktop-level windows, display registry, crossfade stage, system wallpaper sync |
| `Kinetic/VideoRenderer`, `WebRenderer`, `SceneRenderer`, `LivePreview` | Renderers and the live thumbnail preview |
| `Kinetic/Overlay` | Overlay windows, widget board, particles, Nixie clock, weather, music and lyrics |
| `KineticWidgets` | WidgetKit extension with the macOS widget-gallery widgets |
| `Kinetic/SystemMonitor` | Smart Pause, adaptive frame rate, CPU and memory, system audio capture and FFT, music reader, agent sessions |
| `Kinetic/Steam`, `KineticSteamHelper` | Workshop Web API, Steam sign-in and DepotDownloader acquisition, the XPC helper |
| `Kinetic/Library`, `Import`, `Delete`, `Launch`, `Onboarding`, `CoreDomain` | Library storage, import, backup, login item, onboarding, value types |
| `Packages/KineticSceneRuntime` | Swift package with the scene runtime and the scene engine ported from macos-wallpaperengine |
| `KineticTests` | 98 test files for the app |
| `Tools` | Fixture generators, release packaging, update signing, release checks |

### Good places to start reading

- [`WallpaperRuntimeMachine.swift`](Kinetic/Runtime/WallpaperRuntimeMachine.swift): the pure state machine behind every display (apply, prepare, promote, pause, fail, recover).
- [`DesktopWallpaperWindow.swift`](Kinetic/DesktopRuntime/DesktopWallpaperWindow.swift) and [`OverlayWindowOwner.swift`](Kinetic/Overlay/OverlayWindowOwner.swift): desktop-level windows and their ordering.
- [`RecoveryJournal.swift`](Kinetic/Runtime/RecoveryJournal.swift): crash-loop protection.
- [`SmartPauseMonitor.swift`](Kinetic/SystemMonitor/SmartPauseMonitor.swift) and [`AdaptiveFrameRate.swift`](Kinetic/SystemMonitor/AdaptiveFrameRate.swift): energy management.
- [`AudioSpectrumAnalyzer.swift`](Kinetic/SystemMonitor/AudioSpectrumAnalyzer.swift): the vDSP FFT behind audio-reactive scenes.
- [`SteamHelperService.swift`](KineticSteamHelper/SteamHelperService.swift) and [`SteamHelperShared.swift`](Kinetic/Steam/SteamHelperShared.swift): the sandbox-escaping XPC helper and its pseudo-terminal.
- [`SceneScriptExecutor.swift`](Packages/KineticSceneRuntime/Sources/KineticSceneRuntime/SceneScriptExecutor.swift): running untrusted scene scripts safely.
- [`KineticBackup.swift`](Kinetic/Library/KineticBackup.swift): the versioned backup format.
- [`release_check.sh`](Tools/release_check.sh): the pre-release checks on a built app.

## Testing

| Target | Framework | Tests |
|---|---|---|
| `KineticTests` (app) | XCTest | 957 |
| `KineticSceneRuntimeTests` | XCTest | 159 |
| `KineticWPEEngineTests` | XCTest + Swift Testing | 29 + 89 |
| `Tools/test_release_tools.py` | Python unittest | 5 |

**How the tests are built**

- **Pure logic first.** State machines, playlists, schedules, settings and backups are tested as plain values, without windows, renderers or media.
- **Fakes at every system boundary.** A scripted fake DepotDownloader process (output, QR codes, prompts, Steam Guard, exit codes), a stand-in for the login item service, injectable thermal state, and replaceable system wallpaper calls, so tests never touch the real desktop picture.
- **Real-system integration tests.** Desktop windows are checked at the real Finder icon level and order; multi-display tests check that applying or failing on one display never touches another; WebKit, Metal and AVFoundation rendering run for real.
- **Generated fixtures.** Short H.264, HEVC HLG, rotated and deliberately corrupt videos, animated posters and synthetic scenes are produced by scripts in `Tools/`. The repository contains no user media, downloaded wallpapers or credentials.
- **Failure and recovery.** Corrupt, missing and remote files, failures in the middle of a crossfade, crashes soon after applying a wallpaper, and foreign, newer or oversized backups all keep the current desktop and configuration intact.
- **Untrusted input.** Numeric bounds and path safety for scene files, and malformed data that is preserved instead of overwritten.
- **Long-running and visual checks.** A 30-minute desktop soak test runs from its own scheme. Snapshot tests render key views to PNG for visual review. Release-readiness tests check the version and bundled licenses.
- **Honest skips.** Tests that need an unlocked screen, network, real audio or a second display skip with a stated reason instead of failing.

## Build from source

You don't have to trust a downloaded binary: you can build Kinetic yourself from this repository and run your own build.

**Requirements**

- A Mac with Apple silicon. The project builds for arm64 only.
- Xcode 26 or later, because the app uses the macOS 26 SDK for Liquid Glass. Xcode 26 itself needs macOS Sequoia 15.6 or later. The app you build runs on macOS 13 or later.
- An Apple ID added in Xcode › Settings › Accounts. A free Personal Team is enough; no paid developer account is needed.

**1. Get the code**

```sh
git clone https://github.com/Wuyeh/Kinetic.git
cd Kinetic
open Kinetic.xcodeproj
```

On first open Xcode fetches the only external package, [Sparkle](https://github.com/sparkle-project/Sparkle), from GitHub.

**2. Sign it with your own team**

The project uses manual signing with the maintainer's team, so you need to point it at yours:

1. If you don't have an Apple Development certificate yet, create one in Xcode › Settings › Accounts › your team › Manage Certificates… › + › Apple Development.
2. In Xcode, select the **Kinetic project** (not a target), open **Build Settings**, search for **Development Team**, and choose your team. This applies to every target.

For command-line builds you can pass your Team ID instead. It is the `OU` value printed by:

```sh
security find-certificate -c "Apple Development" -p | openssl x509 -noout -subject
```

**3. Build and run**

In Xcode, choose the **Kinetic** scheme and **My Mac**, then Product › Run (⌘R). Or build a Release copy from the command line:

```sh
xcodebuild -project Kinetic.xcodeproj -scheme Kinetic \
  -configuration Release -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .build/DerivedData \
  DEVELOPMENT_TEAM=YOUR_TEAM_ID build

open .build/DerivedData/Build/Products/Release/Kinetic.app
```

You can copy `Kinetic.app` to `/Applications` if you want to keep it.

**Good to know**

- Because you built it on your own Mac, macOS doesn't show the first-launch warning that downloaded copies get.
- Keep signing with the same team. macOS ties permissions such as Screen & System Audio Recording to the app's signature, so a stable signature keeps them across rebuilds, while "Sign to Run Locally" builds lose them each time.
- Builds from source have no update address, so they never check for updates. To update, run `git pull` and build again.
- Run only one copy at a time: your build and the release use the same bundle identifier, so quit the other one first.
- To run the test suites, see [Building and testing](#building-and-testing).

## Building and testing

Requirements: an Apple silicon Mac and a full Xcode installation.

1. Open `Kinetic.xcodeproj`.
2. Under Signing, choose your own team and a valid certificate. The team in the project is only for the maintainer's builds. A stable signature keeps screen and audio permissions across rebuilds.

```sh
# App build and tests
xcodebuild -project Kinetic.xcodeproj -scheme Kinetic \
  -configuration Debug -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .build/DerivedData build test

# Scene engine tests (XCTest and Swift Testing)
xcodebuild -workspace Kinetic.xcworkspace -scheme KineticSceneRuntime-Tests \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .build/DerivedData test
```

Desktop and web rendering tests need an unlocked, awake screen.

### Release packaging

```sh
Tools/UpdateRelease/build_release.sh .build/ReleaseCandidate/1.1.2
python3 -I Tools/test_release_tools.py
```

The script builds the project and writes a signed app, ZIP, DMG, check report and SHA-256 manifest. The DMG opens as a drag-to-Applications window; the script makes it with dmgbuild in a local virtual environment (`.build/dmg-tools`), which needs Python 3.10 or later and network access the first time. By default it reuses `.build/DerivedData-Merged`; pass `--derived-data <path>` to change that. Run the tests before opening the Release app, so macOS doesn't pick the Debug test host.

A build signed with a development certificate is a local release candidate, not a Gatekeeper-approved public release. Public distribution needs a Developer ID Application certificate, notarization credentials and a permanent HTTPS update feed:

```sh
Tools/UpdateRelease/build_release.sh .build/Release/1.1.2 \
  --developer-id --notary-profile kinetic-notary \
  --feed https://example.com/kinetic/appcast.xml
```

`kinetic-notary` is a `notarytool` keychain profile you create yourself; the script never asks for a password. Keep the update signing key on the build machine with an offline backup, and never commit it. Builds without a feed URL don't check for updates.

## Limitations

- Scene support depends on the features and resources each author used; not every Wallpaper Engine project is supported yet.
- Engine resources and Workshop content are not distributed with the source. Workshop browsing and downloads need your own Steam account and Web API key, and the engine assets need an account that owns Wallpaper Engine.
- The 1.1.2 build is signed with a development certificate, not Developer ID, and has no production update feed, so macOS asks for confirmation the first time it opens.

## Acknowledgements

- The scene engine that renders Wallpaper Engine scenes (`Packages/KineticSceneRuntime/Sources/KineticWPEEngine`) is inspired from [macos-wallpaperengine](https://github.com/Paradox07127/macos-wallpaperengine) by Paradox07127 and the Loomscreen contributors, under the MIT License. Thank you for making it open source. The license text is kept in [`UPSTREAM_LICENSE.txt`](Packages/KineticSceneRuntime/Sources/KineticWPEEngine/UPSTREAM_LICENSE.txt), with the copyright notice in [`NOTICE.md`](Packages/KineticSceneRuntime/NOTICE.md).
- Updates use [Sparkle](https://sparkle-project.org) (MIT License).
- Steam sign-in and downloads use [DepotDownloader](https://github.com/SteamRE/DepotDownloader) by SteamRE (GPL-2.0). It is not bundled: Kinetic downloads the official release at first use and runs it as a separate program. Its source link and license text are in [`DepotDownloader-NOTICE.txt`](Kinetic/Resources/Acknowledgements/DepotDownloader-NOTICE.txt).
- Weather data comes from [Open-Meteo](https://open-meteo.com) and synced lyrics from [LRCLIB](https://lrclib.net).
- An experimental scene engine written from scratch for Kinetic lives on the [`new-engine`](https://github.com/Wuyeh/Kinetic/tree/new-engine) branch. Releases use the ported engine.

## Author

Designed and built by [Wuyeh](https://github.com/Wuyeh).

---

# Kinetic（中文版）

**一款为 Apple 芯片 Mac 打造的原生动态壁纸 App：每块显示器都能播放视频、网页和 Wallpaper Engine 场景壁纸，并带有桌面小组件、Steam 创意工坊集成和细致的能耗管理。**

Kinetic 让 Mac 桌面"动起来"。每块显示器都可以独立播放自己的视频、网页或实时动画场景，上面还能叠加天气驱动的粒子层、辉光管时钟或同步歌词等叠加层，而这一切都位于访达的桌面图标之下。当壁纸看不见，或者 Mac 电量、温度、内存吃紧时，App 会自动暂停；遇到损坏的文件或崩溃也能自行恢复。

它是一个完整的产品，而不是原型：按照一份 62 个模块的规格分阶段开发，从核心播放一路做到新手引导、崩溃恢复、备份、自动更新和发布打包，最终产出签名的正式版本，目前为 1.1.2。

## 截图

**显示器页面。** 实时预览每块显示器正在显示的内容，旁边可以设置播放、显示方式、帧率、HDR 和亮度。

![显示器页面：壁纸实时预览与每块显示器的设置](docs/screenshots/zh-display.webp)

| 本地资料库 | Steam 创意工坊 |
|---|---|
| ![本地资料库：视频、场景和网页壁纸](docs/screenshots/zh-library.webp) | ![浏览和搜索 Steam 创意工坊](docs/screenshots/zh-workshop.webp) |
| 视频、场景、网页壁纸，支持动态海报。 | 浏览和搜索创意工坊，一键下载或应用。 |

| 智能暂停与性能 | 权限 |
|---|---|
| ![性能设置，显示当前暂停原因](docs/screenshots/zh-performance.webp) | ![权限中心](docs/screenshots/zh-permissions.webp) |
| 壁纸看不见时自动暂停，并显示当前暂停原因。 | 每项权限都是可选的，并写明具体用途。 |

## 功能

### 壁纸
- **视频：** 支持 MP4、MOV、M4V，H.264 与 HEVC，保留 HDR。每个视频可单独设置速度、音量、帧率上限、亮度、对比度、饱和度和颜色效果，并有预加载内存预算。
- **网页：** 用 WKWebView 加载任意网页，可选鼠标交互、追踪器拦截列表、自定义 CSS，以及缩放、平移和旋转。
- **场景：** 用 Metal 渲染 Wallpaper Engine 场景项目：图像图层、效果与材质、粒子、人偶动画、文字、镜头运动、SceneScript、用户可调属性，以及随音频律动的效果。
- **Apple 航拍：** 可以把 macOS 已经下载的航拍视频用作壁纸。
- **显示适配与自定义显示范围：** 每块显示器可选择填充、适应、拉伸，或自己框选壁纸的显示区域。

### 多显示器
- 每块显示器使用不同的壁纸和设置，各自独立应用，切换时交叉淡入淡出。
- 每块显示器都有实时缩略图，在真正应用到桌面之前，就能把壁纸和叠加层放在一起预览。
- 可选「同步为系统壁纸」：动态壁纸播放时把 macOS 桌面图片设为当前壁纸的静态画面，菜单栏下方的渐变白边也随之消失；停止播放、关闭开关或退出 Kinetic 时恢复原来的图片并删除静态画面。

### 资料库与 Steam 创意工坊
- 本地导入：从访达拖放或通过导入面板添加，可选封面帧、收藏、搜索、筛选和自建列表。支持 GIF、APNG、WebP 动态海报。
- 通过 Steam Web API 浏览创意工坊：搜索、标签、筛选、作者搜索、分页，支持 Safari 式双指轻扫翻页，成人内容可选择隐藏。
- 每张创意工坊海报上都有「应用」按钮：还没下载的壁纸会先下载再应用。
- 和 Steam 官方一样的登录：用 Steam 手机应用扫码，或者用密码登录，支持 Steam 令牌验证码和在手机上确认。通过 DepotDownloader 下载，在 Apple 芯片上原生运行：支持批量下载、依赖素材包，登录后自动下载引擎素材，下载后自动导入资料库。
- 在 Kinetic 里一键获取 Steam Web API Key，不用复制粘贴。

### 自动化
- 按显示器设置的壁纸列表轮播、按时段定时切换、书签，以及保存整套设置的方案。
- 全局快捷键（使用 Carbon 热键，不需要辅助功能权限）、在菜单栏控制每块显示器，以及登录时自动启动。

### 能耗
- 智能暂停：全屏 App、锁屏、睡眠、低电量、低电量模式、过热、内存压力、指定的 App，以及窗口完全挡住壁纸时都会暂停。
- 使用电池或 Mac 发热时自动降低帧率。

### 桌面叠加层与小组件
- 网格式小组件面板，提供小、中、大三种尺寸。
- 8 个可以加入 macOS 小组件库的小组件（系统概览、CPU、内存、GPU、网络、磁盘、电源、天气），小、中、大三种尺寸，需要 macOS 14 或更高版本。
- 12 种粒子效果预设（雪、雨、萤火虫、樱花、流星等），可以跟随当前天气变化。
- 使用 Open-Meteo 数据的天气小组件。
- 辉光管时钟。
- Apple Music 与 Spotify 的正在播放信息，以及来自 LRCLIB 的同步歌词。
- CPU 与内存小组件，菜单栏也可显示 CPU 和内存。
- Agent 会话小组件：显示本机 Claude Code 或 Codex 会话是在工作还是在等待，只读取日志元数据，从不读取提示词或回复内容。

### 界面
- 重新设计的主窗口：分组卡片、海报说明文字、大号页面标题，以及玻璃质感的悬浮播放栏。
- 简体中文和英文，可随时在设置中切换，无需重启 App。

### App 生命周期
- 交互式新手引导，用聚光灯效果带你走一遍真实界面；权限中心；防止反复崩溃的保护机制和「重新启用」横幅；「最近的问题」列表。
- 带版本号的备份与恢复，涵盖所有设置、列表、布局和显示器分配，恢复前留安全副本，失败时自动回滚。
- Sparkle 2 更新，更新包使用 EdDSA 签名。

## 概览

| | |
|---|---|
| **平台** | macOS 13 或更高版本，Apple 芯片。macOS 26 上使用 Liquid Glass，旧版本使用系统材质 |
| **技术栈** | Swift、SwiftUI + AppKit、Metal、AVFoundation、WebKit、ScreenCaptureKit、Accelerate、XPC |
| **代码量** | App 约 39,000 行 Swift，场景运行时层 3,700 行，移植的场景引擎 84,600 行，测试 29,500 行 |
| **测试** | 1,239 个自动化测试（App 测试 957 个，场景引擎测试 277 个，发布工具测试 5 个） |
| **界面语言** | 简体中文和英文，可在设置中切换，无需重启。代码注释部分为中文 |

## 这个项目展示了什么

- **深度的 macOS 系统集成。** 壁纸窗口和叠加层窗口都位于访达桌面图标所在的窗口层级，并排好顺序：壁纸在小组件之下，小组件在图标之下。在 macOS「编辑小组件」模式下、切换空间、显示器变化以及睡眠唤醒后都能保持可见。
- **实时图形与媒体。** Metal 场景渲染器（移植而来，见「致谢」），包含着色器转换、粒子和骨骼（人偶）动画；AVFoundation + Core Image 视频管线，完整保留 HDR（HLG / PQ）；通过 ScreenCaptureKit 获取系统音频，用 vDSP 计算 64 频段立体声频谱。
- **以可靠性为设计核心。** 每块显示器都运行自己明确的状态机：新壁纸在屏幕外准备，旧壁纸继续播放，等新壁纸第一帧就绪后才交叉淡入。出错时保留当前桌面不变。启动日志能发现应用后不久就让 App 崩溃的壁纸，并在下次启动时暂不加载它。写入都是原子操作，损坏的文件会先备份而不是直接覆盖。
- **沙盒 App 中的安全与隐私。** App 运行在 App 沙盒中。DepotDownloader 在独立的 XPC 小助手里、通过伪终端运行，它的用户目录被重定向到 Kinetic 自己的文件夹，下载时核对固定的 SHA-256；密码和 Steam 令牌验证码从不记录日志、从不保存，Steam Web API Key 保存在钥匙串里。网页壁纸被禁止使用摄像头、麦克风、定位、弹出窗口和文件选择框。场景脚本在隔离、可随时终止的环境中运行。场景文件作为不可信输入解析，带有边界和路径检查。更新包通过 EdDSA 签名校验。
- **能耗意识。** 智能暂停会在全屏 App、锁屏、显示器或系统睡眠、低电量、低电量模式、温度或内存压力以及指定 App 运行时停止播放。自适应帧率会在使用电池或 Mac 发热时把场景降到 15 fps、网页壁纸降到 30 fps。
- **测试与发布规范。** 1,239 个自动化测试，每个系统边界都有替身（fake），自动生成的媒体测试素材，30 分钟长时间运行测试，以及用于构建、检查、签名、公证和打包发布版本的脚本。

## 架构

```mermaid
flowchart LR
    UI["SwiftUI / AppKit 界面<br/>主窗口、菜单栏、设置"] --> RT["运行时<br/>每块显示器的状态机、<br/>壁纸列表、定时"]
    RT --> VR["视频渲染器<br/>AVFoundation + Core Image"]
    RT --> WR["网页渲染器<br/>WKWebView"]
    RT --> SR["场景渲染器<br/>KineticSceneRuntime (Metal)"]
    VR & WR & SR --> DW["桌面窗口<br/>图标层级，每块显示器一个"]
    OV["叠加层与小组件"] --> DW
    SM["系统监控<br/>智能暂停、自适应帧率、<br/>音频 FFT、性能指标"] --> RT
    SM --> OV
    ST["Steam 服务<br/>Web API、钥匙串"] --> LIB["本地资料库"]
    ST -- XPC --> HP["KineticSteamHelper<br/>在伪终端中运行 DepotDownloader"]
    LIB --> RT
```

| 路径 | 内容 |
|---|---|
| `Kinetic/App` | SwiftUI 与 AppKit 界面：主窗口、显示器工作区、创意工坊商店、设置、菜单栏、快捷键、更新 |
| `Kinetic/Runtime` | 每块显示器的运行时状态机、多显示器控制器、壁纸列表播放器、定时器、崩溃日志 |
| `Kinetic/DesktopRuntime`、`Kinetic/Crossfade` | 桌面层级窗口、显示器登记、交叉淡入淡出、同步为系统壁纸 |
| `Kinetic/VideoRenderer`、`WebRenderer`、`SceneRenderer`、`LivePreview` | 各渲染器与实时缩略图预览 |
| `Kinetic/Overlay` | 叠加层窗口、小组件面板、粒子、辉光管时钟、天气、音乐与歌词 |
| `KineticWidgets` | WidgetKit 扩展，提供 macOS 小组件库里的小组件 |
| `Kinetic/SystemMonitor` | 智能暂停、自适应帧率、CPU 与内存、系统音频获取与 FFT、音乐读取、Agent 会话 |
| `Kinetic/Steam`、`KineticSteamHelper` | 创意工坊 Web API、Steam 登录与 DepotDownloader 下载、XPC 小助手 |
| `Kinetic/Library`、`Import`、`Delete`、`Launch`、`Onboarding`、`CoreDomain` | 资料库存储、导入、备份、登录项、新手引导、值类型 |
| `Packages/KineticSceneRuntime` | Swift 包，包含场景运行时和从 macos-wallpaperengine 移植的场景引擎 |
| `KineticTests` | App 的 98 个测试文件 |
| `Tools` | 测试素材生成器、发布打包、更新签名、发布检查 |

### 推荐从这些文件开始阅读

- [`WallpaperRuntimeMachine.swift`](Kinetic/Runtime/WallpaperRuntimeMachine.swift)：每块显示器背后的纯状态机（应用、准备、切换、暂停、失败、恢复）。
- [`DesktopWallpaperWindow.swift`](Kinetic/DesktopRuntime/DesktopWallpaperWindow.swift) 和 [`OverlayWindowOwner.swift`](Kinetic/Overlay/OverlayWindowOwner.swift)：桌面层级窗口及其排列顺序。
- [`RecoveryJournal.swift`](Kinetic/Runtime/RecoveryJournal.swift)：防止反复崩溃的保护。
- [`SmartPauseMonitor.swift`](Kinetic/SystemMonitor/SmartPauseMonitor.swift) 和 [`AdaptiveFrameRate.swift`](Kinetic/SystemMonitor/AdaptiveFrameRate.swift)：能耗管理。
- [`AudioSpectrumAnalyzer.swift`](Kinetic/SystemMonitor/AudioSpectrumAnalyzer.swift)：随音频律动场景背后的 vDSP FFT。
- [`SteamHelperService.swift`](KineticSteamHelper/SteamHelperService.swift) 和 [`SteamHelperShared.swift`](Kinetic/Steam/SteamHelperShared.swift)：用于突破沙盒限制的 XPC 小助手及其伪终端。
- [`SceneScriptExecutor.swift`](Packages/KineticSceneRuntime/Sources/KineticSceneRuntime/SceneScriptExecutor.swift)：安全地运行不可信的场景脚本。
- [`KineticBackup.swift`](Kinetic/Library/KineticBackup.swift)：带版本号的备份格式。
- [`release_check.sh`](Tools/release_check.sh)：对构建好的 App 进行发布前检查。

## 测试

| 测试目标 | 框架 | 测试数 |
|---|---|---|
| `KineticTests`（App） | XCTest | 957 |
| `KineticSceneRuntimeTests` | XCTest | 159 |
| `KineticWPEEngineTests` | XCTest + Swift Testing | 29 + 89 |
| `Tools/test_release_tools.py` | Python unittest | 5 |

**测试是怎么构建的**

- **先测纯逻辑。** 状态机、壁纸列表、定时、设置和备份都作为普通值来测试，不涉及窗口、渲染器或媒体。
- **每个系统边界都有替身。** 有脚本化的假 DepotDownloader 进程（输出、二维码、提示、Steam 令牌、退出码）、登录项服务的替身、可注入的温度状态，以及可替换的系统壁纸调用，所以测试永远不会改动真实的桌面图片。
- **真实系统集成测试。** 在真实的访达图标层级和顺序下检查桌面窗口；多显示器测试确认在一块显示器上应用或失败绝不会影响另一块；WebKit、Metal 和 AVFoundation 渲染都真实运行。
- **自动生成的测试素材。** 简短的 H.264、HEVC HLG、旋转过的和故意损坏的视频、动态海报以及合成场景，都由 `Tools/` 里的脚本生成。仓库里没有任何用户媒体、下载的壁纸或凭据。
- **失败与恢复。** 损坏、缺失和远程的文件，交叉淡入淡出中途的失败，应用壁纸后不久的崩溃，以及来源不明、版本更新或体积过大的备份，都不会破坏当前的桌面和配置。
- **不可信输入。** 对场景文件做数值边界和路径安全检查；格式错误的数据会被保留，而不是被覆盖。
- **长时间运行与视觉检查。** 30 分钟的桌面长时间运行测试有自己单独的 scheme。快照测试把关键界面渲染成 PNG 以便目视检查。发布就绪测试会检查版本号和随附的许可证。
- **如实跳过。** 需要解锁屏幕、网络、真实音频或第二块显示器的测试，在条件不满足时会说明原因并跳过，而不是直接失败。

## 从源码构建

不想直接运行下载来的程序？你可以用这个仓库自己构建 Kinetic，运行你自己编译的版本。

**要求**

- 一台 Apple 芯片的 Mac。项目只编译 arm64。
- Xcode 26 或更高版本，因为 App 使用 macOS 26 SDK 里的 Liquid Glass。Xcode 26 本身需要 macOS Sequoia 15.6 或更高版本。编译出来的 App 可以在 macOS 13 或更高版本上运行。
- 在 Xcode › 设置 › 账户 里添加一个 Apple ID。免费的个人团队（Personal Team）就够了，不需要付费开发者账号。

**1. 获取代码**

```sh
git clone https://github.com/Wuyeh/Kinetic.git
cd Kinetic
open Kinetic.xcodeproj
```

第一次打开时，Xcode 会从 GitHub 下载唯一的外部依赖 [Sparkle](https://github.com/sparkle-project/Sparkle)。

**2. 用你自己的团队签名**

项目使用手动签名，团队是维护者的，所以需要改成你自己的：

1. 如果你还没有 Apple Development 证书，在 Xcode › 设置 › 账户 › 你的团队 › 管理证书… › + › Apple Development 里创建一个。
2. 在 Xcode 里选中 **Kinetic 项目**（不是某个 target），打开 **Build Settings**，搜索 **Development Team**，选择你的团队。这会作用于所有 target。

用命令行构建时，也可以直接传入你的 Team ID。它就是下面这条命令输出里的 `OU` 值：

```sh
security find-certificate -c "Apple Development" -p | openssl x509 -noout -subject
```

**3. 构建并运行**

在 Xcode 里选择 **Kinetic** scheme 和 **我的 Mac**，然后 Product › Run（⌘R）。或者用命令行构建 Release 版本：

```sh
xcodebuild -project Kinetic.xcodeproj -scheme Kinetic \
  -configuration Release -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .build/DerivedData \
  DEVELOPMENT_TEAM=你的_TEAM_ID build

open .build/DerivedData/Build/Products/Release/Kinetic.app
```

想长期使用的话，可以把 `Kinetic.app` 复制到「应用程序」文件夹。

**注意事项**

- 因为是在你自己的 Mac 上编译的，macOS 不会像对待下载的程序那样在第一次打开时弹出警告。
- 每次都用同一个团队签名。macOS 会把「录屏与系统录音」等权限和 App 的签名绑定，签名不变，重新构建后权限就还在；用「Sign to Run Locally」（本地临时签名）构建则每次都会丢失权限。
- 从源码构建的版本没有设置更新地址，所以不会检查更新。要更新，先 `git pull` 再重新构建。
- 同一时间只运行一个副本：你自己构建的版本和发布版使用相同的 Bundle ID，请先退出另一个。
- 运行测试请看下面的[构建与测试](#构建与测试)。

## 构建与测试

要求：一台 Apple 芯片 Mac，以及完整安装的 Xcode。

1. 打开 `Kinetic.xcodeproj`。
2. 在 Signing 中选择你自己的团队和有效证书。项目里的团队只用于维护者自己的构建。签名保持稳定，重新构建后屏幕和音频权限就不会丢失。

```sh
# 构建 App 并运行测试
xcodebuild -project Kinetic.xcodeproj -scheme Kinetic \
  -configuration Debug -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .build/DerivedData build test

# 场景引擎测试（XCTest 和 Swift Testing）
xcodebuild -workspace Kinetic.xcworkspace -scheme KineticSceneRuntime-Tests \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .build/DerivedData test
```

桌面和网页渲染测试需要屏幕处于解锁、唤醒状态。

### 发布打包

```sh
Tools/UpdateRelease/build_release.sh .build/ReleaseCandidate/1.1.2
python3 -I Tools/test_release_tools.py
```

这个脚本会构建项目，并输出签名的 App、ZIP、DMG、检查报告和 SHA-256 清单。DMG 打开后是一个「拖到应用程序」的安装窗口，由脚本在本地虚拟环境（`.build/dmg-tools`）里用 dmgbuild 制作，需要 Python 3.10 或更高版本，第一次运行时需要联网。默认复用 `.build/DerivedData-Merged`，可以用 `--derived-data <path>` 修改。请先运行测试再打开 Release 版 App，以免 macOS 选中 Debug 测试宿主。

用开发证书签名的构建只是本地候选版本，并不是通过 Gatekeeper 认可的公开发布版本。公开分发需要 Developer ID Application 证书、公证凭据，以及一个长期可用的 HTTPS 更新地址：

```sh
Tools/UpdateRelease/build_release.sh .build/Release/1.1.2 \
  --developer-id --notary-profile kinetic-notary \
  --feed https://example.com/kinetic/appcast.xml
```

`kinetic-notary` 是你自己创建的 `notarytool` 钥匙串配置，脚本从不询问密码。更新签名私钥请保存在构建用的机器上并做离线备份，切勿提交到仓库。没有设置更新地址的构建不会检查更新。

## 局限

- 场景支持程度取决于每位作者用到的功能和素材，目前还不能支持所有 Wallpaper Engine 项目。
- 引擎素材和创意工坊内容不随源码分发。浏览和下载创意工坊需要你自己的 Steam 账号和 Web API Key，下载引擎素材需要账号拥有 Wallpaper Engine。
- 1.1.2 版本使用开发证书签名，而不是 Developer ID，也没有正式的更新地址，所以第一次打开时 macOS 会要求确认。

## 致谢

- 渲染 Wallpaper Engine 场景的场景引擎（`Packages/KineticSceneRuntime/Sources/KineticWPEEngine`）灵感来自 Paradox07127 与 Loomscreen contributors 的 [macos-wallpaperengine](https://github.com/Paradox07127/macos-wallpaperengine)，该项目使用 MIT 许可证。感谢他们开源。许可证全文保存在 [`UPSTREAM_LICENSE.txt`](Packages/KineticSceneRuntime/Sources/KineticWPEEngine/UPSTREAM_LICENSE.txt)，版权声明见 [`NOTICE.md`](Packages/KineticSceneRuntime/NOTICE.md)。
- 更新功能使用 [Sparkle](https://sparkle-project.org)（MIT 许可证）。
- Steam 登录和下载使用 SteamRE 的 [DepotDownloader](https://github.com/SteamRE/DepotDownloader)（GPL-2.0）。它不随 App 分发：Kinetic 在第一次使用时下载官方发布版本，作为独立程序运行。源码地址和许可证全文见 [`DepotDownloader-NOTICE.txt`](Kinetic/Resources/Acknowledgements/DepotDownloader-NOTICE.txt)。
- 天气数据来自 [Open-Meteo](https://open-meteo.com)，同步歌词来自 [LRCLIB](https://lrclib.net)。
- 一个为 Kinetic 从零编写的实验性场景引擎放在 [`new-engine`](https://github.com/Wuyeh/Kinetic/tree/new-engine) 分支上。正式发布版本使用移植的引擎。

## 作者

由 [Wuyeh](https://github.com/Wuyeh) 设计和开发。
