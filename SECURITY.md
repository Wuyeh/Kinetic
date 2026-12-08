# Security Policy

[English](#english) · [中文](#中文)

## English

### Supported versions

| Version | Supported |
|---|---|
| 1.1.x (latest release) and `main` | Yes |
| Older versions | No, please update first |

### Reporting a vulnerability

Please **do not** report security problems in public issues, pull requests or discussions.

Report them privately through GitHub instead:

1. Open the [Security tab](https://github.com/Wuyeh/Kinetic/security) of this repository.
2. Click **Report a vulnerability** (or use [this direct link](https://github.com/Wuyeh/Kinetic/security/advisories/new)).
3. Describe the problem, the affected version, and the steps to reproduce it. A proof of concept, logs or a sample file help a lot.

Only the maintainer ([Wuyeh](https://github.com/Wuyeh)) can see the report. If the button is not available for some reason, open a public issue that says only that you have a security report and asks for a private channel, without any details.

### What happens next

Kinetic is maintained by one person in their spare time. I aim to acknowledge a report within 7 days, keep you updated while it is being fixed, and publish a fix and a GitHub security advisory once a fixed release is out. You will be credited in the advisory unless you prefer not to be.

### Scope

In scope: the Kinetic app and its Steam helper in this repository, including how they handle downloaded or imported wallpaper files (scene, video and web), web wallpapers, the Steam sign-in hand-off to SteamCMD, stored data such as the Steam Web API key in the Keychain, and the update mechanism.

Out of scope: Steam, SteamCMD and the Steam Web API themselves (please report those to Valve), the content of third-party Workshop items, and problems that need an already compromised Mac or physical access to an unlocked Mac.

## 中文

### 支持的版本

| 版本 | 是否支持 |
|---|---|
| 1.1.x（最新发布版）和 `main` | 是 |
| 更早的版本 | 否，请先更新 |

### 报告漏洞

请**不要**在公开的 Issue、Pull Request 或 Discussion 里报告安全问题。

请通过 GitHub 私下报告：

1. 打开本仓库的 [Security 页面](https://github.com/Wuyeh/Kinetic/security)。
2. 点击 **Report a vulnerability**（或直接打开[这个链接](https://github.com/Wuyeh/Kinetic/security/advisories/new)）。
3. 写明问题、受影响的版本和复现步骤。如果能附上概念验证、日志或示例文件，会很有帮助。

只有维护者（[Wuyeh](https://github.com/Wuyeh)）能看到你的报告。如果因为某些原因看不到这个按钮，请开一个公开 Issue，只说明你有安全问题要报告、请求私下联系方式，不要写任何细节。

### 之后会怎样

Kinetic 由一个人利用业余时间维护。我会尽量在 7 天内确认收到报告，修复期间告诉你进展，并在修复版本发布后公开修复内容和 GitHub 安全公告。除非你不希望署名，公告里会致谢你。

### 范围

在范围内：本仓库中的 Kinetic App 和它的 Steam 小助手，包括它们如何处理下载或导入的壁纸文件（场景、视频和网页）、网页壁纸、把 Steam 登录交给 SteamCMD 的过程、存储的数据（例如钥匙串里的 Steam Web API Key），以及更新机制。

不在范围内：Steam、SteamCMD 和 Steam Web API 本身（请报告给 Valve）、第三方创意工坊内容本身，以及需要 Mac 已经被攻破、或需要实际接触一台已解锁 Mac 才能利用的问题。
