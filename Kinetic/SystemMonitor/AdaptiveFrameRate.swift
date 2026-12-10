import Combine
import Foundation

/// Module 51：自适应帧率。使用电池、低电量模式或系统温度偏高（serious 及以上）时，桌面场景壁纸的帧率减半（不低于 15）、
/// 网页壁纸的脚本动画限制到 30 帧；条件解除后恢复。只读公开的系统状态（智能暂停监视器与 ProcessInfo），
/// 不改变暂停意图：电池 / 低电量时暂停等规则照旧优先。视频壁纸不变。
@MainActor
final class AdaptiveFrameRateController: ObservableObject {
    enum Reason: Equatable, Sendable {
        case lowPowerMode, battery, thermal, energySaving
        var title: String {
            switch self {
            case .lowPowerMode: return String(localized: "低电量模式")
            case .battery: return String(localized: "使用电池")
            case .thermal: return String(localized: "机器温度偏高")
            case .energySaving: return String(localized: "节能模式")
            }
        }
    }

    static let sceneFramesPerSecond = 15
    static let webFramesPerSecond = 30

    /// Why frame rates are lowered right now; nil means full rate.
    @Published private(set) var reason: Reason?
    private let apply: @MainActor (Bool) -> Void
    private let thermalState: () -> ProcessInfo.ThermalState
    private var enabled: Bool
    private var mode: PerformanceMode
    private var conditions = SmartPauseConditions()
    private var subscriptions = Set<AnyCancellable>()
    private var thermalObserver: NSObjectProtocol?
    private var thermalRecovery: Task<Void, Never>?
    private var thermalThrottleHeld = false
    private let thermalRecoveryNanoseconds: UInt64

    /// `apply(true)` lowers every scene and web wallpaper; `apply(false)` restores them.
    init(settings: SettingsStore, monitor: SmartPauseMonitor?,
         thermalState: @escaping () -> ProcessInfo.ThermalState = { ProcessInfo.processInfo.thermalState },
         thermalRecoveryNanoseconds: UInt64 = 30_000_000_000,
         apply: @escaping @MainActor (Bool) -> Void = AdaptiveFrameRateController.applyToRenderers) {
        self.apply = apply
        self.thermalState = thermalState
        self.thermalRecoveryNanoseconds = thermalRecoveryNanoseconds
        enabled = settings.state.adaptiveFrameRateEnabled
        mode = settings.state.performanceMode
        settings.$state.dropFirst().sink { [weak self] value in
            guard let self, self.enabled != value.adaptiveFrameRateEnabled || self.mode != value.performanceMode else { return }
            self.enabled = value.adaptiveFrameRateEnabled; self.mode = value.performanceMode; self.update()
        }.store(in: &subscriptions)
        monitor?.$conditions.sink { [weak self] value in self?.conditions = value; self?.update() }.store(in: &subscriptions)
        thermalObserver = NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification,
                                                                 object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        update()
    }

    deinit {
        thermalRecovery?.cancel()
        if let thermalObserver { NotificationCenter.default.removeObserver(thermalObserver) }
    }

    static func reason(enabled: Bool, conditions: SmartPauseConditions, thermal: ProcessInfo.ThermalState,
                       mode: PerformanceMode = .automatic) -> Reason? {
        if mode == .energySaving { return .energySaving }
        if mode == .highQuality {
            return thermal == .serious || thermal == .critical ? .thermal : nil
        }
        guard enabled else { return nil }
        if conditions.lowPowerMode { return .lowPowerMode }
        if conditions.onBatteryPower { return .battery }
        if thermal == .serious || thermal == .critical { return .thermal }
        return nil
    }

    func update() {
        let thermal = thermalState()
        if thermal == .serious || thermal == .critical {
            thermalThrottleHeld = true; thermalRecovery?.cancel(); thermalRecovery = nil
        } else if thermalThrottleHeld && thermalRecovery == nil {
            let delay = thermalRecoveryNanoseconds
            thermalRecovery = Task { @MainActor [weak self] in
                do { try await Task.sleep(nanoseconds: delay) } catch { return }
                guard let self else { return }
                self.thermalRecovery = nil; self.thermalThrottleHeld = false
                self.update()
            }
        }
        let next = Self.reason(enabled: enabled, conditions: conditions,
                               thermal: thermalThrottleHeld ? .serious : thermal, mode: mode)
        let changed = (next != nil) != (reason != nil)
        if next != reason { reason = next }
        if changed { apply(next != nil) }
    }

    func shutdown() {
        thermalRecovery?.cancel(); thermalRecovery = nil; thermalThrottleHeld = false
        subscriptions.removeAll()
        if let thermalObserver { NotificationCenter.default.removeObserver(thermalObserver) }
        thermalObserver = nil
        if reason != nil { reason = nil; apply(false) }
    }

    static func applyToRenderers(_ throttled: Bool) {
        SceneRenderer.applyAdaptiveFrameRateThrottle(throttled)
        WebRenderer.applyAdaptiveFrameRateLimit(throttled ? webFramesPerSecond : nil)
    }
}
