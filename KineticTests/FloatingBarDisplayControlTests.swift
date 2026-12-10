import AppKit
import SwiftUI
import XCTest
@testable import Kinetic

/// R4 第 9–13、54 节：Floating Bar 控制一台显示器（controlledDisplayID），播放 / 暂停、停止与声音只作用于它；
/// Display Bubble 只切换控制对象；背景不透明度 × 1.5。
final class FloatingBarDisplayControlTests: XCTestCase {
    private let a = DisplayID("display-A"), b = DisplayID("display-B")
    private let rain = UUID(), snow = UUID()

    func testControlStartsOnTheMainDisplayAndNeverStealsBackAfterReconnect() {
        var control = FloatingBarDisplayControl()
        XCTAssertNil(control.synchronize(displayIDs: [a, b]), "No toast for the first assignment")
        XCTAssertEqual(control.controlledDisplayID, a, "Main display first")
        XCTAssertTrue(control.select(b, displayIDs: [a, b]))
        XCTAssertEqual(control.controlledDisplayID, b)
        XCTAssertFalse(control.select(DisplayID("gone"), displayIDs: [a, b]))
        XCTAssertEqual(control.controlledDisplayID, b)

        // 受控显示器被拔出：改为控制主屏，并返回主屏用于提示。
        XCTAssertEqual(control.synchronize(displayIDs: [a]), a)
        XCTAssertEqual(control.controlledDisplayID, a)
        // 重连后不抢回控制权。
        XCTAssertNil(control.synchronize(displayIDs: [a, b]))
        XCTAssertEqual(control.controlledDisplayID, a)
        // 排列变化（主屏换成 B）不改变当前控制对象。
        XCTAssertNil(control.synchronize(displayIDs: [b, a]))
        XCTAssertEqual(control.controlledDisplayID, a)
    }

    func testToolbarStateFollowsOnlyTheControlledDisplay() {
        let laptop = DisplayRuntimeState(displayID: a, displayName: "MacBook", runtime:
            WallpaperRuntimeState(playbackState: .playing, activeWallpaperID: rain, lastActiveWallpaperID: rain))
        let studio = DisplayRuntimeState(displayID: b, displayName: "Studio", runtime:
            WallpaperRuntimeState(playbackState: .manualPaused, activeWallpaperID: snow, lastActiveWallpaperID: snow))
        let onLaptop = FloatingToolbarState(display: laptop, isInLibrary: { _ in true })
        XCTAssertEqual(onLaptop.playbackAction, .pauseAll, "Shows Pause for the playing display")
        XCTAssertEqual(onLaptop.nowPlaying, .wallpaper(rain, display: a))
        let onStudio = FloatingToolbarState(display: studio, isInLibrary: { _ in true })
        XCTAssertEqual(onStudio.playbackAction, .resumeAll, "Shows Play for the paused display")
        XCTAssertEqual(onStudio.nowPlaying, .wallpaper(snow, display: b))
        let none = FloatingToolbarState(display: nil, isInLibrary: { _ in true })
        XCTAssertEqual(none.playbackAction, .none)
        XCTAssertFalse(none.canStop)
        XCTAssertNil(none.nowPlaying)
        // 只有一台显示器时与原来的汇总完全相同。
        XCTAssertEqual(FloatingToolbarState(display: laptop, isInLibrary: { _ in true }),
                       FloatingToolbarState(summary: RuntimeSummary(displays: [laptop]), isInLibrary: { _ in true }))
    }

    @MainActor
    func testPlaybackStopAndAudioOnlyAffectTheControlledDisplay() {
        let runtime = WallpaperRuntimeManager { AppControlTestRenderer($0) }
        runtime.addDisplay(a, host: AppControlTestHost())
        runtime.addDisplay(b, host: AppControlTestHost())
        defer { runtime.shutdown() }
        runtime.setAudioEnabled(false)

        runtime.setAudioEnabled(true, on: b)
        XCTAssertTrue(runtime.isAudioEnabled(on: b))
        XCTAssertFalse(runtime.isAudioEnabled(on: a), "The other display keeps its audio")
        XCTAssertFalse(runtime.isAudioEnabled, "The default preference is unchanged")

        // 设置 / 菜单栏的全局开关作用于全部显示器，清除单独设置。
        runtime.setAudioEnabled(true)
        XCTAssertTrue(runtime.isAudioEnabled(on: a))
        XCTAssertTrue(runtime.displayAudioOverrides.isEmpty)
        runtime.setAudioEnabled(false, on: a)
        runtime.setAudioEnabled(true)
        XCTAssertTrue(runtime.isAudioEnabled(on: a), "Global on again clears the per-display mute")
        runtime.setAudioEnabled(false, on: b)
        runtime.removeDisplay(b)
        XCTAssertNil(runtime.displayAudioOverrides[b])

        let stopped = FloatingToolbarState(display: DisplayRuntimeState(displayID: a, displayName: "", runtime:
            WallpaperRuntimeState(playbackState: .stopped, lastActiveWallpaperID: rain)), isInLibrary: { _ in true })
        XCTAssertEqual(stopped.playbackAction, .reenableAll)
    }

    /// 用户要求（2026-12-10）：点 Floating Bar 中间弹出受控显示器的控制页；主窗口已经显示这台显示器的页面时不弹。
    func testDisplayPopoverOpensOnlyWhenTheMainWindowIsNotShowingThatDisplay() {
        XCTAssertTrue(FloatingBarDisplayPopover.canOpen(controlledDisplayID: a, mainWindowDisplayID: nil,
                                                        hasEditor: true, isOnboarding: false), "From the library pages")
        XCTAssertTrue(FloatingBarDisplayPopover.canOpen(controlledDisplayID: a, mainWindowDisplayID: b,
                                                        hasEditor: true, isOnboarding: false), "Another display's page is open")
        XCTAssertFalse(FloatingBarDisplayPopover.canOpen(controlledDisplayID: a, mainWindowDisplayID: a,
                                                         hasEditor: true, isOnboarding: false), "That display's page is already shown")
        XCTAssertFalse(FloatingBarDisplayPopover.canOpen(controlledDisplayID: nil, mainWindowDisplayID: nil,
                                                         hasEditor: true, isOnboarding: false))
        XCTAssertFalse(FloatingBarDisplayPopover.canOpen(controlledDisplayID: a, mainWindowDisplayID: nil,
                                                         hasEditor: false, isOnboarding: false))
        XCTAssertFalse(FloatingBarDisplayPopover.canOpen(controlledDisplayID: a, mainWindowDisplayID: nil,
                                                         hasEditor: true, isOnboarding: true))
    }
}

/// 用户要求（2026-12-10）：整条 Floating Bar 挡住后面的内容。按钮之间的空隙不能把点按、辅助点按和拖动
/// 漏给下面的壁纸卡片；工具条自己的按钮照常响应。用真实的鼠标事件送进一个窗口：下面是一张记录事件的“卡片”，
/// 上面是带 `FloatingBarBackground` 的工具条。对照组是改之前的背景（不接收点按），证明这些事件确实会漏下去。
@MainActor
final class FloatingBarBlocksContentBehindTests: XCTestCase {
    final class Record {
        var taps = 0, rightClicks = 0, drags = 0, buttonTaps = 0
    }

    /// 和卡片上的 `WallpaperSecondaryClickSurface` 一样：只在辅助点按时接收事件。
    private struct RightClickRecorder: NSViewRepresentable {
        let record: Record
        final class Surface: NSView {
            var record: Record?
            override func hitTest(_ point: NSPoint) -> NSView? {
                guard NSApp.currentEvent?.type == .rightMouseDown else { return nil }
                return super.hitTest(point)
            }
            override func rightMouseDown(with event: NSEvent) { record?.rightClicks += 1 }
        }
        func makeNSView(context: Context) -> Surface { Surface() }
        func updateNSView(_ view: Surface, context: Context) { view.record = record }
    }

    private struct Sample: View {
        let record: Record
        let blocks: Bool
        var body: some View {
            ZStack(alignment: .bottom) {
                Color.blue
                    .contentShape(Rectangle())
                    .onTapGesture { record.taps += 1 }
                    .simultaneousGesture(DragGesture(minimumDistance: 3).onChanged { _ in record.drags += 1 })
                    .overlay { RightClickRecorder(record: record) }
                HStack(spacing: 0) {
                    Button { record.buttonTaps += 1 } label: { Color.red.frame(width: 40, height: 40) }
                        .buttonStyle(.plain)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .frame(width: 300, height: 56)
                .background {
                    if blocks { FloatingBarBackground() }
                    else { Capsule().fill(Color.clear).allowsHitTesting(false) }  // 改之前：背景不接收点按
                }
                .padding(.bottom, 20)
            }
            .frame(width: 400, height: 300)
        }
    }

    // 窗口坐标（左下角为原点）：工具条 x 50…350、y 20…76；按钮中心 (86, 48)；空隙 (250, 48)；工具条外 (200, 200)。
    private let gap = CGPoint(x: 250, y: 48), button = CGPoint(x: 86, y: 48), outside = CGPoint(x: 200, y: 200)

    private func run(blocks: Bool, _ body: (NSWindow) async throws -> Void) async throws -> Record {
        let record = Record()
        let window = NSWindow(contentRect: .init(x: 60, y: 60, width: 400, height: 300), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil); window.close() }
        let host = NSHostingView(rootView: Sample(record: record, blocks: blocks))
        window.contentView = host
        window.makeKeyAndOrderFront(nil); host.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 150_000_000)
        try await body(window)
        return record
    }

    /// 像真实输入一样经过事件队列：`NSApp.currentEvent` 在分发时就是这个事件。
    private func send(_ window: NSWindow, _ events: [(NSEvent.EventType, CGPoint)]) async throws {
        for (index, (type, point)) in events.enumerated() {
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: index,
                                           clickCount: 1, pressure: [.leftMouseUp, .rightMouseUp].contains(type) ? 0 : 1)!
            NSApp.postEvent(event, atStart: false)
        }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp]
        while let next = NSApp.nextEvent(matching: mask, until: Date(), inMode: .default, dequeue: true) {
            NSApp.sendEvent(next)
        }
        try await Task.sleep(nanoseconds: 200_000_000)
    }
    private func click(_ window: NSWindow, at point: CGPoint) async throws {
        try await send(window, [(.leftMouseDown, point), (.leftMouseUp, point)])
    }
    private func rightClick(_ window: NSWindow, at point: CGPoint) async throws {
        try await send(window, [(.rightMouseDown, point), (.rightMouseUp, point)])
    }
    private func drag(_ window: NSWindow, from point: CGPoint) async throws {
        let path = (1...6).map { (NSEvent.EventType.leftMouseDragged, CGPoint(x: point.x - CGFloat($0) * 6, y: point.y + CGFloat($0) * 4)) }
        try await send(window, [(.leftMouseDown, point)] + path + [(.leftMouseUp, path.last!.1)])
    }
    /// 悬停没法用合成事件验证（SwiftUI 按真实鼠标位置判断悬停）；它和点按走同一套命中测试，挡住点按也就挡住悬停。
    func testTheWholeBarSwallowsClicksRightClicksAndDragsInItsGaps() async throws {
        let before = try await run(blocks: false) { window in
            try await self.click(window, at: self.gap)
            try await self.rightClick(window, at: self.gap)
            try await self.drag(window, from: self.gap)
        }
        XCTAssertEqual(before.taps, 1, "改之前：空隙里的点按落到后面的卡片上")
        XCTAssertEqual(before.rightClicks, 1, "改之前：空隙里的辅助点按弹出后面卡片的菜单")
        XCTAssertGreaterThan(before.drags, 0, "改之前：从空隙开始的拖动拖的是后面的卡片")

        let after = try await run(blocks: true) { window in
            try await self.click(window, at: self.gap)
            try await self.rightClick(window, at: self.gap)
            try await self.drag(window, from: self.gap)
            try await self.click(window, at: self.button)
            try await self.click(window, at: self.outside)
        }
        XCTAssertEqual(after.taps, 1, "只有工具条外面那一下点按落到后面的内容上；空隙里的点按停在工具条上")
        XCTAssertEqual(after.rightClicks, 0, "空隙里的辅助点按不弹出后面卡片的菜单")
        XCTAssertEqual(after.drags, 0, "从空隙开始的拖动不拖后面的卡片")
        XCTAssertEqual(after.buttonTaps, 1, "工具条上的按钮照常响应")
    }
}
