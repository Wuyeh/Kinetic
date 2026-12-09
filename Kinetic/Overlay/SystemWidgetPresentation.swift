import Foundation

enum SystemWidgetPresentation {
    static let kinds: [WidgetKind] = [.systemOverview, .cpu, .memory, .gpu, .network, .disk, .power, .processes, .aneMemory]
    /// Unsupported-only boards do not start the CPU/network sampler just to show an explanation.
    static let sampledKinds: Set<WidgetKind> = [.systemOverview, .cpu, .memory, .network, .disk, .power]
    private static func row(_ key: String, _ value: String) -> WidgetDataRow { .init(key: "systemWidget." + key, value: value) }
    private static func missing<T>(_ metric: SystemMetric<T>, note: String = "") -> WidgetDataPresentation {
        if case .unavailable(let reason) = metric { return WidgetDataFormat.unavailable(reason, note: note) }
        return WidgetDataFormat.unavailable(.readFailed, note: note)
    }
    static func make(kind: WidgetKind, snapshot: SystemMetricsSnapshot) -> WidgetDataPresentation {
        let text = WidgetDataFormat.text, bytes = WidgetDataFormat.bytes
        switch kind {
        case .cpu, .systemOverview:
            guard let cpu = snapshot.cpu.value, cpu.utilizationPercent.isFinite, (0...100).contains(cpu.utilizationPercent) else { return missing(snapshot.cpu) }
            var result = WidgetDataPresentation(caption: text("systemWidget.cpuUsage"),
                value: WidgetDataFormat.number(cpu.utilizationPercent) + "%", fraction: cpu.utilizationPercent / 100,
                rows: [row("logicalCPUs", String(cpu.logicalProcessorCount))])
            if kind == .systemOverview {
                result.rows = [row("freeMemory", snapshot.memory.value.map { bytes($0.freeBytes) } ?? text("widgetData.unavailable")),
                    row("networkDown", snapshot.network.value.map { WidgetDataFormat.rate($0.receivedBytesPerSecond) } ?? text("widgetData.unavailable")),
                    row("networkUp", snapshot.network.value.map { WidgetDataFormat.rate($0.sentBytesPerSecond) } ?? text("widgetData.unavailable")),
                    row("diskAvailable", snapshot.disk.value.map { bytes($0.availableBytes) } ?? text("widgetData.unavailable")),
                    row("powerSource", snapshot.power.value.map { text("systemWidget.power." + $0.source.rawValue) } ?? text("widgetData.unavailable")),
                    row("gpu", snapshot.gpuUtilizationPercent.value.map { WidgetDataFormat.number($0) + "%" } ?? text("widgetData.unavailable")),
                    row("thermal", thermal(snapshot.thermal)),
                    row("temperature", snapshot.temperatureCelsius.value.map { WidgetDataFormat.number($0) + " °C" } ?? text("widgetData.unavailable")),
                    row("fan", snapshot.fanRevolutionsPerMinute.value.map { $0.map { WidgetDataFormat.number($0, decimals: 0) }.joined(separator: " / ") + " RPM" } ?? text("widgetData.unavailable"))]
            }
            return result
        case .memory:
            guard let memory = snapshot.memory.value else { return missing(snapshot.memory) }
            return .init(caption: text("systemWidget.freeMemory"), value: bytes(memory.freeBytes),
                rows: [row("physicalMemory", bytes(memory.physicalBytes)), row("compressed", bytes(memory.compressedBytes)),
                    row("active", bytes(memory.activeBytes)), row("inactive", bytes(memory.inactiveBytes)),
                    row("wired", bytes(memory.wiredBytes)), row("speculative", bytes(memory.speculativeBytes))],
                note: text("systemWidget.memoryNote"))
        case .gpu:
            if let value = snapshot.gpuUtilizationPercent.value, value.isFinite, (0...100).contains(value) {
                return .init(caption: text("systemWidget.gpu"), value: WidgetDataFormat.number(value) + "%", fraction: value / 100)
            }
            return WidgetDataFormat.unavailable(.unsupported, note: text("systemWidget.gpuNote"))
        case .network:
            guard let network = snapshot.network.value else { return missing(snapshot.network) }
            return .init(caption: text("systemWidget.networkDown"), value: WidgetDataFormat.rate(network.receivedBytesPerSecond),
                rows: [row("networkUp", WidgetDataFormat.rate(network.sentBytesPerSecond)), row("interfaces", String(network.interfaceCount))],
                note: text("systemWidget.networkNote"))
        case .disk:
            guard let disk = snapshot.disk.value else { return missing(snapshot.disk) }
            return .init(caption: text("systemWidget.diskAvailable"), value: bytes(disk.availableBytes),
                fraction: disk.totalBytes > 0 ? Double(disk.availableBytes) / Double(disk.totalBytes) : nil,
                rows: [row("diskTotal", bytes(disk.totalBytes)), row("diskRead", disk.readBytesPerSecond.value.map(WidgetDataFormat.rate) ?? text("widgetData.unavailable")),
                    row("diskWrite", disk.writtenBytesPerSecond.value.map(WidgetDataFormat.rate) ?? text("widgetData.unavailable"))],
                note: text("systemWidget.diskNote"))
        case .power:
            guard let power = snapshot.power.value else { return missing(snapshot.power) }
            let source = text("systemWidget.power." + power.source.rawValue)
            var result = WidgetDataPresentation(caption: source, value: source,
                rows: [row("lowPower", text(power.isLowPowerModeEnabled ? "systemWidget.on" : "systemWidget.off")), row("thermal", thermal(snapshot.thermal))])
            if let battery = power.battery.value {
                result.value = WidgetDataFormat.number(battery.chargePercent, decimals: 0) + "%"
                result.fraction = battery.chargePercent / 100
                if battery.isCharging { result.caption += " · " + text("systemWidget.charging") }
            } else if case .unavailable(let reason) = power.battery, reason != .notPresent {
                result.rows.insert(row("battery", text("widgetData.status." + reason.rawValue)), at: 0)
            }
            return result
        case .processes:
            return WidgetDataFormat.unavailable(.unsupported, note: text("systemWidget.processesNote"))
        case .aneMemory:
            return WidgetDataFormat.unavailable(.unsupported, note: text("systemWidget.aneNote"))
        case .weather, .agentSession:
            return WidgetDataFormat.unavailable(.unsupported)
        }
    }
    private static func thermal(_ metric: SystemMetric<SystemThermalLevel>) -> String {
        metric.value.map { WidgetDataFormat.text("systemWidget.thermal." + $0.rawValue) } ?? WidgetDataFormat.text("widgetData.unavailable")
    }
}
