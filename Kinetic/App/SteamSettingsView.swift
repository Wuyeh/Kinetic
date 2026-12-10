import AppKit
import SwiftUI
import WebKit

private typealias Tokens = MainWindowDesignTokens

/// 设置窗口的 Steam 页面（1.0 Module 9）：Steam 账号登录与下载工具（DepotDownloader）。
/// 密码与 Steam 令牌代码只在输入框与 DepotDownloader 之间传递，提交后立即清空，不保存。
/// 用户要求（2026-12-09）：简化第一次设置——账号登录放在最前面（首次登录时自动准备下载工具），
/// 下载工具卡片移到最后；新手引导里只显示登录与 API Key。API Key 可以在 Kinetic 里一键获取。
@MainActor
struct SteamSettingsView: View {
    @ObservedObject var steam: SteamAcquisitionService
    /// 1.0 Module 14：在线商店（Steam Web API Key）。
    @ObservedObject var store: SteamStoreService
    /// 1.0 Module 28：Wallpaper Engine 引擎素材。
    var engineAssets: EngineAssetsStore? = nil
    /// 用户决定（2026-10-06）：年龄分级隐藏开关，默认关闭。
    var settings: SettingsStore? = nil

    /// 用户决定（2026-12-10）：登录、退出、一键获取密钥和年龄分级常用；手动输入密钥、引擎素材、依赖项、
    /// 下载组件和帮助链接放进「高级」。引擎素材放在「高级」最前面，缺少素材时从别处跳过来正好落在它上面。
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: MainWindowDesignTokens.Card.groupSpacing) {
                    KineticCard { SteamAccountPanel(steam: steam, showsHelpLinks: false) }
                    KineticCard { SteamAPIKeySection(store: store, showsManualEntry: false) }
                    if let settings {
                        KineticCard { SteamContentRatingSettingsSection(settings: settings) }
                    }
                    SettingsAdvancedGroup(.steam) {
                        if let engineAssets {
                            KineticCard { EngineAssetsSettingsSection(assets: engineAssets, steam: steam) }
                        }
                        KineticCard { WorkshopDependenciesSettingsSection(steam: steam) }
                        KineticCard { downloaderSection }
                        if !store.hasAPIKey {
                            KineticCard {
                                Text("settings.steam.apiKey.manual").font(.headline)
                                SteamAPIKeyManualEntry(store: store)
                            }
                        }
                        KineticCard {
                            HStack(spacing: 16) {
                                SteamAccountPanel.helpLink("steam.signIn.help")
                                SteamAccountPanel.helpLink("steam.guard.help")
                                Spacer(minLength: 0)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // 设置窗口里标题下面已经有间距。
                .padding(.horizontal, 28).padding(.bottom, 28)
            }
            .scrollsToSettingsAdvanced(.steam, proxy: proxy)
        }
    }

    // MARK: - 下载工具

    @ViewBuilder
    private var downloaderSection: some View {
        Text("settings.steam.downloader")
            .font(.headline)
        HStack(spacing: 10) {
            switch steam.installState {
            case .installed:
                Label("settings.steam.downloader.installed", systemImage: "checkmark")
            case .notInstalled:
                Text("settings.steam.downloader.notInstalled")
            case .installing:
                ProgressView().controlSize(.small)
                Text("settings.steam.downloader.installing")
            case .failed(let reason):
                Text(reason).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if steam.installState != .installing {
                Button(LocalizedStringKey(steam.installState == .installed ? "settings.steam.downloader.reinstall"
                                                                             : "settings.steam.downloader.install")) {
                    Task { await steam.install(reinstall: steam.installState == .installed) }
                }.kineticGlassButton()
            }
        }
        HStack(alignment: .firstTextBaseline) {
            Text(String(format: NSLocalizedString("settings.steam.downloader.detail", comment: ""),
                        SteamHelperConstants.downloaderVersion))
                .kineticNote()
            Spacer(minLength: 0)
            Button("settings.steam.downloader.source") { NSWorkspace.shared.open(SteamHelperConstants.downloaderSourcePage) }
                .kineticGlassButton()
        }
    }
}

// MARK: - Steam Web API Key

/// Steam Web API Key（1.0 Module 14）：设置 › Steam 的卡片内容；新手引导登录 Steam 后的第二段也用它（2026-12-10）。
/// body 是几个并列的视图，放进 KineticCard 时与卡片里其他行的间距相同。
@MainActor
struct SteamAPIKeySection: View {
    @ObservedObject var store: SteamStoreService
    /// 设置 › Steam 把手动输入放进「高级」，这里就不再显示（2026-12-10）。
    var showsManualEntry = true

    @ViewBuilder
    var body: some View {
        Text("settings.steam.apiKey")
            .font(.headline)
        if store.hasAPIKey {
            HStack {
                Label("settings.steam.apiKey.saved", systemImage: "checkmark")
                Spacer(minLength: 0)
                Button("settings.steam.apiKey.remove") { store.removeAPIKey() }.kineticGlassButton()
            }
            Text("settings.steam.apiKey.detail")
                .kineticNote()
        } else {
            // 用户决定（2026-12-09）：一键获取——在 Kinetic 里打开 Steam 的密钥页面，自动填写并自动保存。
            SteamAPIKeyFetchButton(store: store, prominent: true)
            Text("settings.steam.apiKey.steps")
                .kineticNote()
            if showsManualEntry {
                DisclosureGroup("settings.steam.apiKey.manual") {
                    SteamAPIKeyManualEntry(store: store)
                        .padding(.top, 6)
                }
            }
            Text("settings.steam.apiKey.detail")
                .kineticNote()
        }
    }
}

/// 手动输入 Steam Web API Key：输入框、保存按钮和出错时的说明。
@MainActor
struct SteamAPIKeyManualEntry: View {
    @ObservedObject var store: SteamStoreService

    @State private var apiKeyField = ""
    @State private var apiKeyError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: MainWindowDesignTokens.Card.rowSpacing) {
            HStack {
                SecureField("settings.steam.apiKey.placeholder", text: $apiKeyField)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 300)
                    .onSubmit(saveAPIKey)
                Button("settings.steam.apiKey.save", action: saveAPIKey).kineticGlassButton()
                    .disabled(apiKeyField.trimmingCharacters(in: .whitespaces).isEmpty)
                Spacer(minLength: 0)
            }
            if let apiKeyError {
                Text(apiKeyError).foregroundStyle(.red)
            }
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
/// 与 Steam 相同：左边账户名称 + 密码 →（需要时）Steam 令牌 5 格代码，输满自动提交，或在 Steam 手机应用中批准；
/// 右边二维码，用 Steam 手机应用扫描后自动登录。首次登录时自动准备下载工具，不需要先单独安装。
/// 密码与令牌代码只交给 DepotDownloader，提交后立即清空，不保存。外观沿用 Kinetic 的卡片与无色玻璃按钮。
@MainActor
struct SteamAccountPanel: View {
    @ObservedObject var steam: SteamAcquisitionService
    /// 新手引导里气泡标题已经说明是登录 Steam，不再重复「登录 Steam」标题和副标题（2026-12-10）。
    var showsTitle = true
    /// 二维码的边长；新手引导在窗口放不下时缩小（不小于 120 pt）。
    var qrSide: CGFloat = SteamQRSignInPanel.side
    /// 设置 › Steam 把帮助链接放进「高级」，登录表单里就不再显示（2026-12-10）。
    var showsHelpLinks = true

    @State private var usernameField = ""
    @State private var passwordField = ""
    @State private var guardCodeField = ""
    @FocusState private var focusedField: Field?

    private enum Field: Hashable { case username, password }

    /// Steam 官方的登录帮助（找回账号、密码与令牌）。
    static let loginHelpPage = URL(string: "https://help.steampowered.com/wizard/HelpWithLogin")!
    private static let formWidth: CGFloat = 280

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
        if showsTitle {
            VStack(alignment: .leading, spacing: 4) {
                Text("steam.signIn.title")
                    .font(.system(size: 20, weight: .semibold))
                Text("steam.signIn.subtitle")
                    .kineticNote()
            }
        }
        // 和 Steam 一样左右并排；放不下时（新手引导的窄卡片）二维码移到表单上方。
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 24) {
                credentialsForm
                Divider()
                SteamQRSignInPanel(steam: steam, codeSide: qrSide)
            }
            .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 20) {
                SteamQRSignInPanel(steam: steam, codeSide: qrSide)
                credentialsForm
            }
        }
        .onAppear {
            focusedField = usernameField.isEmpty ? .username : .password
            Task { await steam.startQRSignIn() }
        }
        .onDisappear { steam.stopQRSignIn() }
    }

    private var credentialsForm: some View {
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
            if showsHelpLinks { Self.helpLink("steam.signIn.help") }
        }
        .frame(width: Self.formWidth, alignment: .leading)
    }

    private var canSignIn: Bool {
        !usernameField.trimmingCharacters(in: .whitespaces).isEmpty && !passwordField.isEmpty
    }

    /// 登录失败的说明；下载工具没能安装时附上安装失败的原因。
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
            if steam.guardCodeRejected {
                Label("steam.guard.rejected", systemImage: "exclamationmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.red)
            }
            Text("steam.guard.autoSubmit")
                .kineticNote()
            HStack(spacing: 16) {
                Button("settings.steam.cancel") { steam.cancelSignIn() }.kineticGlassButton()
                if showsHelpLinks { Self.helpLink("steam.guard.help") }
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
                    // 第一次登录时先自动安装下载工具。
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
    static func helpLink(_ title: LocalizedStringKey) -> some View {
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

/// 扫码登录（用户要求 2026-12-09）：和 Steam 官方登录一样，账户名称旁边显示二维码；用 Steam 手机应用扫描并在手机上确认后
/// 自动登录。二维码由 DepotDownloader 向 Steam 申请，Steam 定期更换，这里随之更新。
@MainActor
struct SteamQRSignInPanel: View {
    @ObservedObject var steam: SteamAcquisitionService

    static let side: CGFloat = 176
    /// The code itself; the caption below keeps the full width, so a smaller code only makes the panel shorter.
    var codeSide: CGFloat = SteamQRSignInPanel.side

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("steam.qr.title")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Tokens.accent)
            codeCard
            Text("steam.qr.detail")
                .kineticNote()
                .frame(width: Self.side, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var codeCard: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return ZStack {
            shape.fill(Color.white)
            switch steam.qrSignIn {
            case .showing(let code):
                if let image = Self.image(for: code) {
                    Image(decorative: image, scale: 1)
                        .interpolation(.none)
                        .resizable()
                        .aspectRatio(1, contentMode: .fit)
                        .padding(8)
                        .accessibilityElement()
                        .accessibilityLabel(Text("steam.qr.accessibility"))
                }
            case .idle, .preparing:
                status(steam.installState == .installing ? "steam.qr.installing" : "steam.qr.preparing")
            case .finishing:
                status("steam.qr.finishing")
            case .failed(let reason):
                VStack(spacing: 10) {
                    Text(verbatim: reason)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .lineLimit(5)
                        .minimumScaleFactor(0.8)
                    Button("steam.qr.refresh") { Task { await steam.startQRSignIn() } }
                        .kineticGlassButton()
                }
                .padding(12)
            }
        }
        // 二维码始终是白底黑码，卡片里的文字与进度圈也按浅色外观显示。
        .environment(\.colorScheme, .light)
        .frame(width: codeSide, height: codeSide)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        .animation(.easeInOut(duration: 0.2), value: steam.qrSignIn)
    }

    private func status(_ title: LocalizedStringKey) -> some View {
        VStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(12)
    }

    /// 每个模块一个像素的灰度图；显示时不插值放大，边缘清晰。
    nonisolated static func image(for code: SteamQRCode) -> CGImage? {
        let size = code.size
        guard size > 0 else { return nil }
        var pixels = [UInt8](repeating: 255, count: size * size)
        for row in 0..<size {
            for column in 0..<size where code.isDark(row: row, column: column) { pixels[row * size + column] = 0 }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: size,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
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

// MARK: - 一键获取 Steam Web API Key

/// 用户决定（2026-12-09）：一键获取 Steam Web API Key，不用复制粘贴。
/// 在 Kinetic 里打开 Steam 自己的密钥页面（Steam 的网页登录，也可以扫码），Kinetic 替用户填好「域名」；
/// 同意 Steam 的条款并点「注册」仍由用户自己完成（需要时在 Steam 手机应用中确认）。页面显示密钥后自动保存到钥匙串。
@MainActor
struct SteamAPIKeyFetchButton: View {
    @ObservedObject var store: SteamStoreService
    /// 设置与新手引导里作为主要操作显示（大一号）。
    var prominent = false
    @State private var isPresented = false

    var body: some View {
        Button { isPresented = true } label: {
            Label("steam.apiKey.fetch", systemImage: "key")
                .font(prominent ? .system(size: 14, weight: .semibold) : nil)
        }
        .kineticGlassButton()
        .controlSize(prominent ? .large : .regular)
        .sheet(isPresented: $isPresented) {
            SteamAPIKeyFetchSheet(store: store) { isPresented = false }
                .environment(\.locale, AppLanguage.locale)
        }
    }
}

@MainActor
struct SteamAPIKeyFetchSheet: View {
    @ObservedObject var store: SteamStoreService
    let dismiss: () -> Void

    private enum Phase: Equatable {
        case waiting
        case saved
        case failed(String)
    }

    @State private var phase: Phase = .waiting

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("steam.apiKey.fetch.title")
                    .font(.system(size: 17, weight: .semibold))
                Text("steam.apiKey.fetch.detail")
                    .kineticNote()
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
            Divider()
            SteamAPIKeyWebView(onKey: receive)
                .frame(minWidth: 760, idealWidth: 820, minHeight: 520, idealHeight: 600)
            Divider()
            HStack(spacing: 10) {
                switch phase {
                case .waiting:
                    ProgressView().controlSize(.small)
                    Text("steam.apiKey.fetch.waiting").foregroundStyle(.secondary)
                case .saved:
                    Label("steam.apiKey.fetch.saved", systemImage: "checkmark.circle.fill")
                case .failed(let reason):
                    Text(verbatim: reason).foregroundStyle(.red)
                }
                Spacer(minLength: 12)
                Button(LocalizedStringKey(phase == .saved ? "steam.apiKey.fetch.done" : "settings.steam.cancel"), action: dismiss)
                    .kineticGlassButton()
                    .keyboardShortcut(.cancelAction)
            }
            .padding(16)
        }
    }

    private func receive(_ key: String) {
        guard phase != .saved else { return }
        do {
            try store.saveAPIKey(key)
            phase = .saved
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { dismiss() }
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }
}

/// Steam 的密钥页面。网页数据只放在内存里（关闭后 Steam 网页登录即清除）；只在 Steam 自己的网站内浏览，
/// 其他链接用默认浏览器打开。注入的脚本只做两件事：填写空着的「域名」，读出页面上显示的密钥。
struct SteamAPIKeyWebView: NSViewRepresentable {
    let onKey: @MainActor (String) -> Void

    static let messageName = "kineticSteamAPIKey"
    /// Steam 只把域名当作说明，不检查；与 Steam 帮助中的示例相同。
    static let domain = "localhost"

    static let script = """
    (function () {
      if (location.hostname !== 'steamcommunity.com' || location.pathname.indexOf('/dev') !== 0) { return; }
      var sent = false;
      function check() {
        var root = document.getElementById('bodyContents_ex') || document.body;
        var text = root ? root.innerText : '';
        var match = text.match(/(?:Key|密钥|金鑰|キー)\\s*[:：]\\s*([0-9A-Fa-f]{32})\\b/) || text.match(/\\b([0-9A-F]{32})\\b/);
        if (match && !sent) {
          sent = true;
          window.webkit.messageHandlers.\(messageName).postMessage(match[1]);
          return;
        }
        var domain = document.querySelector('input#domain, input[name="domain"]');
        if (domain && !domain.value) {
          domain.value = '\(domain)';
          domain.dispatchEvent(new Event('input', { bubbles: true }));
          domain.dispatchEvent(new Event('change', { bubbles: true }));
        }
      }
      check();
      var pending = null;
      new MutationObserver(function () {
        if (pending) { return; }
        pending = setTimeout(function () { pending = null; check(); }, 300);
      }).observe(document.documentElement, { childList: true, subtree: true, characterData: true });
    })();
    """

    func makeCoordinator() -> Coordinator { Coordinator(onKey: onKey) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        // Steam 的网页按浏览器名称决定登录页的功能；与 Safari 相同的名称可以避免「浏览器不受支持」的提示。
        configuration.applicationNameForUserAgent = "Version/18.0 Safari/605.1.15"
        let controller = WKUserContentController()
        controller.add(WeakScriptMessageHandler(target: context.coordinator), name: Self.messageName)
        controller.addUserScript(WKUserScript(source: Self.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        configuration.userContentController = controller
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.load(URLRequest(url: SteamStoreBrowserView.apiKeyPage))
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.onKey = onKey
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.stopLoading()
        view.configuration.userContentController.removeScriptMessageHandler(forName: messageName)
    }

    /// 是否留在页面里浏览：Steam 自己的网站（登录、社区、帮助）。
    static func isSteamPage(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", let host = url.host?.lowercased() else { return url?.scheme == "about" }
        return ["steamcommunity.com", "steampowered.com"].contains { host == $0 || host.hasSuffix("." + $0) }
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
        var onKey: @MainActor (String) -> Void

        init(onKey: @escaping @MainActor (String) -> Void) { self.onKey = onKey }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == SteamAPIKeyWebView.messageName,
                  SteamAPIKeyWebView.isSteamPage(message.frameInfo.request.url),
                  let key = message.body as? String,
                  SteamStoreService.isValidKeyFormat(key) else { return }
            onKey(key.uppercased())
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            // 页面里的子框架（登录验证等）照常加载；主页面只在 Steam 的网站内跳转。
            guard action.targetFrame?.isMainFrame == true, !SteamAPIKeyWebView.isSteamPage(action.request.url) else {
                return .allow
            }
            if let url = action.request.url, url.scheme == "https" || url.scheme == "http" { NSWorkspace.shared.open(url) }
            return .cancel
        }

        /// 「在新窗口打开」的链接：Steam 的页面留在这里，其他用默认浏览器打开。
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url {
                if SteamAPIKeyWebView.isSteamPage(url) { webView.load(URLRequest(url: url)) } else { NSWorkspace.shared.open(url) }
            }
            return nil
        }
    }
}

/// WKUserContentController 会强引用消息处理者；经由它转交，避免网页视图与协调者互相持有。
@MainActor
private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: SteamAPIKeyWebView.Coordinator?
    init(target: SteamAPIKeyWebView.Coordinator) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}
