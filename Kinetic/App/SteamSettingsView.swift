import AppKit
import SwiftUI

private typealias Tokens = MainWindowDesignTokens

/// 设置窗口的 Steam 页面（1.0 Module 9）：SteamCMD 安装与 Steam 账号登录。
/// 密码与 Steam 令牌代码只在输入框与 SteamCMD 之间传递，提交后立即清空，不保存。
/// 用户要求（2026-12-09）：简化第一次设置——账号登录放在最前面（首次登录时自动准备 SteamCMD），
/// SteamCMD 卡片移到最后；新手引导里只显示登录与 API Key。
@MainActor
struct SteamSettingsView: View {
    @ObservedObject var steam: SteamAcquisitionService
    /// 1.0 Module 14：在线商店（Steam Web API Key）。
    @ObservedObject var store: SteamStoreService
    /// 1.0 Module 28：Wallpaper Engine 引擎素材。
    var engineAssets: EngineAssetsStore? = nil
    /// 用户决定（2026-10-06）：年龄分级隐藏开关，默认关闭。
    var settings: SettingsStore? = nil
    var onboardingBindingOnly = false

    @State private var apiKeyField = ""
    @State private var apiKeyError: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: MainWindowDesignTokens.Card.groupSpacing) {
                KineticCard { SteamAccountPanel(steam: steam) }
                KineticCard { apiKeySection }
                if let settings {
                    KineticCard { SteamContentRatingSettingsSection(settings: settings) }
                }
                if let engineAssets {
                    KineticCard { EngineAssetsSettingsSection(assets: engineAssets, steam: steam) }
                }
                if !onboardingBindingOnly {
                    KineticCard { WorkshopDependenciesSettingsSection(steam: steam) }
                    KineticCard { steamCMDSection }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // 设置窗口里标题下面已经有间距；新手引导里单独显示时四边留白。
            .padding(.horizontal, 28).padding(.bottom, 28).padding(.top, onboardingBindingOnly ? 28 : 0)
        }
    }

    // MARK: - SteamCMD

    @ViewBuilder
    private var steamCMDSection: some View {
        Text("settings.steam.steamcmd")
            .font(.headline)
        HStack(spacing: 10) {
            switch steam.installState {
            case .installed:
                Label("settings.steam.steamcmd.installed", systemImage: "checkmark")
            case .notInstalled:
                Text("settings.steam.steamcmd.notInstalled")
            case .installing:
                ProgressView().controlSize(.small)
                Text("settings.steam.steamcmd.installing")
            case .failed(let reason):
                Text(reason).foregroundStyle(.red)
            }
            Spacer(minLength: 0)
            if steam.installState != .installing {
                Button(LocalizedStringKey(steam.installState == .installed ? "settings.steam.steamcmd.update"
                                                                             : "settings.steam.steamcmd.install")) {
                    Task { await steam.install() }
                }.kineticGlassButton()
            }
        }
        Text("settings.steam.steamcmd.detail")
            .kineticNote()
    }

    // MARK: - Steam Web API Key

    @ViewBuilder
    private var apiKeySection: some View {
        Text("settings.steam.apiKey")
            .font(.headline)
        if store.hasAPIKey {
            HStack {
                Label("settings.steam.apiKey.saved", systemImage: "checkmark")
                Spacer(minLength: 0)
                Button("settings.steam.apiKey.remove") { store.removeAPIKey() }.kineticGlassButton()
            }
        } else {
            HStack {
                SecureField("settings.steam.apiKey.placeholder", text: $apiKeyField)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 300)
                    .onSubmit(saveAPIKey)
                Button("settings.steam.apiKey.save", action: saveAPIKey).kineticGlassButton()
                    .disabled(apiKeyField.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let apiKeyError {
                Text(apiKeyError).foregroundStyle(.red)
            }
        }
        HStack(alignment: .firstTextBaseline) {
            Text("settings.steam.apiKey.detail")
                .kineticNote()
            Spacer(minLength: 0)
            Button("steam.store.getKey") { NSWorkspace.shared.open(SteamStoreBrowserView.apiKeyPage) }.kineticGlassButton()
        }
        if !store.hasAPIKey {
            Text("settings.steam.apiKey.steps")
                .kineticNote()
        }
    }

    private func saveAPIKey() {
        let key = apiKeyField
        do {
            try store.saveAPIKey(key)
            apiKeyField = ""
            apiKeyError = nil
        } catch {
            apiKeyError = error.localizedDescription
        }
    }
}

// MARK: - Steam 账号

/// 设置 › Steam 的账号卡片（用户要求 2026-12-09：功能与界面对齐 Steam 官方登录）。
/// 步骤与 Steam 相同：账户名称 + 密码 →（需要时）Steam 令牌 5 格代码，输满自动提交；
/// 或在 Steam 手机应用中批准 → 已登录。首次登录时自动安装 SteamCMD，不需要先单独安装。
/// 密码与令牌代码只交给 SteamCMD，提交后立即清空，不保存。外观沿用 Kinetic 的卡片与无色玻璃按钮。
@MainActor
struct SteamAccountPanel: View {
    @ObservedObject var steam: SteamAcquisitionService

    @State private var usernameField = ""
    @State private var passwordField = ""
    @State private var guardCodeField = ""
    @FocusState private var focusedField: Field?

    private enum Field: Hashable { case username, password }

    /// Steam 官方的登录帮助（找回账号、密码与令牌）。
    static let loginHelpPage = URL(string: "https://help.steampowered.com/wizard/HelpWithLogin")!
    private static let formWidth: CGFloat = 320

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch steam.signInState {
            case .signedIn:
                signedIn
            case .needsGuardCode(let kind):
                guardCode(kind)
            case .waitingForMobileConfirmation:
                mobileConfirmation
            case .signingIn:
                signingIn
            case .signedOut, .failed:
                signInForm
            }
            Text("settings.steam.account.detail")
                .kineticNote()
        }
        .animation(.easeInOut(duration: 0.2), value: steam.signInState)
        .onAppear {
            if usernameField.isEmpty { usernameField = steam.username ?? "" }
        }
    }

    // MARK: 已登录

    private var signedIn: some View {
        HStack(spacing: 12) {
            accountSymbol("person.crop.circle.fill")
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: steam.username ?? "")
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                Label("steam.account.signedIn", systemImage: "checkmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Button("settings.steam.signOut") { steam.signOut() }.kineticGlassButton()
        }
    }

    // MARK: 账户名称与密码

    @ViewBuilder
    private var signInForm: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("steam.signIn.title")
                .font(.system(size: 20, weight: .semibold))
            Text("steam.signIn.subtitle")
                .kineticNote()
        }
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("steam.signIn.accountName")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Tokens.accent)
                TextField("", text: $usernameField)
                    .focused($focusedField, equals: .username)
                    .onSubmit { focusedField = .password }
                    .steamLoginInput(isFocused: focusedField == .username)
                    .accessibilityLabel(Text("steam.signIn.accountName"))
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("settings.steam.password")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                SecureField("", text: $passwordField)
                    .focused($focusedField, equals: .password)
                    .onSubmit(signIn)
                    .steamLoginInput(isFocused: focusedField == .password)
                    .accessibilityLabel(Text("settings.steam.password"))
            }
            if case .failed(let failure) = steam.signInState {
                Label {
                    Text(verbatim: failureText(failure))
                } icon: {
                    Image(systemName: "exclamationmark.circle.fill")
                }
                .font(.subheadline)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
            }
            Button(action: signIn) {
                Text("settings.steam.signIn")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity)
            }
            .kineticGlassButton()
            .controlSize(.large)
            .disabled(!canSignIn)
            helpLink("steam.signIn.help")
        }
        .frame(maxWidth: Self.formWidth, alignment: .leading)
        .onAppear {
            focusedField = usernameField.isEmpty ? .username : .password
        }
    }

    private var canSignIn: Bool {
        !usernameField.trimmingCharacters(in: .whitespaces).isEmpty && !passwordField.isEmpty
    }

    /// 登录失败的说明；SteamCMD 没能安装时附上安装失败的原因。
    private func failureText(_ failure: SteamLoginFailure) -> String {
        var text = SteamLoginFailure.describe(failure)
        if case .failed(let reason) = steam.installState { text += " " + reason }
        return text
    }

    // MARK: Steam 令牌

    private func guardCode(_ kind: SteamGuardKind) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                accountSymbol(kind == .email ? "envelope.fill" : "iphone")
                VStack(alignment: .leading, spacing: 3) {
                    Text(LocalizedStringKey(kind == .email ? "steam.guard.email.title" : "steam.guard.twoFactor.title"))
                        .font(.system(size: 15, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    signingInAs
                }
            }
            SteamGuardCodeField(code: $guardCodeField, onComplete: submitGuardCode)
            Text("steam.guard.autoSubmit")
                .kineticNote()
            HStack(spacing: 16) {
                Button("settings.steam.cancel") { steam.cancelSignIn() }.kineticGlassButton()
                helpLink("steam.guard.help")
            }
        }
    }

    // MARK: 在手机上批准

    private var mobileConfirmation: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                accountSymbol("iphone.radiowaves.left.and.right")
                VStack(alignment: .leading, spacing: 3) {
                    Text("steam.mobile.title")
                        .font(.system(size: 15, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    signingInAs
                }
            }
            Text("steam.mobile.detail")
                .kineticNote()
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("steam.mobile.waiting").foregroundStyle(.secondary)
                Spacer(minLength: 12)
                Button("settings.steam.cancel") { steam.cancelSignIn() }.kineticGlassButton()
            }
        }
    }

    // MARK: 正在登录

    private var signingIn: some View {
        HStack(spacing: 12) {
            accountSymbol("person.crop.circle")
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    // 第一次登录时先自动安装 SteamCMD。
                    Text(LocalizedStringKey(steam.installState == .installing ? "steam.signIn.preparing"
                                                                              : "settings.steam.signingIn"))
                        .font(.system(size: 15, weight: .semibold))
                }
                signingInAs
            }
        }
    }

    // MARK: 共用

    @ViewBuilder
    private var signingInAs: some View {
        let name = usernameField.isEmpty ? (steam.username ?? "") : usernameField
        if !name.trimmingCharacters(in: .whitespaces).isEmpty {
            Text(String(format: NSLocalizedString("steam.guard.signingInAs", comment: ""), name))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private func accountSymbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 22, weight: .regular))
            .foregroundStyle(Tokens.accent)
            .frame(width: 44, height: 44)
            .background(Circle().fill(Tokens.accent.opacity(0.14)))
            .accessibilityHidden(true)
    }

    /// 与 Steam 登录页相同的「帮助」入口，打开 Steam 官方帮助。用户要求：交互按钮无色，这里是次要文字按钮。
    private func helpLink(_ title: LocalizedStringKey) -> some View {
        Button {
            NSWorkspace.shared.open(Self.loginHelpPage)
        } label: {
            Text(title).underline()
        }
        .buttonStyle(.plain)
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }

    private func signIn() {
        let username = usernameField
        let password = passwordField
        passwordField = ""
        guard !username.trimmingCharacters(in: .whitespaces).isEmpty, !password.isEmpty else { return }
        Task { await steam.signIn(username: username, password: password) }
    }

    private func submitGuardCode() {
        let code = guardCodeField
        guardCodeField = ""
        steam.submitGuardCode(code)
    }
}

/// Steam 令牌代码：与 Steam 官方登录相同的 5 个字符格。输满 5 位自动提交，也可以直接粘贴。
/// 真正接收输入的是一个看不见的输入框，字符格只负责显示；点按字符格会把焦点交给它。
struct SteamGuardCodeField: View {
    @Binding var code: String
    var length = 5
    let onComplete: () -> Void

    @FocusState private var isFocused: Bool

    private static let cellSize = CGSize(width: 44, height: 52)
    private static let cellSpacing: CGFloat = 8

    var body: some View {
        ZStack {
            TextField("", text: $code)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .onSubmit { if code.count == length { onComplete() } }
                .opacity(0.01)
                .frame(width: totalWidth)
                .accessibilityLabel(Text("settings.steam.guard.code"))
            HStack(spacing: Self.cellSpacing) {
                ForEach(0..<length, id: \.self) { cell($0) }
            }
            .contentShape(Rectangle())
            .onTapGesture { isFocused = true }
            .accessibilityHidden(true)
        }
        .onAppear { DispatchQueue.main.async { isFocused = true } }
        .onChange(of: code) { value in
            let cleaned = Self.clean(value, length: length)
            if cleaned != value {
                code = cleaned
            } else if cleaned.count == length {
                onComplete()
            }
        }
    }

    private var totalWidth: CGFloat {
        CGFloat(length) * Self.cellSize.width + CGFloat(length - 1) * Self.cellSpacing
    }

    private func cell(_ index: Int) -> some View {
        let characters = Array(code)
        let character = index < characters.count ? String(characters[index]) : ""
        let isActive = isFocused && index == min(characters.count, length - 1)
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Text(verbatim: character)
            .font(.system(size: 24, weight: .semibold, design: .monospaced))
            .frame(width: Self.cellSize.width, height: Self.cellSize.height)
            .background(shape.fill(Color.primary.opacity(0.06)))
            .overlay(shape.strokeBorder(isActive ? Tokens.accent : Color.primary.opacity(0.12),
                                        lineWidth: isActive ? 1.5 : 0.5))
    }

    /// 只保留字母与数字，转成大写（Steam 令牌代码不区分大小写），最多 `length` 位。
    static func clean(_ text: String, length: Int = 5) -> String {
        String(text.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(length))
    }
}

private extension View {
    /// 登录表单的输入框：圆角浅色底，获得焦点时描边变为强调色。
    func steamLoginInput(isFocused: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return textFieldStyle(.plain)
            .font(.system(size: 14))
            .padding(.horizontal, 11)
            .frame(height: 34)
            .background(shape.fill(Color.primary.opacity(0.06)))
            .overlay(shape.strokeBorder(isFocused ? Tokens.accent.opacity(0.9) : Color.primary.opacity(0.12),
                                        lineWidth: isFocused ? 1.5 : 0.5))
    }
}

/// 1.0 Module 28：设置 › Steam › Wallpaper Engine 引擎素材。用户可以链接自己的 Wallpaper Engine 文件夹，
/// 或用已登录的 Steam 账号下载（只保留 `assets/`）。素材只保存在这台 Mac 上，Kinetic 不上传、不分发。
struct EngineAssetsSettingsSection: View {
    @ObservedObject var assets: EngineAssetsStore
    @ObservedObject var steam: SteamAcquisitionService
    @State private var errorText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("engineAssets.title").font(.headline)
            statusRow
            downloadRow
            if case .failed(let reason) = assets.downloadPhase {
                Text(reason).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if let errorText {
                Text(errorText).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            Text("engineAssets.detail")
                .kineticNote()
        }
    }

    private var statusRow: some View {
        HStack(spacing: 10) {
            switch assets.status {
            case .notConfigured:
                Text("engineAssets.status.none")
            case .ready(.linked, let name):
                Label(String(format: NSLocalizedString("engineAssets.status.linked", comment: ""), name ?? ""), systemImage: "checkmark")
                    .lineLimit(1)
            case .ready(.downloaded, _):
                Label("engineAssets.status.downloaded", systemImage: "checkmark")
            case .unavailable(_, let reason):
                Text(reason).foregroundStyle(.red).lineLimit(2)
            }
            Spacer(minLength: 0)
            Button("engineAssets.link", action: chooseFolder).kineticGlassButton()
            if assets.hasLink {
                Button("engineAssets.unlink") { errorText = nil; assets.unlink() }.kineticGlassButton()
            }
        }
    }

    private var downloadRow: some View {
        HStack(spacing: 10) {
            switch assets.downloadPhase {
            case .downloading(let progress):
                if let progress {
                    ProgressView(value: progress).frame(width: 160)
                    Text(progress.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
                } else {
                    ProgressView().controlSize(.small)
                    Text("engineAssets.downloading")
                }
                Button("settings.steam.cancel") { assets.cancelDownload() }.kineticGlassButton()
            case .pruning:
                ProgressView().controlSize(.small)
                Text("engineAssets.pruning")
            case .idle, .failed:
                Button(LocalizedStringKey(assets.hasDownload ? "engineAssets.update" : "engineAssets.download")) {
                    errorText = nil
                    assets.startDownload(using: steam)
                }.kineticGlassButton()
                .disabled(!steam.isSignedIn)
                if assets.hasDownload {
                    Button("engineAssets.removeDownload") {
                        do { try assets.removeDownload(); errorText = nil } catch { errorText = error.localizedDescription }
                    }.kineticGlassButton()
                }
                if !steam.isSignedIn {
                    Text("engineAssets.signInFirst").foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = NSLocalizedString("engineAssets.link.prompt", comment: "")
        panel.message = NSLocalizedString("engineAssets.link.message", comment: "")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try assets.link(folder: url); errorText = nil } catch { errorText = error.localizedDescription }
    }
}

/// 1.0 Module 28.4：设置 › Steam › 创意工坊依赖项。列出资料库中 Scene 壁纸缺少的依赖项（素材包），
/// 已登录时一次补下。只读本地 `project.json` 统计，不联网。
struct WorkshopDependenciesSettingsSection: View {
    @ObservedObject var steam: SteamAcquisitionService
    @State private var missing = SteamAcquisitionService.MissingDependencies()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("dependencies.title").font(.headline)
            HStack(spacing: 10) {
                switch steam.dependencyDownload {
                case .downloading(let completed, let total):
                    ProgressView(value: Double(completed), total: Double(max(total, 1))).frame(width: 160)
                    Text(String(format: NSLocalizedString("dependencies.downloading", comment: ""), min(completed + 1, total), total))
                        .monospacedDigit()
                case .idle:
                    if missing.isEmpty {
                        Label("dependencies.none", systemImage: "checkmark")
                    } else {
                        Text(String(format: NSLocalizedString("dependencies.missing", comment: ""), missing.wallpaperCount, missing.ids.count))
                    }
                }
                Spacer(minLength: 0)
                if steam.dependencyDownload == .idle, !missing.isEmpty {
                    Button("dependencies.download") {
                        Task { await steam.downloadMissingLibraryDependencies() }
                    }.kineticGlassButton()
                    .disabled(!steam.isSignedIn || steam.installState != .installed)
                }
            }
            if steam.dependencyDownload == .idle, !missing.isEmpty, !steam.isSignedIn {
                Text("engineAssets.signInFirst").foregroundStyle(.secondary)
            }
            ForEach(failures) { failure in
                Text(String(format: NSLocalizedString("dependencies.failed", comment: ""), failure.id, failure.reason))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("dependencies.detail")
                .kineticNote()
        }
        .onAppear(perform: refresh)
        .onChange(of: steam.dependencyDownload) { _ in refresh() }
    }

    private struct Failure: Identifiable { let id: String; let reason: String }

    /// 仍然缺少、且最近一次下载失败的依赖项。
    private var failures: [Failure] {
        missing.ids.compactMap { id in steam.dependencyFailures[id].map { Failure(id: id, reason: $0) } }
    }

    private func refresh() { missing = steam.missingLibraryDependencies() }
}

/// 设置 › Steam：在线商店的年龄分级显示。默认全部像普通壁纸一样显示；开启后对应分级不再出现在 Steam 页面，
/// 在筛选器中明确选择该分级时仍显示。
struct SteamContentRatingSettingsSection: View {
    @ObservedObject var settings: SettingsStore

    var body: some View {
        Text("settings.steam.rating")
            .font(.headline)
        Toggle("settings.steam.rating.hideQuestionable", isOn: Binding(
            get: { settings.state.steamHideQuestionable },
            set: { settings.set(\.steamHideQuestionable, to: $0) }))
        Toggle("settings.steam.rating.hideMature", isOn: Binding(
            get: { settings.state.steamHideMature },
            set: { settings.set(\.steamHideMature, to: $0) }))
        Text("settings.steam.rating.detail")
            .kineticNote()
    }
}
