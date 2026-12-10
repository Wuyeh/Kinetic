import AppKit
import SwiftUI
import SystemConfiguration

private typealias Tokens = MainWindowDesignTokens

/// R4 第 11 节：Display Bubble 的一行（显示器名称、当前壁纸 / 播放状态、是否为受控显示器）。
struct FloatingBarDisplayRow: Identifiable, Equatable {
    let id: DisplayID
    let name: String
    let detail: String
    let isControlled: Bool

    init(id: DisplayID, name: String, detail: String, isControlled: Bool) {
        self.id = id
        self.name = name
        self.detail = detail
        self.isControlled = isControlled
    }

    init(item: DisplayTargetItem, state: WallpaperRuntimeState, isControlled: Bool) {
        id = item.id
        name = item.name
        let status = FloatingBarDisplayRow.statusText(state.playbackState)
        detail = item.wallpaperName.map { "\($0) · \(status)" } ?? status
        self.isControlled = isControlled
    }

    static func statusText(_ state: PlaybackState) -> String {
        NSLocalizedString("floatingBar.status.\(state.rawValue)", comment: "")
    }
}

/// 从 Floating Bar 的显示器图标上方弹出（系统 Popover：Liquid Glass、大圆角、指向图标的箭头）。
/// 只选择 Floating Bar 控制哪一台显示器，不更换壁纸、不改变显示器分配。
struct FloatingBarDisplayBubble: View {
    /// 系统设置中的电脑名称（例如「Wu 的 MacBook Pro」）；不做网络查询。
    static let computerName: String? = SCDynamicStoreCopyComputerName(nil, nil) as String?

    let hostName: String
    let status: String
    let rows: [FloatingBarDisplayRow]
    let onSelect: (DisplayID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(hostName.uppercased())
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(status)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
            }
            .padding(.horizontal, Tokens.Spacing.small)
            .padding(.bottom, Tokens.Spacing.small)
            .accessibilityElement(children: .combine)

            Divider().opacity(0.6)
                .padding(.bottom, Tokens.Spacing.micro)

            ForEach(rows) { row in
                FloatingBarDisplayRowButton(row: row) { onSelect(row.id) }
            }
        }
        .padding(Tokens.Spacing.compact)
        .frame(width: 270)
    }
}

private struct FloatingBarDisplayRowButton: View {
    let row: FloatingBarDisplayRow
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.small) {
                // 规格：勾号只用系统黑 / 白 / 灰，不用绿色。
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.primary)
                    .opacity(row.isControlled ? 1 : 0)
                    .frame(width: 14)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.name)
                        .font(.system(size: 13))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(row.detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Tokens.Spacing.small)
            .padding(.vertical, 6)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(isHovered ? 0.08 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(row.isControlled ? .isSelected : [])
        .accessibilityLabel(Text("\(row.name)，\(row.detail)"))
    }
}

/// Floating Bar 中间的海报和壁纸名称作为按钮（用户要求 2026-12-10）：点按弹出显示器控制页。
/// 悬停时在名称后面画一层浅色圆角底，提示可以点。
struct FloatingBarNowPlayingButton<Content: View>: View {
    let action: () -> Void
    let content: Content
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            content
                .padding(.horizontal, Tokens.Spacing.small)
                .padding(.vertical, 4)
                .background {
                    RoundedRectangle(cornerRadius: Tokens.Radius.medium, style: .continuous)
                        .fill(Color.primary.opacity(isHovered ? 0.08 : 0))
                }
                .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.medium, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

/// 悬浮工具条的背景：只用系统 Liquid Glass 本身（用户要求 2026-12-08，参照 Apple Music 的迷你播放条）：
/// 背后的内容模糊后仍看得见，边缘有系统的折射与高光。不再在玻璃下垫材质或底色——
/// 那样会把玻璃变成不透明的一块，也盖掉边缘的折射。macOS 26 之前退回系统材质。
/// 「降低透明度」「增强对比度」由系统玻璃自己处理。
///
/// 用户随后要求「再透一点点」，取这一版（玻璃整层画出）和最初版本（整块背景 × 0.5）的中间值：
/// 玻璃背景整体 × 0.75，图标不受影响。
struct FloatingBarBackground: View {
    /// 玻璃背景的整体不透明度（1 = 完整的系统玻璃，最初版本是 0.5）。
    static let opacity: Double = 0.75

    var body: some View {
        Capsule().fill(Color.clear)
            .kineticGlass(in: Capsule())
            .compositingGroup()
            .opacity(Self.opacity)
            .overlay { FloatingBarEdges() }
            .allowsHitTesting(false)
            .background { FloatingBarContentBlocker() }
    }
}

/// 用户要求（2026-12-10）：整条 Floating Bar 挡住它后面的内容。按钮之间的空隙以前会把悬停、点按、
/// 辅助点按和拖动漏给下面的壁纸卡片（卡片抬起并开始预览、被选中、双击应用、弹出卡片菜单、长按拖到显示器）。
/// 这里是一块看不见、但接收点按的胶囊：空隙里的事件停在工具条上，什么也不做；工具条上的按钮在它上面，照常响应。
/// 滚动例外（用户选择保留，2026-12-10）：在工具条的空隙上滚动，仍然滚动后面的列表。
private struct FloatingBarContentBlocker: View {
    var body: some View {
        ZStack {
            Color.clear
                .contentShape(Capsule())
                .onTapGesture {}
            FloatingBarScrollPassThrough()
        }
        .accessibilityHidden(true)
    }
}

/// 用户要求（2026-12-10）：Floating Bar 整条挡住后面的内容，悬停也一样——鼠标在工具条上时，后面的壁纸卡片
/// 不抬起、不开始预览。SwiftUI 的悬停按卡片自己的范围判断，不看上面有没有盖着别的视图，所以卡片自己排除
/// 工具条盖住的那一块：主窗口把工具条的位置（全局坐标）放进环境，卡片用连续悬停拿到鼠标位置来判断。
enum FloatingBarHoverShield {
    /// 工具条的胶囊是否盖住这个点（全局坐标）。
    static func covers(_ point: CGPoint, bar: CGRect?) -> Bool {
        guard let bar, !bar.isEmpty, bar.contains(point) else { return false }
        let radius = min(bar.width, bar.height) / 2
        if point.x >= bar.minX + radius && point.x <= bar.maxX - radius { return true }
        let centerX = point.x < bar.midX ? bar.minX + radius : bar.maxX - radius
        return hypot(point.x - centerX, point.y - bar.midY) <= radius
    }

    /// 卡片是否处于悬停：鼠标在卡片上，并且没有被工具条盖住。
    static func isHovering(_ phase: HoverPhase, bar: CGRect?) -> Bool {
        if case .active(let location) = phase { return !covers(location, bar: bar) }
        return false
    }
}

private struct FloatingBarFrameEnvironmentKey: EnvironmentKey { static let defaultValue: CGRect? = nil }
extension EnvironmentValues {
    /// 主窗口里 Floating Bar 胶囊的位置（全局坐标）；没有工具条时为 nil。
    var floatingBarFrame: CGRect? {
        get { self[FloatingBarFrameEnvironmentKey.self] }
        set { self[FloatingBarFrameEnvironmentKey.self] = newValue }
    }
}

/// 量出 Floating Bar 胶囊的位置，交给主窗口。
struct FloatingBarFramePreferenceKey: PreferenceKey {
    static var defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) { value = nextValue() ?? value }
}

/// 只接收滚轮 / 触控板滚动：把它交给工具条后面的滚动视图。其余事件（点按、辅助点按、拖动、鼠标移动）
/// 在命中测试里直接放过，落到下面那块胶囊上，被挡住。
struct FloatingBarScrollPassThrough: NSViewRepresentable {
    func makeNSView(context: Context) -> PassThroughView { PassThroughView() }
    func updateNSView(_ view: PassThroughView, context: Context) {}

    final class PassThroughView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard NSApp.currentEvent?.type == .scrollWheel else { return nil }
            return super.hitTest(point)
        }

        override func scrollWheel(with event: NSEvent) {
            Self.scrollView(under: event.locationInWindow, in: window, excluding: self)?.scrollWheel(with: event)
        }

        /// 窗口里包含这个点、排在最前面的滚动视图（工具条自己里面没有滚动视图）。
        static func scrollView(under point: NSPoint, in window: NSWindow?, excluding shield: NSView) -> NSScrollView? {
            guard let root = window?.contentView else { return nil }
            var found: NSScrollView?
            func visit(_ view: NSView) {
                guard view !== shield, !view.isHidden else { return }
                if let scroll = view as? NSScrollView, scroll.convert(scroll.bounds, to: nil).contains(point) { found = scroll }
                view.subviews.forEach(visit)
            }
            visit(root)
            return found
        }
    }
}

/// 胶囊边缘（用户要求 2026-12-08）：上下边缘白色高光，两侧圆角黑色阴影，像玻璃边缘的折射。
/// 画在透明度调整之外，不随玻璃一起变淡。
private struct FloatingBarEdges: View {
    /// 两端阴影在宽度方向上占的比例：大约是圆角的范围（650 pt 宽、56 pt 高）。
    private static let endFraction: CGFloat = 0.06

    var body: some View {
        ZStack {
            // 上下高光：顶边最亮，底边稍弱，中间不画。
            Capsule()
                .strokeBorder(LinearGradient(stops: [
                    .init(color: .white.opacity(0.75), location: 0),
                    .init(color: .white.opacity(0), location: 0.32),
                    .init(color: .white.opacity(0), location: 0.68),
                    .init(color: .white.opacity(0.45), location: 1),
                ], startPoint: .top, endPoint: .bottom), lineWidth: 1)
            // 两端阴影：只在左右圆角处，向内柔和淡出。
            Capsule()
                .strokeBorder(LinearGradient(stops: [
                    .init(color: .black.opacity(0.35), location: 0),
                    .init(color: .black.opacity(0), location: Self.endFraction),
                    .init(color: .black.opacity(0), location: 1 - Self.endFraction),
                    .init(color: .black.opacity(0.35), location: 1),
                ], startPoint: .leading, endPoint: .trailing), lineWidth: 1.5)
                // 用户 2026-12-08：原来 3 pt / 模糊 1.5 太厚，减半。
                .blur(radius: 0.75)
                .clipShape(Capsule())
        }
        .accessibilityHidden(true)
    }
}
