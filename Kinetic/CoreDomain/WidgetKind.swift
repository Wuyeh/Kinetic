import Foundation

enum WidgetKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case systemOverview, cpu, memory, gpu, network, disk, power, processes, agentSession, aneMemory, weather
    var id: String { rawValue }
    var title: String { NSLocalizedString("widgets.kind." + rawValue, comment: "") }
    var symbol: String {
        switch self {
        case .systemOverview: return "square.grid.2x2"
        case .cpu: return "cpu"
        case .memory, .aneMemory: return "memorychip"
        case .gpu: return "square.3.layers.3d"
        case .network: return "network"
        case .disk: return "internaldrive"
        case .power: return "bolt"
        case .processes: return "list.bullet"
        case .agentSession: return "terminal"
        case .weather: return "cloud.sun"
        }
    }
}
