import AppKit
import SwiftUI
import XCTest
@testable import Kinetic

final class WindowCoverageTests: XCTestCase {
    func testUnionDoesNotDoubleCountOverlappingWindows() {
        let screen = CGRect(x: 0, y: 0, width: 100, height: 100)
        let windows = [CGRect(x: 0, y: 0, width: 40, height: 100), CGRect(x: 20, y: 0, width: 40, height: 100)]
        XCTAssertEqual(WindowCoverage.ratio(windows: windows, screen: screen), 0.6, accuracy: 0.000001)
        XCTAssertEqual(WindowCoverage.ratio(windows: windows + windows, screen: screen), 0.6, accuracy: 0.000001)
        XCTAssertEqual(WindowCoverage.ratio(windows: [CGRect(x: 0, y: 0, width: 70, height: 100)], screen: screen), 0.7)
    }
    func testScreenClippingAndSeparateDisplaysWithNegativeOrigin() {
        let first = CGRect(x: -100, y: 0, width: 100, height: 100)
        let second = CGRect(x: 0, y: 0, width: 100, height: 100)
        let windows = [CGRect(x: -120, y: -20, width: 120, height: 140), CGRect(x: 0, y: 0, width: 30, height: 100)]
        XCTAssertEqual(WindowCoverage.ratio(windows: windows, screen: first), 1)
        XCTAssertEqual(WindowCoverage.ratio(windows: windows, screen: second), 0.3)
        XCTAssertEqual(WindowCoverage.ratio(windows: [.null, .infinite, .zero], screen: second), 0)
        XCTAssertEqual(WindowCoverage.ratio(windows: windows, screen: .zero), 0)
    }
    func testOnlyVisibleNormalWindowBoundsAreAcceptedWithoutNamesOrOwners() {
        let frame = CGRect(x: 0, y: 0, width: 70, height: 100)
        let normal: [String: Any] = [kCGWindowLayer as String: 0, kCGWindowAlpha as String: 1,
                                  kCGWindowBounds as String: frame.dictionaryRepresentation]
        var desktop = normal; desktop[kCGWindowLayer as String] = -1
        var hidden = normal; hidden[kCGWindowAlpha as String] = 0
        var menu = normal; menu[kCGWindowLayer as String] = 25
        XCTAssertEqual(WindowCoverage.windows(from: [normal, desktop, hidden, menu, [:]]), [frame])
    }

    @MainActor func testPublicWindowMetadataReturnsBoundsForOurOwnWindow() async throws {
        let window = NSWindow(contentRect: .init(x: 80, y: 80, width: 220, height: 130), styleMask: .titled,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try await Task.sleep(nanoseconds: 100_000_000)
        let info = try XCTUnwrap(CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(window.windowNumber)) as? [[String: Any]])
        let ours = info.filter { ($0[kCGWindowNumber as String] as? NSNumber)?.intValue == window.windowNumber }
        let bounds = WindowCoverage.windows(from: ours)
        XCTAssertEqual(bounds.count, 1, "Bounds are available without screen pixels or an extra permission")
        XCTAssertEqual(bounds.first?.width ?? 0, window.frame.width, accuracy: 1)
        XCTAssertEqual(bounds.first?.height ?? 0, window.frame.height, accuracy: 1)
    }
    func testDefaultMigrationPersistsOnlyNewConditionsAndRetainsExistingChoices() throws {
        let data = try JSONSerialization.data(withJSONObject: ["smartPauseEnabled": false, "pauseOnBatteryPower": true,
                                                               "pauseWhenOccluded": true])
        var state = try JSONDecoder().decode(SettingsState.self, from: data)
        XCTAssertFalse(state.smartPauseEnabled); XCTAssertTrue(state.pauseOnBatteryPower); XCTAssertTrue(state.pauseWhenOccluded)
        XCTAssertTrue(state.pauseWhenWindowCovered); XCTAssertTrue(state.pauseWhenBatteryLow)
        state.pauseWhenWindowCovered = false; state.pauseWhenBatteryLow = false
        XCTAssertEqual(try JSONDecoder().decode(SettingsState.self, from: JSONEncoder().encode(state)), state)
    }
    func testIndependentConditionsAndAlwaysEnabledSafetyRemainSeparate() {
        var settings = SettingsState()
        settings.pauseWhenWindowCovered = false; settings.pauseWhenBatteryLow = false
        var preferences = SmartPausePreferences(settings: settings)
        XCTAssertTrue(preferences.reasons(for: DisplayPauseConditions(windowCoverageRatio: 1)).isEmpty)
        var conditions = SmartPauseConditions(); conditions.batteryLow = true
        XCTAssertTrue(preferences.reasons(for: conditions).isEmpty)
        preferences.smartPause = false; conditions.screenLocked = true
        XCTAssertEqual(preferences.reasons(for: conditions), [.screenLocked])
        conditions.screenLocked = false; conditions.lowPowerMode = true
        XCTAssertEqual(preferences.reasons(for: conditions), [.lowPowerMode], "Original independent power semantics are preserved")
    }
    func testThumbDragCanChooseEitherStateWithoutASecondToggle() {
        XCTAssertTrue(CapsuleSwitchGeometry.value(isOn: false, translation: 12))
        XCTAssertFalse(CapsuleSwitchGeometry.value(isOn: true, translation: -12))
        XCTAssertFalse(CapsuleSwitchGeometry.value(isOn: false, translation: 3))
        XCTAssertTrue(CapsuleSwitchGeometry.value(isOn: true, translation: -3))
        XCTAssertEqual(CapsuleSwitchGeometry.position(isOn: false, translation: -500), 0)
        XCTAssertEqual(CapsuleSwitchGeometry.position(isOn: true, translation: 500), CapsuleSwitchGeometry.travel)
    }

    @MainActor func testActualCapsuleSwitchClickDragAndDisabledBinding() async throws {
        final class Value: ObservableObject { @Published var enabled = false; var changes = 0 }
        struct Sample: View {
            @ObservedObject var value: Value
            var disabled: Bool = false
            var body: some View {
                Toggle("功能", isOn: Binding(get: { value.enabled }, set: { value.enabled = $0; value.changes += 1 }))
                    .toggleStyle(CapsuleToggleStyle()).disabled(disabled).frame(width: 200, height: 50)
            }
        }
        let value = Value()
        let window = NSWindow(contentRect: .init(x: 50, y: 50, width: 200, height: 50), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: Sample(value: value)); window.contentView = host
        window.makeKeyAndOrderFront(nil); host.layoutSubtreeIfNeeded()
        func event(_ type: NSEvent.EventType, x: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: .init(x: x, y: 25), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        func interact(dragTo: CGFloat? = nil) {
            if let dragTo { NSApp.postEvent(event(.leftMouseDragged, x: dragTo), atStart: false) }
            NSApp.postEvent(event(.leftMouseUp, x: dragTo ?? 180), atStart: false)
            window.sendEvent(event(.leftMouseDown, x: 180))
            while let next = NSApp.nextEvent(matching: [.leftMouseDragged,.leftMouseUp], until: Date(), inMode: .default, dequeue: true) {
                window.sendEvent(next)
            }
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        interact(); try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertTrue(value.enabled); XCTAssertEqual(value.changes, 1, "A click toggles once")
        interact(dragTo: 164); try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertFalse(value.enabled); XCTAssertEqual(value.changes, 2, "A left drag turns off without an extra click")
        interact(dragTo: 197); try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertTrue(value.enabled); XCTAssertEqual(value.changes, 3, "A right drag turns on")
        host.rootView = Sample(value: value, disabled: true); host.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 100_000_000)
        interact(); interact(dragTo: 164); try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(value.enabled); XCTAssertEqual(value.changes, 3, "Disabled/protected switches never change")
    }
}
