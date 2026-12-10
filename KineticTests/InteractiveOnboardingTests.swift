import AppKit
import Combine
import CoreLocation
import SwiftUI
import XCTest
@testable import Kinetic

@MainActor
final class InteractiveOnboardingTests: XCTestCase {
    private var suites: [String] = []
    private var roots: [URL] = []
    private var guides: [OnboardingCoordinator] = []
    private final class Renderer: WallpaperRenderer {
        let wallpaper: Wallpaper
        let displayView = NSView()
        var onFailure: (@MainActor (Error) -> Void)?
        let fails: Bool
        init(_ wallpaper: Wallpaper, fails: Bool) { self.wallpaper = wallpaper; self.fails = fails }
        func prepare() async throws { if fails { throw NSError(domain: "Onboarding.Test", code: 1) }; await Task.yield() }
        func play() {}
        func pause() {}
        func resume() {}
        func setMuted(_ muted: Bool) {}
        func dispose() {}
    }
    private final class Desktop: DesktopContentHost {
        func present(_ contentView: NSView) -> Bool { true }
        func stop() {}
    }
    private final class Probe: PermissionProbing {
        var locationStatus: CLAuthorizationStatus = .denied
        var locationServicesEnabled = true
        var screenCaptureGranted = false
        func automationStatus(_ source: MusicSource) async -> MusicAvailability { .notRunning }
    }
    private final class Login: LoginItemService {
        var status: LoginItemStatus = .disabled
        func register() throws { XCTFail("The guide must not enable login items") }
        func unregister() throws { XCTFail("The guide must not change login items") }
        func openSystemSettings() { XCTFail("The guide must not open unrelated system settings") }
    }
    private struct Env {
        let defaults: UserDefaults
        let library: WallpaperLibrary
        let importer: LocalImportService
        let runtime: WallpaperRuntimeManager
        let store: InteractiveOnboardingStore
        let navigation: MainWindowNavigation
        let catalog: AppleAerialCatalog
        let demos: [OnboardingDemo]
    }
    override func tearDown() async throws {
        for guide in guides { await guide.waitForDefaultContent() }
        guides = []
        for suite in suites { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        var pages = UserDefaults.standard.dictionary(forKey: MainWindowPageStore.storageKey) ?? [:]
        for root in roots {
            pages.removeValue(forKey: root.appendingPathComponent("Library").standardizedFileURL.path)
            try? FileManager.default.removeItem(at: root)
        }
        UserDefaults.standard.set(pages, forKey: MainWindowPageStore.storageKey)
        suites = []; roots = []
    }
    private func env(aerial: Bool = false, fails: Bool = false) throws -> Env {
        let suite = "KineticTests.InteractiveOnboarding.\(UUID().uuidString)"; suites.append(suite)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = TestWorkspaceDirectory.make(".build/InteractiveOnboarding/TestData")
        roots.append(root)
        let storage = LibraryStorageLocation(rootURL: root.appendingPathComponent("Library"))
        let library = WallpaperLibrary(storage: storage)
        let video = try XCTUnwrap(Bundle.main.url(forResource: "loop", withExtension: "mp4", subdirectory: "Fixtures"))
        let folder = root.appendingPathComponent("Aerial")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if aerial { try FileManager.default.copyItem(at: video, to: folder.appendingPathComponent("F1C0A000-0000-0000-0000-000000000001.mov")) }
        let catalog = AppleAerialCatalog(storage: storage, defaultFolders: [folder])
        return Env(defaults: defaults, library: library, importer: LocalImportService(library: library),
            runtime: WallpaperRuntimeManager(desktop: Desktop()) { Renderer($0, fails: fails) },
            store: InteractiveOnboardingStore(defaults: defaults, library: storage), navigation: MainWindowNavigation(),
            catalog: catalog, demos: [.init(id: "loop", name: "轻量演示", videoURL: video, posterURL: nil)])
    }
    private func guide(_ e: Env, permissions: PermissionCenter? = nil, demos: [OnboardingDemo]? = nil,
                       steam: SteamAcquisitionService? = nil, workshop: SteamStoreService? = nil) -> OnboardingCoordinator {
        let coordinator = OnboardingCoordinator(store: e.store, library: e.library, importer: e.importer, runtime: e.runtime,
            navigation: e.navigation, permissions: permissions, steam: steam, workshop: workshop,
            catalog: e.catalog, demos: demos ?? e.demos)
        guides.append(coordinator)
        return coordinator
    }
    private func until(_ condition: () -> Bool, timeout: Double = 8) async {
        let end = Date().addingTimeInterval(timeout)
        while !condition() && Date() < end { try? await Task.sleep(nanoseconds: 10_000_000) }
    }
    private func fallback(_ c: OnboardingCoordinator) async {
        c.go(to: .aerial); await until { !c.isWorking }
        c.deferStep(); await until { c.step == .local || !c.isWorking }
    }

    func testFirstLaunchAndSkipAreRememberedWithoutReplaying() throws {
        let e = try env(); let c = guide(e)
        XCTAssertTrue(c.isPresented); XCTAssertEqual(c.step, .welcome); XCTAssertFalse(e.store.isCompleted)
        c.finish()
        XCTAssertTrue(e.store.isCompleted); XCTAssertNil(e.store.resumedStep)
        XCTAssertFalse(guide(e).isPresented)
    }
    func testFirstSkipSeedsOneRealLightweightWallpaperWithoutApplyingIt() async throws {
        let e = try env(); let c = guide(e)
        c.finish(); XCTAssertFalse(c.isPresented); XCTAssertTrue(e.store.isCompleted)
        await c.waitForDefaultContent()
        XCTAssertEqual(e.library.wallpapers.count, 1)
        XCTAssertEqual(e.library.wallpapers.first?.acquisitionOrigin, .bundledDemo)
        XCTAssertNil(e.runtime.state.activeWallpaperID)
        c.replay(); c.finish(); await c.waitForDefaultContent()
        XCTAssertEqual(e.library.wallpapers.count, 1)
    }
    func testReplayFromAnUnfinishedSessionStillSuppressesFutureAutomaticTours() throws {
        let e = try env(); let c = guide(e)
        c.go(to: .permissionIntro); XCTAssertFalse(e.store.isCompleted)
        c.replay(); XCTAssertTrue(e.store.isCompleted); XCTAssertTrue(c.isManualReplay)
        XCTAssertFalse(guide(e).isPresented)
        c.finish()
    }
    func testLegacyCompletionIsKeptAcrossUpgrade() throws {
        let e = try env()
        OnboardingStore(defaults: e.defaults, library: e.library.storage).markCompleted()
        let c = guide(e)
        XCTAssertFalse(c.isPresented); XCTAssertTrue(e.store.isCompleted)
    }
    func testMigrationKeepsExistingInstallOutOfFullTour() throws {
        let e = try env()
        e.store.migrateLegacyInstall(hasExistingContent: false, hasVisitedMainWindow: true)
        XCTAssertTrue(e.store.isCompleted); XCTAssertFalse(guide(e).isPresented)
    }
    func testNewProgressWinsOverDemoContentDuringMigration() async throws {
        let e = try env(); let c = guide(e)
        await fallback(c)
        XCTAssertEqual(c.step, .local); XCTAssertEqual(e.library.wallpapers.count, 1)
        e.store.migrateLegacyInstall(hasExistingContent: true, hasVisitedMainWindow: true)
        XCTAssertFalse(e.store.isCompleted)
        let resumed = guide(e)
        XCTAssertTrue(resumed.isPresented); XCTAssertTrue(resumed.resumedFromPreviousSession)
        XCTAssertEqual(resumed.step, .local); XCTAssertEqual(resumed.demoWallpaperID, c.demoWallpaperID)
        c.finish(); resumed.finish()
    }
    func testManualReplayDoesNotResetCompletion() throws {
        let e = try env(); let c = guide(e); c.finish(); c.replay()
        XCTAssertTrue(c.isPresented); XCTAssertTrue(c.isManualReplay); XCTAssertTrue(e.store.isCompleted)
        c.next(); XCTAssertEqual(c.step, .assets); XCTAssertNil(e.store.resumedStep)
        XCTAssertFalse(guide(e).isPresented, "Quitting Replay cannot cause an automatic tour next launch")
        c.finish()
    }
    func testInterruptedDisplayTourResumesAtDisplaySelectionWithoutTransientState() throws {
        let e = try env(); let c = guide(e)
        c.go(to: .displayConsole); c.choosingDisplay(true)
        let resumed = guide(e)
        XCTAssertEqual(resumed.step, .displays); XCTAssertNil(resumed.displayID)
        XCTAssertFalse(resumed.isChoosingDisplay); XCTAssertFalse(resumed.isShowingListModal)
        c.finish(); resumed.finish()
    }
    func testDeletedDemoResumesAtPreparation() throws {
        let e = try env(); e.store.save(step: .applyDemo, demoID: UUID())
        let c = guide(e)
        XCTAssertEqual(c.step, .aerial); c.finish()
    }
    func testOnlyRealImplementedPermissionsAppear() throws {
        let e = try env(); let noPermissions = guide(e)
        XCTAssertFalse(noPermissions.steps.contains(where: \.isPermission))
        let withPermissions = guide(e, permissions: PermissionCenter(probe: Probe()))
        XCTAssertEqual(withPermissions.steps.filter(\.isPermission), [.weatherPermission, .musicPermission, .spotifyPermission, .audioPermission])
        noPermissions.finish(); withPermissions.finish()
    }
    func testDeniedAndUnavailablePermissionsCanBeDeferred() async throws {
        let e = try env(); let center = PermissionCenter(probe: Probe()); let c = guide(e, permissions: center)
        c.go(to: .weatherPermission); await center.refresh()
        XCTAssertEqual(c.permissionState, .denied)
        c.deferStep(); XCTAssertEqual(c.step, .musicPermission)
        await center.refresh()
        if case .unavailable = c.permissionState {} else { XCTFail("Read real unavailable player state") }
        c.deferStep(); XCTAssertEqual(c.step, .spotifyPermission)
        c.finish()
    }
    func testExistingAppleAerialIsImportedNormallyAndNotApplied() async throws {
        let e = try env(aerial: true); let c = guide(e)
        c.go(to: .aerial); await until { c.step == .local || !c.isWorking }
        XCTAssertEqual(c.step, .local); XCTAssertNil(c.error)
        let wallpaper = try XCTUnwrap(c.demoWallpaper)
        XCTAssertEqual(wallpaper.acquisitionOrigin, .appleAerial)
        XCTAssertTrue(wallpaper.resourceURL.path.hasPrefix(e.library.storage.wallpapersDirectoryURL.path))
        XCTAssertNotNil(wallpaper.thumbnailURL)
        XCTAssertNil(e.runtime.state.activeWallpaperID)
        c.finish(); c.replay(); c.go(to: .aerial)
        await until { c.step == .local || !c.isWorking }
        XCTAssertEqual(e.library.wallpapers.count, 1); XCTAssertEqual(c.demoWallpaperID, wallpaper.id)
        c.finish()
    }
    func testOfflineFallbackPersistsAndReplayDoesNotDuplicateIt() async throws {
        let e = try env(); let c = guide(e)
        await fallback(c)
        let wallpaper = try XCTUnwrap(c.demoWallpaper)
        XCTAssertEqual(wallpaper.acquisitionOrigin, .bundledDemo)
        XCTAssertNil(e.runtime.state.activeWallpaperID)
        c.finish(); c.replay(); await fallback(c)
        XCTAssertEqual(e.library.wallpapers.count, 1); XCTAssertEqual(c.demoWallpaperID, wallpaper.id)
        c.finish()
    }
    func testSkipDuringImportAndImmediateReplayCannotDuplicateDemo() async throws {
        let e = try env(); let c = guide(e)
        c.go(to: .aerial); await until { !c.isWorking }
        c.prepareFallback(); c.finish(); c.replay(); c.go(to: .aerial)
        await until { !c.isWorking }; c.prepareFallback()
        await until { c.step == .local || !c.isWorking }
        XCTAssertEqual(c.step, .local); XCTAssertEqual(e.library.wallpapers.count, 1)
        XCTAssertNil(e.runtime.state.activeWallpaperID)
        c.finish()
    }
    func testMissingDemosNeverTrapTheApplication() async throws {
        let e = try env(); let c = guide(e, demos: [])
        await fallback(c)
        XCTAssertEqual(c.step, .aerial); XCTAssertNotNil(c.error)
        c.continueWithoutDemo(); XCTAssertEqual(c.step, .displays)
        c.finish(); XCTAssertFalse(c.isPresented)
    }
    func testActualApplyIsObservedOnlyOnChosenDisplayAndAfterReady() async throws {
        let e = try env(); e.runtime.addDisplay(DisplayID("second"), name: "Second", host: Desktop())
        let c = guide(e); await fallback(c)
        let wallpaper = try XCTUnwrap(c.demoWallpaper)
        c.clickedSection(.local); XCTAssertEqual(c.step, .demoCard)
        c.selectedCard(wallpaper); XCTAssertEqual(c.step, .applyDemo)
        c.choosingDisplay(true); XCTAssertEqual(c.spotlightTarget, .transient)
        c.willApply(wallpaper, to: DisplayID("second"))
        XCTAssertEqual(c.step, .applyDemo, "An intent is not playback success")
        e.runtime.apply(wallpaper, to: DisplayID("second"))
        await until { c.step == .applied }
        XCTAssertEqual(e.runtime.summary.displays(showing: wallpaper.id), [DisplayID("second")])
        XCTAssertNil(e.runtime.state(of: .main)?.activeWallpaperID)
        XCTAssertFalse(c.isChoosingDisplay)
        try await Task.sleep(nanoseconds: 800_000_000)
        XCTAssertEqual(c.step, .applied, "Success stays visible until an explicit confirmation")
        XCTAssertTrue(c.canContinue)
        c.next(); XCTAssertEqual(c.step, .displays)
        c.openedDisplay(DisplayID("second")); XCTAssertEqual(c.step, .displayPreview)
        XCTAssertEqual(c.displayID, DisplayID("second")); XCTAssertEqual(e.navigation.requestedDisplay, DisplayID("second"))
        c.finish()
    }
    func testApplyFailureKeepsGuideRetryableAndDoesNotClaimSuccess() async throws {
        let e = try env(fails: true); let c = guide(e); await fallback(c)
        let wallpaper = try XCTUnwrap(c.demoWallpaper)
        c.go(to: .applyDemo); c.willApply(wallpaper, to: .main); e.runtime.apply(wallpaper, to: .main)
        await until { c.error != nil }
        XCTAssertEqual(c.step, .applyDemo); XCTAssertNotNil(c.error)
        XCTAssertNil(e.runtime.state.activeWallpaperID)
        c.deferStep(); XCTAssertEqual(c.step, .displays); c.finish()
    }
    func testWrongCardOrOtherDisplayCannotCompleteTheApplyStep() async throws {
        let e = try env(); e.runtime.addDisplay(DisplayID("second"), host: Desktop())
        let c = guide(e); await fallback(c); let wallpaper = try XCTUnwrap(c.demoWallpaper)
        c.go(to: .applyDemo); c.willApply(wallpaper, to: DisplayID("second"))
        e.runtime.apply(wallpaper, to: .main)
        await until { e.runtime.state.activeWallpaperID == wallpaper.id }
        XCTAssertEqual(c.step, .applyDemo)
        c.finish()
    }
    func testContextMenuCompletionComesFromTheNativeMenuDelegate() async throws {
        let e = try env(); let c = guide(e); await fallback(c)
        c.go(to: .contextMenu); XCTAssertFalse(c.canContinue)
        let menu = NSMenu(); c.observeMenu(menu, wallpaper: try XCTUnwrap(c.demoWallpaper))
        XCTAssertTrue(menu.delegate === c)
        c.menuWillOpen(menu); XCTAssertFalse(c.canContinue)
        XCTAssertEqual(c.step, .contextMenu, "The menu remains open long enough to inspect")
        c.menuDidClose(menu)
        XCTAssertEqual(c.step, .workshop); XCTAssertFalse(c.hasOpenedContextMenu); XCTAssertFalse(c.isMenuTracking)
        c.finish()
    }
    func testNativeMenuTrackingKeepsItsOriginalSpotlightUntilItCloses() async throws {
        let e = try env(); let c = guide(e); await fallback(c); c.go(to: .contextMenu)
        let original = CGRect(x: 240, y: 130, width: 180, height: 220)
        let refreshed = original.offsetBy(dx: 5, dy: -20)
        c.recordTargetFrames([.demoCard: original])
        let menu = NSMenu(); let wallpaper = try XCTUnwrap(c.demoWallpaper)
        c.observeMenu(menu, wallpaper: wallpaper); c.menuWillOpen(menu)
        c.recordTargetFrames([.demoCard: refreshed])
        XCTAssertEqual(c.menuSpotlightFrame, original, "Native menu tracking must not move the opening spotlight")
        c.menuDidClose(menu); XCTAssertNil(c.menuSpotlightFrame)
        c.go(to: .contextMenu)
        c.observeMenu(menu, wallpaper: wallpaper)
        XCTAssertEqual(c.menuSpotlightFrame, refreshed, "The next menu uses the current live frame")
        c.finish(); XCTAssertNil(c.menuSpotlightFrame)
    }
    func testAllowedRegionsAreSelectiveAndAllRecoverAfterSkip() throws {
        let e = try env(); let c = guide(e)
        c.go(to: .local)
        XCTAssertFalse(c.blocks(.local)); XCTAssertTrue(c.blocks(.workshop)); XCTAssertTrue(c.blocks(.toolbar))
        c.go(to: .toolbar)
        XCTAssertFalse(c.blocks(.playback)); XCTAssertFalse(c.blocks(.audio)); XCTAssertFalse(c.blocks(.otherToolbar))
        c.go(to: .playback)
        XCTAssertFalse(c.blocks(.toolbar)); XCTAssertFalse(c.blocks(.playback)); XCTAssertTrue(c.blocks(.audio))
        c.go(to: .displayApply)
        XCTAssertFalse(c.blocks(.displayConsole)); XCTAssertFalse(c.blocks(.displayApply)); XCTAssertTrue(c.blocks(.consoleFields))
        c.go(to: .multiSelection)
        XCTAssertFalse(c.blocks(.grid)); XCTAssertFalse(c.blocks(.otherCard)); XCTAssertFalse(c.blocks(.demoCard)); XCTAssertTrue(c.blocks(.toolbar))
        c.finish()
        for target in [OnboardingTarget.local, .workshop, .toolbar, .audio, .otherCard, .consoleFields] { XCTAssertFalse(c.blocks(target)) }
    }
    func testEventGateRejectsDimmedRegions() {
        let regions = [CGRect(x: 20, y: 30, width: 100, height: 40), CGRect(x: 300, y: 400, width: 64, height: 30)]
        XCTAssertTrue(OnboardingInteractionGate.GateView.allowed(CGPoint(x: 30, y: 40), regions: regions))
        XCTAssertTrue(OnboardingInteractionGate.GateView.allowed(CGPoint(x: 330, y: 410), regions: regions))
        XCTAssertFalse(OnboardingInteractionGate.GateView.allowed(CGPoint(x: 200, y: 300), regions: regions))
        XCTAssertFalse(OnboardingInteractionGate.GateView.allowed(.zero, regions: []))
    }
    func testGuideAvoidsTargetAndSkipAtSeveralWindowSizes() {
        for size in [CGSize(width: 980, height: 660), CGSize(width: 1100, height: 720), CGSize(width: 1600, height: 1000)] {
            let toolbar = CGRect(x: 240, y: size.height - 85, width: 700, height: 56)
            let skip = OnboardingOverlayLayout.skipFrame(toolbar: toolbar, in: size)
            XCTAssertEqual(skip.midX, toolbar.midX)
            XCTAssertLessThan(skip.maxY, toolbar.minY)
            for target in [CGRect(x: 15, y: 180, width: 190, height: 40), CGRect(x: size.width - 270, y: 200, width: 240, height: 250), toolbar] {
                let frame = OnboardingOverlayLayout.guideFrame(target: target, desired: CGSize(width: 340, height: 200), skip: skip, in: size)
                XCTAssertTrue(CGRect(origin: .zero, size: size).contains(frame))
                XCTAssertFalse(frame.intersects(target)); XCTAssertFalse(frame.intersects(skip))
                XCTAssertFalse(frame.intersects(OnboardingOverlayLayout.windowControls), "Never over the traffic lights")
            }
        }
    }
    func testCentralGuidesShareSkipCenterLineAndWindowVerticalCenter() {
        for size in [CGSize(width: 980, height: 660), CGSize(width: 1100, height: 720), CGSize(width: 1600, height: 1000)] {
            for sidebar in [MainWindowDesignTokens.Sidebar.minimumWidth, MainWindowDesignTokens.Sidebar.defaultWidth, MainWindowDesignTokens.Sidebar.maximumWidth] {
                let content = CGRect(x: sidebar, y: 0, width: size.width - sidebar, height: size.height)
                let toolbar = CGRect(x: content.midX - 350, y: size.height - 85, width: 700, height: 56)
                let skip = OnboardingOverlayLayout.skipFrame(toolbar: toolbar, in: size)
                for height in [CGFloat(150), 280, 400] {
                    let frame = OnboardingOverlayLayout.guideFrame(target: nil, desired: CGSize(width: 520, height: height), skip: skip, in: size)
                    XCTAssertEqual(frame.midX, skip.midX, accuracy: 0.01, "Wu: the central guide is centred on the Skip button")
                    XCTAssertEqual(frame.midY, size.height / 2, accuracy: 0.01)
                    XCTAssertFalse(frame.intersects(skip))
                }
                let target = CGRect(x: 15, y: 180, width: 190, height: 40)
                let before = OnboardingOverlayLayout.guideFrame(target: target, desired: CGSize(width: 340, height: 200), skip: skip, in: size)
                let after = OnboardingOverlayLayout.guideFrame(target: target, desired: CGSize(width: 340, height: 200), skip: skip, in: size)
                XCTAssertEqual(after, before, "Only central guides may change position")
            }
        }
    }
    func testEverySidebarHighlightStaysInsideItsSidebarIncludingHaloPadding() {
        for width in [CGFloat(172), MainWindowDesignTokens.Sidebar.minimumWidth, MainWindowDesignTokens.Sidebar.defaultWidth, MainWindowDesignTokens.Sidebar.maximumWidth] {
            let sidebar = CGRect(x: 0, y: 50, width: width, height: 700)
            for target in [OnboardingTarget.local, .workshop, .displays, .lists, .settingsGear, .settingsSection(.weather)] {
                let frame = OnboardingOverlayLayout.spotlightFrame(target: target,
                    liveFrame: CGRect(x: 0, y: 200, width: width, height: 40), sidebar: sidebar,
                    in: CGSize(width: 1100, height: 770))
                let visibleHole = frame.insetBy(dx: -4, dy: -4)
                XCTAssertGreaterThan(visibleHole.minX, sidebar.minX)
                XCTAssertLessThan(visibleHole.maxX, sidebar.maxX)
            }
        }
    }
    func testOptionalStepsAndFinishNeverAlterPlayback() async throws {
        let e = try env(); let c = guide(e)
        let state = e.runtime.summary
        for step in [InteractiveOnboardingStep.assets, .steam, .workshopDownload] { c.go(to: step); c.deferStep() }
        c.go(to: .advanced); c.skipAdvanced(); XCTAssertEqual(c.step, .completed); c.next()
        XCTAssertEqual(e.runtime.summary, state); XCTAssertTrue(e.store.isCompleted)
        await c.waitForDefaultContent()
        XCTAssertEqual(e.library.wallpapers.count, 1)
        XCTAssertEqual(e.runtime.summary, state, "Adding default content never applies it")
    }
    func testOptionalAdvancedTourVisitsRealEntriesWithoutEnablingFeatures() throws {
        let e = try env(); let c = guide(e); let settings = SettingsStore(defaults: e.defaults)
        let before = settings.state; let runtime = e.runtime.summary
        c.go(to: .advanced); c.next(); XCTAssertEqual(c.step, .advancedDisplay); XCTAssertFalse(c.canContinue)
        c.openedDisplay(.main); XCTAssertEqual(c.step, .advancedDynamic)
        XCTAssertFalse(c.blocks(.consoleFields)); XCTAssertFalse(c.blocks(.displayConsole))
        c.next(); XCTAssertEqual(c.step, .advancedOverlays); XCTAssertFalse(c.canContinue)
        c.advancedFeatureVisibilityChanged(.displaySelector, isPresented: true); XCTAssertFalse(c.canContinue)
        c.advancedFeatureVisibilityChanged(.displayOverlays, isPresented: true); XCTAssertFalse(c.canContinue)
        XCTAssertEqual(c.step, .advancedOverlays)
        c.advancedFeatureVisibilityChanged(.displayOverlays, isPresented: false)
        XCTAssertEqual(c.step, .advancedAutomation); XCTAssertFalse(c.blocks(.displayAutomation))
        c.next(); XCTAssertEqual(c.step, .advancedBookmarks); XCTAssertFalse(c.canContinue)
        c.advancedFeatureVisibilityChanged(.displaySelector, isPresented: true); XCTAssertFalse(c.canContinue)
        c.advancedFeatureVisibilityChanged(.displaySelector, isPresented: false)
        XCTAssertEqual(c.step, .advancedSettings); XCTAssertEqual(c.surface, .main)
        c.settingsOpened(); XCTAssertEqual(c.step, .advancedPlayback); XCTAssertEqual(c.surface, .settings)
        for section in [SettingsSection.playback, .web, .weather, .music, .performance, .shortcuts, .general] {
            XCTAssertFalse(c.canContinue)
            XCTAssertFalse(c.blocks(.settingsSection(section))); XCTAssertTrue(c.blocks(.otherSettings))
            c.visitedSettings(.about); XCTAssertFalse(c.canContinue)
            let beforeStep = c.step
            c.visitedSettings(section)
            XCTAssertNotEqual(c.step, beforeStep, "Entering the actual page advances without a second confirmation")
        }
        XCTAssertEqual(c.step, .completed); XCTAssertEqual(c.surface, .main)
        XCTAssertEqual(settings.state, before); XCTAssertEqual(e.runtime.summary, runtime)
        c.finish()
    }
    func testToolbarSelectionAndListActionsAdvanceWithoutContinueOrDoubleAdvancing() throws {
        let e = try env(); let c = guide(e)
        c.go(to: .playback); XCTAssertFalse(c.canContinue)
        c.performedToolbarControl(.audio); XCTAssertEqual(c.step, .playback)
        c.performedToolbarControl(.playback); XCTAssertEqual(c.step, .audio); XCTAssertFalse(c.canContinue)
        c.performedToolbarControl(.audio); XCTAssertEqual(c.step, .toolbarDisplay)
        c.toolbarDisplayVisibilityChanged(false); XCTAssertEqual(c.step, .toolbarDisplay)
        c.toolbarDisplayVisibilityChanged(true); XCTAssertEqual(c.step, .toolbarDisplay)
        c.toolbarDisplayVisibilityChanged(false); XCTAssertEqual(c.step, .contextMenu)
        c.toolbarDisplayVisibilityChanged(false); XCTAssertEqual(c.step, .contextMenu)
        c.go(to: .multiSelection)
        c.changedSelection(count: 1); XCTAssertEqual(c.step, .multiSelection)
        c.changedSelection(count: 2); XCTAssertEqual(c.step, .lists); XCTAssertFalse(c.canContinue)
        c.showingListModal(false); XCTAssertEqual(c.step, .lists)
        c.showingListModal(true); XCTAssertTrue(c.isShowingListModal); XCTAssertFalse(c.canContinue)
        XCTAssertFalse(c.blocks(.transient))
        c.showingListModal(false); XCTAssertEqual(c.step, .advanced)
        c.showingListModal(false); XCTAssertEqual(c.step, .advanced)
        c.finish(); c.performedToolbarControl(.playback); XCTAssertFalse(c.isPresented)
    }
    func testPermissionGrantAfterAnExplicitRequestAdvancesButAReadOnlyGrantDoesNot() async throws {
        let e = try env(); let probe = Probe(); var requests = 0
        let center = PermissionCenter(probe: probe, defaults: e.defaults, requestCapture: {
            requests += 1; probe.screenCaptureGranted = true; return true
        })
        await center.refresh(); let c = guide(e, permissions: center)
        c.go(to: .audioPermission); XCTAssertFalse(c.canContinue)
        c.allowPermission(); await until { c.step == .steam }
        XCTAssertEqual(requests, 1); XCTAssertEqual(c.step, .steam)
        c.go(to: .audioPermission); await center.refresh()
        XCTAssertEqual(c.step, .audioPermission, "Already allowed is informational, not a new request")
        XCTAssertTrue(c.canContinue); XCTAssertEqual(center.screenCapture.label, "已允许")
        c.go(to: .weatherPermission); c.deferStep(); let expected = c.step
        probe.locationStatus = .authorizedAlways; await center.refresh()
        XCTAssertEqual(c.step, expected, "A late grant from a deferred step cannot skip the next one")
        c.finish()
    }
    func testWorkshopInteractionOnlyAdvancesAfterARealAvailableLibraryResult() async throws {
        let e = try env(); let c = guide(e); await fallback(c)
        c.go(to: .workshopDownload); XCTAssertFalse(c.canContinue)
        let token = try XCTUnwrap(c.workshopDownloadToken())
        c.completedWorkshopDownload("123456789", token: token); XCTAssertEqual(c.step, .workshopDownload)
        let original = try XCTUnwrap(c.demoWallpaper)
        let downloaded = Wallpaper(id: original.id, name: original.name, type: original.type,
            acquisitionOrigin: .steamWorkshop, resourceURL: original.resourceURL,
            steamMetadata: SteamMetadata(workshopID: "123456789"))
        try e.library.update(downloaded)
        let before = e.runtime.summary
        c.completedWorkshopDownload("123456789", token: token); XCTAssertEqual(c.step, .multiSelection)
        XCTAssertEqual(e.runtime.summary, before, "Observing a download never applies it")
        c.completedWorkshopDownload("123456789", token: token); XCTAssertEqual(c.step, .multiSelection)
        c.replay(); c.go(to: .workshopDownload)
        c.completedWorkshopDownload("123456789", token: token)
        XCTAssertEqual(c.step, .workshopDownload, "An old download cannot complete a replayed step")
        c.completedWorkshopDownload("123456789", token: try XCTUnwrap(c.workshopDownloadToken()))
        XCTAssertEqual(c.step, .multiSelection)
        c.finish()
    }
    func testExistingSteamConnectionIsInformationalButSuccessfulNewSignInAdvances() async throws {
        let existing = try env()
        existing.defaults.set("onboarding_test_user", forKey: SteamAcquisitionService.usernameKey)
        let saved = SteamAcquisitionService(installation: SteamDownloaderInstallation(rootURL: existing.library.storage.rootURL.appendingPathComponent("DepotDownloader")),
            library: existing.library, defaults: existing.defaults)
        let old = guide(existing, steam: saved); old.go(to: .steam)
        XCTAssertEqual(old.title, "Steam连接"); XCTAssertTrue(old.canContinue)
        await Task.yield(); XCTAssertEqual(old.step, .steam); old.finish()
        let fresh = try env(); let fake = FakeSteamDownloader()
        fake.configure = { process in
            process.script = { $0.emit("Enter account password for \"onboarding_test_user\": ") }
            process.onWrite = { process, _ in process.emit("\nGot 1 licenses for account!\n") }
        }
        let installation = makeInstalledSteamDownloader(at: fresh.library.storage.rootURL.appendingPathComponent("DepotDownloader"))
        let service = SteamAcquisitionService(installation: installation, library: fresh.library,
            defaults: fresh.defaults, makeProcess: fake.factory)
        let workshop = SteamStoreService(keyStore: MemorySteamAPIKeyStore(), cacheDirectory: nil,
            fetch: { _ in throw URLError(.notConnectedToInternet) })
        // 用户要求（2026-12-09）：没登录时直接显示登录，不用先点「绑定 Steam」。
        let c = guide(fresh, steam: service, workshop: workshop); c.go(to: .steam)
        XCTAssertTrue(c.showsSteamBinding)
        XCTAssertFalse(c.canContinue)
        await service.signIn(username: "onboarding_test_user", password: "test_only_not_a_real_secret")
        // 用户决定（2026-12-10）：没有 API Key 时登录后停在这一步，换成 API Key 部分；保存后才进入下一步。
        await until { service.isSignedIn }
        await Task.yield(); await Task.yield()
        XCTAssertEqual(c.step, .steam); XCTAssertTrue(c.showsSteamAPIKey); XCTAssertFalse(c.canContinue)
        try workshop.saveAPIKey("0123456789ABCDEF0123456789ABCDEF")
        await until { c.step == .aerial }
        XCTAssertTrue(service.isSignedIn); XCTAssertEqual(c.step, .aerial)
        c.finish()
    }
    /// 用户决定（2026-12-10）：引导里的 Steam 分两段——先登录，再获取 API Key。
    func testSteamSignInShowsTheAPIKeyPartOnlyWithoutAKey() async throws {
        func signIn(key: String?) async throws -> (OnboardingCoordinator, SteamAcquisitionService, SteamStoreService) {
            let e = try env(); let fake = FakeSteamDownloader()
            fake.configure = { process in
                process.script = { $0.emit("Enter account password for \"onboarding_test_user\": ") }
                process.onWrite = { process, _ in process.emit("\nGot 1 licenses for account!\n") }
            }
            let installation = makeInstalledSteamDownloader(at: e.library.storage.rootURL.appendingPathComponent("DepotDownloader"))
            let steam = SteamAcquisitionService(installation: installation, library: e.library, defaults: e.defaults, makeProcess: fake.factory)
            let workshop = SteamStoreService(keyStore: MemorySteamAPIKeyStore(key), cacheDirectory: nil,
                                             fetch: { _ in throw URLError(.notConnectedToInternet) })
            let c = guide(e, steam: steam, workshop: workshop); c.go(to: .steam)
            XCTAssertTrue(c.showsSteamBinding); XCTAssertFalse(c.showsSteamAPIKey, "Sign-in comes first")
            await steam.signIn(username: "onboarding_test_user", password: "test_only_not_a_real_secret")
            await until { steam.isSignedIn }
            await Task.yield(); await Task.yield()
            return (c, steam, workshop)
        }
        // Signed in, no key: the same step shows the key part. A blank click does not move on; Later still does.
        let (waiting, _, workshop) = try await signIn(key: nil)
        XCTAssertEqual(waiting.step, .steam); XCTAssertTrue(waiting.showsSteamAPIKey)
        XCTAssertFalse(waiting.canContinue); XCTAssertTrue(waiting.step.mayDefer)
        XCTAssertNil(waiting.blankClicked(hole: .zero)); XCTAssertEqual(waiting.step, .steam)
        XCTAssertThrowsError(try workshop.saveAPIKey("not a key")); await Task.yield()
        XCTAssertEqual(waiting.step, .steam, "An invalid key keeps the step")
        try workshop.saveAPIKey("0123456789ABCDEF0123456789ABCDEF")
        await until { waiting.step != .steam }
        XCTAssertEqual(waiting.step, .aerial, "Saving the key moves on")
        waiting.finish()
        // Later on the key part skips Steam like before.
        let (deferred, _, _) = try await signIn(key: nil)
        XCTAssertTrue(deferred.showsSteamAPIKey); deferred.deferStep()
        XCTAssertEqual(deferred.step, .aerial); XCTAssertFalse(deferred.showsSteamAPIKey)
        deferred.finish()
        // Signed in with a key already saved: straight to the next step, as before.
        let (keyed, _, _) = try await signIn(key: "0123456789ABCDEF0123456789ABCDEF")
        await until { keyed.step != .steam }
        XCTAssertEqual(keyed.step, .aerial); XCTAssertFalse(keyed.showsSteamAPIKey)
        keyed.finish()
    }
    func testCancellingANativeMenuDoesNotAdvanceAnEndingOrReplayedTour() async throws {
        let e = try env(); let c = guide(e); await fallback(c); c.go(to: .contextMenu)
        let menu = NSMenu(); c.observeMenu(menu, wallpaper: try XCTUnwrap(c.demoWallpaper)); c.menuWillOpen(menu)
        c.replay(); c.menuDidClose(menu)
        XCTAssertEqual(c.step, .welcome)
        c.finish(); c.menuDidClose(menu); XCTAssertFalse(c.isPresented)
    }
    func testClosingOrInterruptingAdvancedSettingsReturnsToItsRealEntry() throws {
        let e = try env(); e.store.save(step: .advancedMusic, demoID: nil)
        let c = guide(e); XCTAssertEqual(c.step, .advancedSettings)
        c.settingsOpened(); XCTAssertEqual(c.surface, .settings)
        c.settingsClosed(); XCTAssertEqual(c.step, .advancedSettings); XCTAssertEqual(c.surface, .main)
        c.settingsOpened(); c.skipAdvanced(); XCTAssertEqual(c.step, .completed)
        XCTAssertTrue(c.isPresented, "Skipping only More Features still shows the final page")
        c.finish()
    }
    func testActualSettingsGuideAnchorsBelongToTheSettingsSurface() throws {
        let e = try env(); let c = guide(e); let settings = SettingsStore(defaults: e.defaults)
        let login = LoginItemController(service: Login(), settings: settings)
        c.go(to: .advancedPlayback)
        let view = InteractiveOnboardingHost(coordinator: c, surface: .settings) {
            SettingsContentView(settings: settings, runtime: e.runtime, loginItems: login,
                steam: nil, store: nil, library: e.library, monitor: nil)
        }
        try R4SnapshotTests.render(view, size: CGSize(width: 800, height: 570), name: "interactive-more-settings")
        for section in [SettingsSection.playback, .web, .weather, .music, .performance, .shortcuts, .general] {
            let frame = try XCTUnwrap(c.recordedTargetFrames[.settingsSection(section)])
            XCTAssertLessThan(frame.maxX, 173); XCTAssertGreaterThan(frame.height, 20)
        }
        XCTAssertNil(c.recordedTargetFrames[.demoCard]); XCTAssertNil(c.recordedTargetFrames[.toolbar])
        c.finish()
    }
    func testAssetChecksUseExistingResourcesAndNeverStartADownload() async throws {
        let e = try env()
        let folder = e.library.storage.rootURL.appendingPathComponent("ExistingEngine/assets")
        for name in ["shaders", "materials"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let sentinel = folder.appendingPathComponent("shaders/sentinel")
        try Data("existing resource".utf8).write(to: sentinel)
        let bookmarks = EngineAssetsBookmarks(make: { Data($0.path.utf8) }, resolve: { (URL(fileURLWithPath: String(decoding: $0, as: UTF8.self)), false) })
        let engine = EngineAssetsStore(defaults: e.defaults, managedInstallURL: e.library.storage.rootURL.appendingPathComponent("ManagedEngine"), bookmarks: bookmarks)
        try engine.link(folder: folder)
        let inspector = AssetPreparationService(engineAssets: engine)
        await inspector.inspect()
        XCTAssertEqual(inspector.checks.count, 4); XCTAssertEqual(Set(inspector.checks.map(\.id)).count, 4)
        XCTAssertTrue(inspector.allReady); XCTAssertEqual(engine.downloadPhase, .idle)
        await inspector.inspect()
        XCTAssertTrue(inspector.allReady); XCTAssertEqual(inspector.progress, 1)
        XCTAssertEqual(try Data(contentsOf: sentinel), Data("existing resource".utf8))
    }
    func testMissingOptionalAssetsAndConcurrentInspectionRemainBounded() async throws {
        let inspector = AssetPreparationService(engineAssets: nil)
        async let first: Void = inspector.inspect()
        async let second: Void = inspector.inspect()
        _ = await (first, second)
        XCTAssertEqual(inspector.checks.count, 4); XCTAssertFalse(inspector.allReady)
        XCTAssertLessThanOrEqual(inspector.progress, 1); XCTAssertFalse(inspector.isChecking)
        XCTAssertEqual(inspector.checks.last?.id, "engine"); XCTAssertEqual(inspector.checks.last?.available, false)
    }
    func testAudioConsentIsOnlyRequestedOnceAndLiveGrantOverridesHistory() async throws {
        let e = try env(); let probe = Probe(); var requests = 0; var panes: [PrivacyPane] = []
        let center = PermissionCenter(probe: probe, defaults: e.defaults,
            requestCapture: { requests += 1; return false }, openPrivacyPane: { panes.append($0) })
        await center.refresh(); XCTAssertEqual(center.screenCapture, .notDetermined)
        let c = guide(e, permissions: center); c.go(to: .audioPermission)
        c.deferStep(); XCTAssertEqual(requests, 0, "Later does not ask the system")
        c.go(to: .audioPermission); c.allowPermission(); await center.refresh()
        XCTAssertEqual(requests, 1); XCTAssertEqual(center.screenCapture, .denied)
        c.allowPermission(); XCTAssertEqual(requests, 1); XCTAssertEqual(panes, [.screenCapture])
        let restored = PermissionCenter(probe: probe, defaults: e.defaults,
            requestCapture: { requests += 1; return false }, openPrivacyPane: { panes.append($0) })
        await restored.refresh(); XCTAssertEqual(restored.screenCapture, .denied)
        restored.requestScreenCapture(); XCTAssertEqual(requests, 1)
        probe.screenCaptureGranted = true; await center.refresh()
        XCTAssertEqual(center.screenCapture, .granted)
        c.allowPermission(); XCTAssertEqual(requests, 1); XCTAssertNotEqual(c.step, .audioPermission)
        c.finish()
    }
    func testNativeHitTestingAndEventFilterProtectActualControls() throws {
        let window = NSWindow(contentRect: CGRect(x: -5000, y: -5000, width: 600, height: 400), styleMask: .borderless, backing: .buffered, defer: false)
        let content = NSView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        let target = NSButton(frame: CGRect(x: 20, y: 250, width: 100, height: 40))
        let other = NSButton(frame: CGRect(x: 250, y: 100, width: 100, height: 40))
        content.addSubview(target); content.addSubview(other)
        let gate = OnboardingInteractionGate.GateView(frame: content.bounds)
        content.addSubview(gate); window.contentView = content
        defer { gate.stop(); window.orderOut(nil) }
        let targetFrame = gate.convert(target.bounds, from: target)
        gate.regions = [targetFrame]; gate.step = .local
        let targetPoint = CGPoint(x: target.frame.midX, y: target.frame.midY)
        XCTAssertTrue(content.hitTest(targetPoint) === target)
        XCTAssertTrue(content.hitTest(CGPoint(x: other.frame.midX, y: other.frame.midY)) === gate)
        XCTAssertTrue(gate.isMonitoring)
        let allowedEvent = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: targetPoint,
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1))
        let deniedEvent = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown,
            location: CGPoint(x: other.frame.midX, y: other.frame.midY), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        XCTAssertNotNil(gate.filter(allowedEvent)); XCTAssertNil(gate.filter(deniedEvent))
        let shortcut = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "o", charactersIgnoringModifiers: "o", isARepeat: false, keyCode: 31))
        XCTAssertNil(gate.filter(shortcut))
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        XCTAssertNil(gate.filter(escape)); gate.permitsTransientKeyboard = true; XCTAssertNotNil(gate.filter(escape))
        gate.permitsTransientKeyboard = false
        gate.isActive = { false }
        XCTAssertNotNil(gate.filter(deniedEvent), "Skip releases events immediately, even during the visual fade")
        XCTAssertTrue(content.hitTest(CGPoint(x: other.frame.midX, y: other.frame.midY)) === other)
        gate.removeFromSuperview(); XCTAssertFalse(gate.isMonitoring)
        XCTAssertTrue(content.hitTest(CGPoint(x: other.frame.midX, y: other.frame.midY)) === other)
    }
    func testActualLibraryShellAnchorsFollowResizeAndRevealTheRealDemo() async throws {
        let e = try env(); let c = guide(e); await fallback(c)
        c.go(to: .demoCard)
        let view = InteractiveOnboardingHost(coordinator: c) {
            LibraryShellView(library: e.library, runtime: e.runtime, importer: e.importer,
                steam: nil, store: nil, steamApply: nil, navigation: e.navigation)
        }
        try R4SnapshotTests.render(view, size: CGSize(width: 1100, height: 720), name: "interactive-real-library")
        let local = try XCTUnwrap(c.recordedTargetFrames[.local])
        let first = try XCTUnwrap(c.recordedTargetFrames[.demoCard])
        let bar = try XCTUnwrap(c.recordedTargetFrames[.toolbar])
        let content = try XCTUnwrap(c.recordedTargetFrames[.contentArea])
        XCTAssertGreaterThan(content.minX, 100, "The central guide reference must exclude the actual Sidebar")
        XCTAssertEqual(content.maxX, 1100, accuracy: 1)
        XCTAssertGreaterThan(local.width, 100); XCTAssertGreaterThan(first.width, 100)
        XCTAssertLessThan(first.maxX, 1101); XCTAssertEqual(bar.width, MainWindowDesignTokens.FloatingToolbar.width, accuracy: 0.5)
        try R4SnapshotTests.render(view, size: CGSize(width: 1500, height: 900), name: "interactive-real-library-wide")
        let second = try XCTUnwrap(c.recordedTargetFrames[.demoCard])
        XCTAssertNotEqual(first, second, "Resolve new live anchors after a real window resize")
        XCTAssertEqual(c.recordedTargetFrames[.toolbar]?.width ?? 0, bar.width, accuracy: 0.5)
        c.go(to: .welcome)
        try R4SnapshotTests.render(view, size: CGSize(width: 1100, height: 720), name: "interactive-real-library-central")
        let centralBar = try XCTUnwrap(c.recordedTargetFrames[.toolbar])
        let centralSkip = OnboardingOverlayLayout.skipFrame(toolbar: centralBar, in: CGSize(width: 1100, height: 720))
        let centralGuide = OnboardingOverlayLayout.guideFrame(target: nil, desired: CGSize(width: 520, height: 200),
            skip: centralSkip, in: CGSize(width: 1100, height: 720))
        XCTAssertEqual(centralGuide.midX, centralSkip.midX, accuracy: 0.01)
        XCTAssertEqual(centralGuide.midY, 360, accuracy: 0.01)
        c.go(to: .lists)
        try R4SnapshotTests.render(view, size: CGSize(width: 1100, height: 720), name: "interactive-real-library-lists")
        let listGuide = try XCTUnwrap(c.recordedTargetFrames[.lists])
        let displays = try XCTUnwrap(c.recordedTargetFrames[.displays])
        XCTAssertGreaterThanOrEqual(listGuide.minY, displays.maxY + MainWindowDesignTokens.Sidebar.sectionTopInset - 1,
                                   "The highlight must exclude the blank margin above the heading")
        XCTAssertGreaterThan(listGuide.height, MainWindowDesignTokens.Sidebar.rowHeight)
        XCTAssertLessThan(listGuide.height, 90, "Only the heading and fixed create button are highlighted")
        c.finish()
        try R4SnapshotTests.render(view, size: CGSize(width: 1100, height: 720), name: "interactive-real-library-finished")
        XCTAssertFalse(c.isPresented)
    }
    func testGuideCoversRealWindowTitlebarAndRestoresOriginalChrome() throws {
        let e = try env(); let c = guide(e)
        let window = NSWindow(contentRect: CGRect(x: -6000, y: -6000, width: 1100, height: 720),
                              styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titleVisibility = .hidden; window.titlebarAppearsTransparent = false
        let view = InteractiveOnboardingHost(coordinator: c) {
            LibraryShellView(library: e.library, runtime: e.runtime, importer: e.importer,
                steam: nil, store: nil, steamApply: nil, navigation: e.navigation)
        }
        let host = NSHostingView(rootView: view)
        window.contentView = host; window.orderFrontRegardless()
        defer { c.finish(); window.orderOut(nil); window.close() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.8)); host.layoutSubtreeIfNeeded()
        XCTAssertTrue(window.titlebarAppearsTransparent, "The native white titlebar must not cover the guide mask")
        XCTAssertEqual(c.recordedViewportSize.width, window.frame.width, accuracy: 1)
        XCTAssertEqual(c.recordedViewportSize.height, window.frame.height, accuracy: 1,
                       "The mask must include the titlebar, not just contentLayoutRect")
        c.finish(); RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertFalse(window.titlebarAppearsTransparent, "Restore normal window chrome after the guide")
    }
    func testGateLeavesNativeTitlebarControlsAndDraggingAvailable() throws {
        let window = NSWindow(contentRect: CGRect(x: -6000, y: -6000, width: 600, height: 400),
                              styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: CGRect(origin: .zero, size: window.frame.size))
        let gate = OnboardingInteractionGate.GateView(frame: content.bounds)
        content.addSubview(gate); window.contentView = content; window.orderFrontRegardless()
        defer { gate.stop(); window.orderOut(nil); window.close() }
        let titlebarClick = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown,
            location: CGPoint(x: 16, y: window.frame.height - 10), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        let bodyClick = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown,
            location: CGPoint(x: 200, y: 200), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 1))
        XCTAssertNotNil(gate.filter(titlebarClick)); XCTAssertNil(gate.filter(bodyClick))
    }
    func testSpotlightPlacementSnapshotsOnSyntheticTargets() throws {
        let e = try env(); let c = guide(e)
        let view = InteractiveOnboardingHost(coordinator: c) {
            HStack {
                Button("本地") { c.clickedSection(.local) }.frame(width: 190, height: 40).onboardingTarget(.local)
                Spacer()
                VStack {
                    Spacer()
                    HStack { Button("播放") {}.onboardingTarget(.playback); Spacer() }
                        .frame(width: 700, height: 56).onboardingTarget(.toolbar)
                }
            }.padding(24)
        }
        try R4SnapshotTests.render(view, size: CGSize(width: 1100, height: 720), name: "interactive-onboarding-welcome")
        c.go(to: .local)
        try R4SnapshotTests.render(view.environment(\.colorScheme, .dark), size: CGSize(width: 1100, height: 720), name: "interactive-onboarding-spotlight-dark", appearance: .darkAqua)
        c.finish()
    }

    // MARK: - 2026-12-10: Reddit report (tour buttons overlap) and Wu's tour rules

    func testFloatingBarGuidesSitDirectlyAboveSkipAndNeverCoverTheTrafficLights() {
        for size in [CGSize(width: 900, height: 600), CGSize(width: 1180, height: 760), CGSize(width: 1600, height: 1000)] {
            let sidebar = MainWindowDesignTokens.Sidebar.defaultWidth
            let width = MainWindowDesignTokens.FloatingToolbar.width
            let toolbar = CGRect(x: sidebar + (size.width - sidebar - width) / 2, y: size.height - 84, width: width, height: 56)
            let skip = OnboardingOverlayLayout.skipFrame(toolbar: toolbar, in: size)
            let play = CGRect(x: toolbar.minX + 60, y: toolbar.minY + 12, width: 32, height: 32)
            let display = CGRect(x: toolbar.maxX - 52, y: toolbar.minY + 12, width: 32, height: 32)
            for target in [toolbar, play, display] {
                let frame = OnboardingOverlayLayout.guideFrame(target: target, desired: CGSize(width: 340, height: 200),
                                                               skip: skip, aboveSkip: true, in: size)
                XCTAssertEqual(frame.midX, skip.midX, accuracy: 0.01, "Wu: centred on Skip")
                XCTAssertEqual(frame.maxY, skip.minY - 8, accuracy: 0.01, "Wu: directly above Skip")
                XCTAssertFalse(frame.intersects(target))
                XCTAssertFalse(frame.intersects(OnboardingOverlayLayout.windowControls))
            }
            // The reported bug: without a free side the guide went to the window's top-left corner.
            let fallback = OnboardingOverlayLayout.guideFrame(target: toolbar, desired: CGSize(width: 340, height: 200), skip: skip, in: size)
            XCTAssertFalse(fallback.intersects(OnboardingOverlayLayout.windowControls))
            XCTAssertFalse(fallback.intersects(toolbar)); XCTAssertFalse(fallback.intersects(skip))
        }
    }
    func testGuidesBesideTheSidebarStayOffTheFloatingBar() {
        // Wu (2026-12-10): at 900×600 「打开显示器的高级控制」 put the guide on the Floating Bar's + and ▶ buttons.
        for size in [CGSize(width: 900, height: 600), CGSize(width: 1180, height: 760), CGSize(width: 1440, height: 900)] {
            let sidebar = MainWindowDesignTokens.Sidebar.defaultWidth
            let width = MainWindowDesignTokens.FloatingToolbar.width
            let toolbar = CGRect(x: sidebar + (size.width - sidebar - width) / 2, y: size.height - 84, width: width, height: 56)
            let skip = OnboardingOverlayLayout.skipFrame(toolbar: toolbar, in: size)
            let rows = [CGRect(x: 8, y: 336, width: 210, height: 48),                  // 显示器 1
                        CGRect(x: 8, y: size.height * 0.68, width: 210, height: 70),   // 壁纸列表
                        CGRect(x: 20, y: size.height - 82, width: 48, height: 48)]      // the gear
            for target in rows {
                let frame = OnboardingOverlayLayout.guideFrame(target: target, desired: CGSize(width: 340, height: 190),
                                                               skip: skip, floatingBar: toolbar, in: size)
                XCTAssertFalse(frame.intersects(toolbar), "\(size) \(target)"); XCTAssertFalse(frame.intersects(target))
                XCTAssertFalse(frame.intersects(skip)); XCTAssertFalse(frame.intersects(OnboardingOverlayLayout.windowControls))
                XCTAssertTrue(CGRect(origin: .zero, size: size).contains(frame))
            }
        }
        let size = CGSize(width: 900, height: 600), sidebar = MainWindowDesignTokens.Sidebar.defaultWidth
        let toolbar = CGRect(x: sidebar + (size.width - sidebar - MainWindowDesignTokens.FloatingToolbar.width) / 2,
                             y: size.height - 84, width: MainWindowDesignTokens.FloatingToolbar.width, height: 56)
        let skip = OnboardingOverlayLayout.skipFrame(toolbar: toolbar, in: size)
        let display = CGRect(x: 8, y: 336, width: 210, height: 48)
        let before = OnboardingOverlayLayout.guideFrame(target: display, desired: CGSize(width: 340, height: 190), skip: skip, in: size)
        XCTAssertTrue(before.intersects(toolbar), "Precondition: the reported overlap")
    }
    func testGuideMovesOutOfAnOpenPopoverOrMenu() {
        let size = CGSize(width: 1180, height: 760)
        let toolbar = CGRect(x: 370, y: 676, width: 650, height: 56)
        let skip = OnboardingOverlayLayout.skipFrame(toolbar: toolbar, in: size)
        let desired = CGSize(width: 340, height: 220)
        // 选择受控显示器: the display popover rises from the right end of the Floating Bar.
        let display = CGRect(x: toolbar.maxX - 52, y: toolbar.minY + 12, width: 32, height: 32)
        let bubble = CGRect(x: display.midX - 150, y: toolbar.minY - 250, width: 300, height: 242)
        let free = OnboardingOverlayLayout.guideFrame(target: display, desired: desired, skip: skip, aboveSkip: true, in: size)
        XCTAssertTrue(free.intersects(bubble), "Precondition: the popover covers the usual place")
        let aside = OnboardingOverlayLayout.guideFrame(target: display, desired: desired, skip: skip,
                                                       obstacles: [bubble], aboveSkip: true, in: size)
        XCTAssertFalse(aside.intersects(bubble)); XCTAssertFalse(aside.intersects(skip))
        XCTAssertEqual(aside.minY, free.minY, accuracy: 0.01, "Same height, only moved sideways")
        XCTAssertLessThan(aside.maxX, bubble.minX, "Moves to the left first")
        // 粒子与桌面组件 / 保存壁纸书签: popovers drop down below buttons in the title row.
        let overlays = CGRect(x: 760, y: 60, width: 32, height: 32)
        let overlaysMenu = CGRect(x: 656, y: 96, width: 240, height: 190)
        let selector = CGRect(x: 420, y: 56, width: 330, height: 44)
        let picker = CGRect(x: 432, y: 104, width: 306, height: 460)
        for (target, popover) in [(overlays, overlaysMenu), (selector, picker)] {
            let frame = OnboardingOverlayLayout.guideFrame(target: target, desired: desired, skip: skip, obstacles: [popover], in: size)
            XCTAssertFalse(frame.intersects(popover)); XCTAssertFalse(frame.intersects(target))
            XCTAssertFalse(frame.intersects(skip)); XCTAssertFalse(frame.intersects(OnboardingOverlayLayout.windowControls))
            XCTAssertTrue(CGRect(origin: .zero, size: size).contains(frame))
        }
    }
    func testContextMenuFrameStartsAtThePointer() throws {
        let window = NSWindow(contentRect: CGRect(x: -7000, y: -7000, width: 600, height: 400), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let menu = NSMenu(); for title in ["A", "B", "C"] { menu.addItem(withTitle: title, action: nil, keyEquivalent: "") }
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: CGPoint(x: 200, y: 300), modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let frame = try XCTUnwrap(OnboardingCoordinator.menuFrame(menu, at: click))
        XCTAssertEqual(frame.origin.x, 200); XCTAssertEqual(frame.size, menu.size)
        if window.screen == nil { XCTAssertEqual(frame.origin.y, 100, "Window y is flipped into the guide layer") }
        XCTAssertNil(OnboardingCoordinator.menuFrame(menu, at: nil))
    }
    func testOnlySignInPermissionsAndDownloadsOfferLater() {
        XCTAssertEqual(Set(InteractiveOnboardingStep.allCases.filter(\.mayDefer)),
                       [.assets, .weatherPermission, .musicPermission, .spotifyPermission, .audioPermission, .steam, .workshopDownload])
        for step in InteractiveOnboardingStep.allCases where step.mayDefer {
            XCTAssertEqual(step.blankClick, .ignored, "\(step): a blank click does not move past Later")
        }
        XCTAssertEqual(InteractiveOnboardingStep.applyDemo.blankClick, .press(.doubleClick))
        XCTAssertEqual(InteractiveOnboardingStep.contextMenu.blankClick, .press(.rightClick))
        XCTAssertEqual(InteractiveOnboardingStep.welcome.blankClick, .primary)
        XCTAssertEqual(InteractiveOnboardingStep.multiSelection.blankClick, .primary)
        XCTAssertEqual(InteractiveOnboardingStep.aerial.blankClick, .primary)
        for step in [InteractiveOnboardingStep.toolbar, .playback, .audio, .toolbarDisplay] { XCTAssertTrue(step.guideSitsAboveSkip) }
    }
    func testBlankClickContinuesPressesTheHighlightedControlOrWaits() async throws {
        let e = try env(); let c = guide(e)
        let hole = CGRect(x: 20, y: 200, width: 160, height: 120)
        c.go(to: .welcome); XCTAssertNil(c.blankClicked(hole: .zero)); XCTAssertEqual(c.step, .assets)
        XCTAssertNil(c.blankClicked(hole: hole)); XCTAssertEqual(c.step, .assets, "Downloads keep Later; a blank click waits")
        c.go(to: .steam); XCTAssertNil(c.blankClicked(hole: hole)); XCTAssertEqual(c.step, .steam)
        c.go(to: .workshopDownload); XCTAssertNil(c.blankClicked(hole: hole)); XCTAssertEqual(c.step, .workshopDownload)
        c.go(to: .local); XCTAssertFalse(c.canContinue, "Steps that teach a control show no Continue")
        XCTAssertEqual(c.blankClicked(hole: hole), OnboardingPress(kind: .click, point: CGPoint(x: 100, y: 260)))
        XCTAssertEqual(c.step, .local, "The pressed control moves the tour on, not the blank click")
        XCTAssertNil(c.blankClicked(hole: hole)); XCTAssertNotEqual(c.step, .local, "Nothing to press: a second click moves on")
        let row = MainWindowDesignTokens.Sidebar.rowHeight
        c.go(to: .displays)
        XCTAssertEqual(c.blankClicked(hole: hole)?.point, CGPoint(x: 100, y: 200 + row / 2), "First display")
        c.go(to: .lists)
        XCTAssertEqual(c.blankClicked(hole: hole)?.point, CGPoint(x: 100, y: 320 - row / 2), "+ New List under the heading")
        c.go(to: .applyDemo); XCTAssertEqual(c.blankClicked(hole: hole)?.kind, .doubleClick)
        c.go(to: .contextMenu); XCTAssertEqual(c.blankClicked(hole: hole)?.kind, .rightClick)
        c.go(to: .toolbarDisplay); c.toolbarDisplayVisibilityChanged(true)
        XCTAssertNil(c.blankClicked(hole: hole)); XCTAssertEqual(c.step, .toolbarDisplay, "An open popover owns the click")
        c.go(to: .advancedOverlays); c.transientChanged(CGRect(x: 0, y: 0, width: 10, height: 10))
        XCTAssertFalse(c.acceptsBlankClick); XCTAssertNil(c.blankClicked(hole: hole)); XCTAssertEqual(c.step, .advancedOverlays)
        c.go(to: .advancedAutomation); XCTAssertNil(c.transientObstacle, "A new step starts without the old popover")
        c.go(to: .multiSelection); XCTAssertNil(c.blankClicked(hole: hole)); XCTAssertEqual(c.step, .lists)
        c.go(to: .completed); XCTAssertNil(c.blankClicked(hole: hole)); XCTAssertFalse(c.isPresented)
    }
    func testBlankClickUsesTheDemoWhenThereIsNoAerial() async throws {
        let e = try env(); let c = guide(e)
        c.go(to: .aerial); await until { !c.isWorking }
        XCTAssertNotNil(c.error); XCTAssertEqual(c.step, .aerial)
        XCTAssertNil(c.blankClicked(hole: .zero))
        await until { c.step != .aerial }
        XCTAssertEqual(c.demoWallpaper?.acquisitionOrigin, .bundledDemo)
        c.finish()
    }
    func testWorkshopDownloadIsSkippedWithoutSteamSignInOrCards() throws {
        // Each case gets its own store: a finished tour is not presented again.
        func services(_ e: Env, signedIn: Bool, key: String?) -> (SteamAcquisitionService, SteamStoreService) {
            let installation = SteamDownloaderInstallation(rootURL: e.library.storage.rootURL.appendingPathComponent("DepotDownloader"))
            if signedIn { e.defaults.set("onboarding_test_user", forKey: SteamAcquisitionService.usernameKey) }
            else { e.defaults.removeObject(forKey: SteamAcquisitionService.usernameKey) }
            return (SteamAcquisitionService(installation: installation, library: e.library, defaults: e.defaults),
                    SteamStoreService(keyStore: MemorySteamAPIKeyStore(key), cacheDirectory: nil,
                                      fetch: { _ in throw URLError(.notConnectedToInternet) }))
        }
        for (signedIn, key) in [(false, String?.none), (false, "0123456789ABCDEF0123456789ABCDEF"), (true, nil)] {
            let e = try env(); let (steam, workshop) = services(e, signedIn: signedIn, key: key)
            let c = guide(e, steam: steam, workshop: workshop)
            c.go(to: .workshop); c.clickedSection(.steam)
            XCTAssertEqual(c.step, .multiSelection, "Wu: not signed in (or no cards) skips the download step")
            c.finish()
        }
        let e = try env(); let (steam, workshop) = services(e, signedIn: true, key: "0123456789ABCDEF0123456789ABCDEF")
        let c = guide(e, steam: steam, workshop: workshop)
        c.go(to: .workshop); c.clickedSection(.steam)
        XCTAssertEqual(c.step, .workshopDownload)
        c.finish()
    }
    func testGateReportsOneBlankClickButNotTargetsDragsOrInactiveSurfaces() throws {
        let window = NSWindow(contentRect: CGRect(x: -5000, y: -5000, width: 600, height: 400), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        let gate = OnboardingInteractionGate.GateView(frame: content.bounds)
        content.addSubview(gate); window.contentView = content
        defer { gate.stop(); window.close() }
        gate.regions = [CGRect(x: 20, y: 20, width: 100, height: 40)]; gate.step = .welcome
        var clicks = 0
        gate.blankClick = OnboardingBlankClickHandler(perform: { clicks += 1; return nil }, transientChanged: { _ in })
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ yFromTop: CGFloat) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 400 - yFromTop), modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertNil(gate.filter(try mouse(.leftMouseDown, 300, 200))); XCTAssertNil(gate.filter(try mouse(.leftMouseUp, 301, 201)))
        settle(); XCTAssertEqual(clicks, 1)
        XCTAssertNotNil(gate.filter(try mouse(.leftMouseDown, 50, 40))); XCTAssertNotNil(gate.filter(try mouse(.leftMouseUp, 50, 40)))
        settle(); XCTAssertEqual(clicks, 1, "The highlighted control is not a blank click")
        _ = gate.filter(try mouse(.leftMouseDown, 300, 200)); _ = gate.filter(try mouse(.leftMouseUp, 380, 260))
        settle(); XCTAssertEqual(clicks, 1, "A drag is not a click")
        _ = gate.filter(try mouse(.leftMouseDown, 300, 200)); gate.step = .assets; _ = gate.filter(try mouse(.leftMouseUp, 300, 200))
        settle(); XCTAssertEqual(clicks, 1, "The click that closed a popover and moved the step on is not counted again")
        gate.blankClick = nil
        _ = gate.filter(try mouse(.leftMouseDown, 300, 200)); _ = gate.filter(try mouse(.leftMouseUp, 300, 200))
        settle(); XCTAssertEqual(clicks, 1, "The surface without the guide ignores blank clicks")
        // The press Kinetic performs for the user passes the gate at the highlighted control.
        let press = OnboardingInteractionGate.GateView.events(for: .doubleClick, at: CGPoint(x: 50, y: 360), windowNumber: window.windowNumber)
        XCTAssertEqual(press.map(\.type), [.leftMouseDown, .leftMouseUp, .leftMouseDown, .leftMouseUp])
        XCTAssertEqual(press.map(\.clickCount), [1, 1, 2, 2])
        XCTAssertTrue(press.allSatisfy { gate.filter($0) != nil })
        let right = OnboardingInteractionGate.GateView.events(for: .rightClick, at: .zero, windowNumber: window.windowNumber)
        XCTAssertEqual(right.map(\.type), [.rightMouseDown, .rightMouseUp])
    }
    func testTourOpensSettingsInTheMiddleOfTheMainWindow() throws {
        let e = try env()
        let main = NSWindow(contentRect: CGRect(x: -7000, y: -7000, width: 1180, height: 760), styleMask: [.titled], backing: .buffered, defer: false)
        let settings = NSWindow(contentRect: CGRect(x: -9000, y: -4000, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        main.isReleasedWhenClosed = false; settings.isReleasedWhenClosed = false
        defer { main.close(); settings.close() }
        let c = OnboardingCoordinator(store: e.store, library: e.library, importer: e.importer, runtime: e.runtime,
            navigation: e.navigation, catalog: e.catalog, demos: e.demos, mainWindow: { main })
        guides.append(c)
        c.go(to: .advancedPlayback)
        let untouched = settings.frame
        c.placeSettingsWindow(settings); XCTAssertEqual(settings.frame, untouched, "Only the moment the tour opens Settings")
        c.go(to: .advancedSettings); c.placeSettingsWindow(settings)
        if let visible = main.screen?.visibleFrame { XCTAssertTrue(visible.contains(settings.frame)) }
        else {
            XCTAssertEqual(settings.frame.midX, main.frame.midX, accuracy: 1)
            XCTAssertEqual(settings.frame.midY, main.frame.midY, accuracy: 1)
        }
        XCTAssertEqual(settings.frame.size, untouched.size)
        c.finish()
    }
}
