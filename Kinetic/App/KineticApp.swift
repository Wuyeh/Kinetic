import SwiftUI

@main
struct KineticApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("app.name", id: "main") {
            MainShellView(appDelegate: appDelegate)
                .toggleStyle(CapsuleToggleStyle())
                // 主窗口保留页面、选择与下载列表等状态：LibraryShellView 自己按语言重建内容。
                .followingAppLanguage(rebuilds: false)
        }
        .defaultSize(
            width: MainWindowDesignTokens.Window.defaultWidth,
            height: MainWindowDesignTokens.Window.defaultHeight
        )
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("检查更新…") { appDelegate.updates?.checkForUpdates() }
                    .disabled(appDelegate.updates?.isRunning != true)
            }
            CommandGroup(after: .help) {
                Button("onboarding.showAgain") { appDelegate.showWelcome() }
                    .disabled(appDelegate.onboardingCoordinator == nil)
            }
            CommandGroup(after: .importExport) {
                Button("浏览 Apple 航拍…") { appDelegate.showAppleAerials() }
                    .disabled(appDelegate.library == nil)
            }
        }

        Settings {
            KineticSettingsView(appDelegate: appDelegate)
                .followingAppLanguage()
        }

        MenuBarExtra {
            KineticMenuBarControllerView(appDelegate: appDelegate)
                .followingAppLanguage()
        } label: {
            KineticMenuBarStatusView(appDelegate: appDelegate)
        }
        .menuBarExtraStyle(.menu)
    }
}
