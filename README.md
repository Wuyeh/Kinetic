# 🔒 Privacy & Permissions · 隐私与权限声明

> [!IMPORTANT]
> **Kinetic never saves your Steam password.** Sign-in goes through **SteamCMD, Valve's official Steam client**, straight to Steam. Every system permission is **optional** and used **only for wallpaper features**. **No analytics, no tracking, no Kinetic account or server.**
>
> **Kinetic 不会保存你的 Steam 账号密码。** 登录通过 **Valve 官方的 Steam 客户端 SteamCMD** 直接连到 Steam。所有系统权限都是**可选的**，**只用于壁纸相关功能**。**没有统计分析，没有追踪，也没有 Kinetic 自己的账号或服务器。**

### English

**Steam sign-in**
- You type your Steam username and password into Kinetic's sign-in form. Kinetic hands the password (and any Steam Guard code) once to **SteamCMD, Valve's official command-line Steam client**, which signs in directly with Steam. The password is then discarded: it is never written to disk, the Keychain or any log, and Kinetic itself never sends it anywhere.
- After sign-in, SteamCMD keeps its own saved login, the same way the Steam app does, inside Kinetic's own folder (`~/Library/Application Support/Kinetic Steam/SteamCMD`). Kinetic remembers only your username. **Sign out** deletes both. Your installed Steam app is never touched.
- Workshop browsing uses your own Steam Web API key, stored in the macOS Keychain.

**System permissions.** Nothing is requested at first launch. Each permission is asked for only when you turn on the feature that needs it (or click Allow in the welcome guide), and everything else keeps working if you decline.

| Permission | Used for | What Kinetic does with it |
| --- | --- | --- |
| Screen & System Audio Recording<br>(Screen Recording before macOS 15) | Audio-reactive wallpapers | macOS puts system-audio capture under this permission. Kinetic takes only the sound playing on your Mac and turns it into a frequency spectrum on the device. It never reads, saves or uploads screen images, never records audio to a file, and never uses the microphone. |
| Location (approximate) | Weather effects and weather widgets, only if you pick "use system location" | One approximate fix (about 1 km), sent to Open-Meteo to get your local forecast. You can type a city instead and never grant this. |
| Automation (Music, Spotify) | Now-playing widgets and synced lyrics, only after you click Connect | Reads the current track, artwork and progress. Playback controls run only when you click them. |

Not needed: Accessibility (global shortcuts use Carbon hot keys), Full Disk Access, microphone, camera, contacts or photos. Kinetic runs in the App Sandbox and only opens the files and folders you import or choose.

**Network use**, only for the feature you use:
- **Steam** (Valve's servers): Workshop browsing, sign-in and downloads. SteamCMD itself is downloaded from Valve's official address.
- **Open-Meteo**: weather forecast and city search (approximate coordinates, or the city name you type).
- **LRCLIB** (`lrclib.net`): song title, artist, album and length, to fetch lyrics while a lyrics widget is shown.
- **Spotify's image server**: artwork of the current Spotify track.
- **Web wallpapers**: the pages you choose to load, with camera, microphone and location blocked.
- **Updates**: the Sparkle updater is built in, but release 1.1.0 has no update address set, so it does not check for updates.

### 中文

**Steam 登录**
- 你在 Kinetic 的登录框里输入 Steam 用户名和密码。Kinetic 只把密码（以及 Steam 令牌验证码）交给 **Valve 官方的命令行 Steam 客户端 SteamCMD** 一次，由它直接向 Steam 登录。之后密码立即丢弃：不写入硬盘、钥匙串或任何日志，Kinetic 自己也不会把它发送到任何地方。
- 登录成功后，SteamCMD 会像 Steam 客户端一样保存自己的登录状态，位置在 Kinetic 专用的文件夹（`~/Library/Application Support/Kinetic Steam/SteamCMD`）里。Kinetic 只记住你的用户名。点 **退出登录** 会把两者都删掉。不会动你电脑上已安装的 Steam 客户端。
- 浏览创意工坊用的是你自己的 Steam Web API Key，保存在 macOS 钥匙串里。

**系统权限。** 第一次打开时不请求任何权限。只有当你打开需要某项权限的功能（或在欢迎向导里点「允许」）时才会询问；拒绝后其他功能照常使用。

| 权限 | 用途 | Kinetic 如何使用 |
| --- | --- | --- |
| 录屏与系统录音<br>（macOS 15 之前叫「屏幕录制」） | 随音乐律动的壁纸 | macOS 把"获取系统声音"归在这项权限下。Kinetic 只取 Mac 正在播放的声音，在本机转换成频谱。不读取、不保存、不上传任何屏幕画面，不把声音录成文件，也不使用麦克风。 |
| 定位（大致位置） | 天气效果和天气小组件，仅当你选择「使用系统定位」时 | 获取一次大致位置（约 1 公里精度），发给 Open-Meteo 查询当地天气。你也可以直接输入城市，完全不用授权。 |
| 自动化（音乐、Spotify） | 正在播放小组件和同步歌词，仅在你点「连接」之后 | 读取当前曲目、封面和播放进度。播放控制只在你点击按钮时执行。 |

不需要的权限：辅助功能（全局快捷键用的是 Carbon 热键）、完全磁盘访问、麦克风、摄像头、通讯录、照片。Kinetic 运行在 App 沙盒中，只打开你导入或选择的文件和文件夹。

**联网情况**（只在使用对应功能时）：
- **Steam**（Valve 的服务器）：浏览创意工坊、登录和下载。SteamCMD 本身也从 Valve 官方地址下载。
- **Open-Meteo**：天气预报和城市搜索（发送大致坐标或你输入的城市名）。
- **LRCLIB**（`lrclib.net`）：发送歌名、歌手、专辑和时长，在显示歌词小组件时获取歌词。
- **Spotify 图片服务器**：获取当前 Spotify 曲目的封面。
- **网页壁纸**：只加载你选择的网页，并且禁止它使用摄像头、麦克风和定位。
- **更新**：内置了 Sparkle 更新组件，但 1.1.0 版本没有设置更新地址，所以不会检查更新。

---

# Kinetic

**A native live-wallpaper app for macOS on Apple silicon: video, web and Wallpaper Engine scene wallpapers on every display, with desktop widgets, Steam Workshop integration and careful energy management.**

![Platform](https://img.shields.io/badge/platform-macOS%2013%2B-lightgrey)
![Apple silicon](https://img.shields.io/badge/arch-Apple%20silicon-black)
![Swift](https://img.shields.io/badge/Swift-SwiftUI%20%7C%20AppKit%20%7C%20Metal-orange)
![Tests](https://img.shields.io/badge/tests-1%2C239%20passing-brightgreen)
![Version](https://img.shields.io/badge/version-1.1.0-blue)

Kinetic turns the Mac desktop into a live surface. Each display can run its own video, web page or real-time animated scene, with overlays such as a weather-driven particle layer, a Nixie-tube clock or synced song lyrics on top, all sitting behind the Finder's desktop icons. The app pauses itself when the wallpaper can't be seen or the Mac is short on battery, heat or memory, and recovers on its own from bad files and crashes.

It is a complete product rather than a prototype: it was built in stages against a 62-module specification, from core playback through onboarding, crash recovery, backup, automatic updates and release packaging, and ends in a signed release, now at 1.1.0.

---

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
- An optional sync that sets the macOS desktop picture to a still of the current wallpaper, and restores the original picture when turned off.

### Library and Steam Workshop
- Local import by drag and drop from Finder or an import panel, with poster-frame selection, favorites, search, filters and user lists. Animated posters in GIF, APNG and WebP.
- Workshop browsing through the Steam Web API: search, tags, filters, author search, pagination with Safari-style two-finger swipes between pages, and opt-in hiding of mature content.
- An Apply button on each Workshop poster: a wallpaper that is not downloaded yet is downloaded first and then applied.
- Downloads through SteamCMD, including Steam Guard, batch downloads, dependency packs and engine assets, then automatic import into the library.

### Automation
- Per-display playlists, time-of-day schedules, bookmarks, and saved profiles of the whole setup.
- Global keyboard shortcuts (Carbon hot keys, so no Accessibility permission is needed), menu bar control of every display, and launch at login.

### Energy
- Smart Pause for full-screen apps, a locked screen, sleep, low battery, Low Power Mode, heat, memory pressure, chosen apps, and windows that fully cover the wallpaper.
- Lower frame rates on battery or when the Mac runs hot.

### Desktop overlays and widgets
- A grid widget board with small, medium and large widgets.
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
- **Security and privacy in a sandboxed app.** The app runs in the App Sandbox. SteamCMD runs in a separate XPC helper inside a pseudo-terminal, restricted to Kinetic's own SteamCMD folder; passwords and Steam Guard codes are never logged or stored, and the Steam Web API key lives in the Keychain. Web wallpapers are denied camera, microphone, location, pop-ups and file pickers. Scene scripts run in an isolated, terminable context. Scene files are parsed as untrusted input with bounds and path checks. Updates are verified with EdDSA signatures.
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
    ST -- XPC --> HP["KineticSteamHelper<br/>SteamCMD in a pty"]
    LIB --> RT
```

| Path | Contents |
|---|---|
| `Kinetic/App` | SwiftUI and AppKit UI: main window, display workspace, Workshop store, settings, menu bar, shortcuts, updates |
| `Kinetic/Runtime` | Per-display runtime state machine, multi-display controller, playlist player, scheduler, crash journal |
| `Kinetic/DesktopRuntime`, `Kinetic/Crossfade` | Desktop-level windows, display registry, crossfade stage, system wallpaper sync |
| `Kinetic/VideoRenderer`, `WebRenderer`, `SceneRenderer`, `LivePreview` | Renderers and the live thumbnail preview |
| `Kinetic/Overlay` | Overlay windows, widget board, particles, Nixie clock, weather, music and lyrics |
| `Kinetic/SystemMonitor` | Smart Pause, adaptive frame rate, CPU and memory, system audio capture and FFT, music reader, agent sessions |
| `Kinetic/Steam`, `KineticSteamHelper` | Workshop Web API, SteamCMD acquisition, the XPC helper |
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
- **Fakes at every system boundary.** A scripted fake SteamCMD process (output, prompts, Steam Guard, exit codes), a stand-in for the login item service, injectable thermal state, and replaceable system wallpaper calls, so tests never touch the real desktop picture.
- **Real-system integration tests.** Desktop windows are checked at the real Finder icon level and order; multi-display tests check that applying or failing on one display never touches another; WebKit, Metal and AVFoundation rendering run for real.
- **Generated fixtures.** Short H.264, HEVC HLG, rotated and deliberately corrupt videos, animated posters and synthetic scenes are produced by scripts in `Tools/`. The repository contains no user media, downloaded wallpapers or credentials.
- **Failure and recovery.** Corrupt, missing and remote files, failures in the middle of a crossfade, crashes soon after applying a wallpaper, and foreign, newer or oversized backups all keep the current desktop and configuration intact.
- **Untrusted input.** Numeric bounds and path safety for scene files, and malformed data that is preserved instead of overwritten.
- **Long-running and visual checks.** A 30-minute desktop soak test runs from its own scheme. Snapshot tests render key views to PNG for visual review. Release-readiness tests check the version and bundled licenses.
- **Honest skips.** Tests that need an unlocked screen, network, real audio or a second display skip with a stated reason instead of failing.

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
Tools/UpdateRelease/build_release.sh .build/ReleaseCandidate/1.1.0
python3 -I Tools/test_release_tools.py
```

The script builds the project and writes a signed app, ZIP, DMG, check report and SHA-256 manifest. By default it reuses `.build/DerivedData-Merged`; pass `--derived-data <path>` to change that. Run the tests before opening the Release app, so macOS doesn't pick the Debug test host.

A build signed with a development certificate is a local release candidate, not a Gatekeeper-approved public release. Public distribution needs a Developer ID Application certificate, notarization credentials and a permanent HTTPS update feed:

```sh
Tools/UpdateRelease/build_release.sh .build/Release/1.1.0 \
  --developer-id --notary-profile kinetic-notary \
  --feed https://example.com/kinetic/appcast.xml
```

`kinetic-notary` is a `notarytool` keychain profile you create yourself; the script never asks for a password. Keep the update signing key on the build machine with an offline backup, and never commit it. Builds without a feed URL don't check for updates.

## Limitations

- Scene support depends on the features and resources each author used; not every Wallpaper Engine project is supported yet.
- Engine resources and Workshop content are not distributed with the source. Workshop browsing and downloads need your own Steam account and Web API key, and SteamCMD needs Rosetta on Apple silicon.
- The 1.1.0 build is signed with a development certificate, not Developer ID, and has no production update feed, so macOS asks for confirmation the first time it opens.

## Acknowledgements

- The scene engine that renders Wallpaper Engine scenes (`Packages/KineticSceneRuntime/Sources/KineticWPEEngine`) is inspired from [macos-wallpaperengine](https://github.com/Paradox07127/macos-wallpaperengine) by Paradox07127 and the Loomscreen contributors, under the MIT License. Thank you for making it open source. The license text is kept in [`UPSTREAM_LICENSE.txt`](Packages/KineticSceneRuntime/Sources/KineticWPEEngine/UPSTREAM_LICENSE.txt), with the copyright notice in [`NOTICE.md`](Packages/KineticSceneRuntime/NOTICE.md).
- Updates use [Sparkle](https://sparkle-project.org) (MIT License).
- Weather data comes from [Open-Meteo](https://open-meteo.com) and synced lyrics from [LRCLIB](https://lrclib.net).
- An experimental scene engine written from scratch for Kinetic lives on the [`new-engine`](https://github.com/Wuyeh/Kinetic/tree/new-engine) branch. Releases use the ported engine.

## Author

Designed and built by [Wuyeh](https://github.com/Wuyeh).
