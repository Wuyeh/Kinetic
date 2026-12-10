import SwiftUI

/// Module 10.1/10.2：主窗口的视觉尺寸。后续纯 UI 视图共用这些值。
enum MainWindowDesignTokens {
    enum Spacing {
        static let micro: CGFloat = 4
        static let small: CGFloat = 8
        static let compact: CGFloat = 12
        static let standard: CGFloat = 16
        static let section: CGFloat = 24
        static let large: CGFloat = 32
    }

    enum Radius {
        static let small: CGFloat = 8
        static let medium: CGFloat = 10
        static let container: CGFloat = 15
    }

    /// 主窗口里的弹窗（新建列表、选择显示器）：与新手引导气泡同一圆角，背后同一层暗色。
    enum Dialog {
        static let radius: CGFloat = 20
        static let dimOpacity: Double = 0.25
    }

    enum Window {
        static let minimumWidth: CGFloat = 900
        static let minimumHeight: CGFloat = 600
        static let defaultWidth: CGFloat = 1180
        static let defaultHeight: CGFloat = 760
    }

    enum Sidebar {
        /// 硬性下限：拖到这里就停止，不会折叠。
        static let minimumWidth: CGFloat = 185
        /// 原来可拖到的最大宽度，视觉比例最好，作为默认宽度。
        static let defaultWidth: CGFloat = 225
        static let maximumWidth: CGFloat = 275
        static let topInset: CGFloat = 70
        static let rowHeight: CGFloat = 38
        static let horizontalInset: CGFloat = 12
        static let itemHorizontalInset: CGFloat = 16
        static let iconSize: CGFloat = 17
        static let iconSlotWidth: CGFloat = 20
        static let iconTextGap: CGFloat = 11
        static let sectionTopInset: CGFloat = 28
    }

    enum Content {
        static let horizontalInset: CGFloat = 30
        static let topInset: CGFloat = 0
        /// 内容区下限，保证固定宽度工具条两侧仍有留白。
        static let minimumWidth: CGFloat = 675
        static let bottomInset: CGFloat = 112
        static let titleBottomGap: CGFloat = 24
    }

    enum Grid {
        /// 网格以外按卡片宽度排版的参考尺寸（搜索框、空状态、欢迎页），保持原值。
        static let minimumCardWidth: CGFloat = 180
        static let idealCardWidth: CGFloat = 220
        static let maximumCardWidth: CGFloat = 250
        /// 用户要求（2026-09-25）：网格中的 Poster 缩小——最小窗口至少 4 列（原来 3 列），
        /// 全屏最多 6 列（原来 5 列）。正方形与模糊延展不变。
        static let minimumPosterWidth: CGFloat = 135
        static let maximumPosterWidth: CGFloat = 210
        static let horizontalGap: CGFloat = 22
        /// A + B 混搭（Wu，2026-12-07）：名称叠在海报上，卡片下方不再有文字，行距与列距相同。
        static let verticalGap: CGFloat = 22
        /// 网格内宽（已扣除左右内容留白）：4 × 210 + 3 × 22。
        static let fourToFiveColumnBreakpoint: CGFloat = 906
        static let columnTransitionDuration: TimeInterval = 0.18
        /// 1.0 Module 11：Poster 统一为 1:1 正方形（`PosterGeometry.aspectRatio`）。
        static let previewAspectRatio: CGFloat = PosterGeometry.aspectRatio
        static let previewTitleGap: CGFloat = 9
        static let titleMetadataGap: CGFloat = 3
    }

    enum Typography {
        /// A + B 混搭（Wu，2026-12-07）：内容页用 B 的大标题。
        static let pageTitle = Font.system(size: 28, weight: .bold)
        /// 名称叠在海报底部：14 semibold；下面一行「类型 · 来源」11。
        static let wallpaperTitle = Font.system(size: 14, weight: .semibold)
        static let cardMetadata = Font.system(size: 11, weight: .regular)
        static let metadata = Font.system(size: 12, weight: .regular)
        static let sidebarItem = Font.system(size: 14, weight: .medium)
        static let sidebarSelectedItem = Font.system(size: 14, weight: .semibold)
        static let sidebarSection = Font.system(size: 12, weight: .semibold)
        static let emptyTitle = Font.system(size: 17, weight: .medium)
        static let emptyDetail = Font.system(size: 13, weight: .regular)
        static let badge = Font.system(size: 11, weight: .medium)
        static let nowPlayingName = Font.system(size: 14, weight: .medium)
    }

    enum FloatingToolbar {
        static let width: CGFloat = 650
        static let height: CGFloat = 56
        static let horizontalInset: CGFloat = 22
        static let iconGap: CGFloat = 14
        static let iconSize: CGFloat = 17
        /// 帧率按钮上的文字（「30 fps」），比图标小一些。
        static let frameRateFontSize: CGFloat = 13
        static let bottomInset: CGFloat = 28
        static let dividerHeight: CGFloat = 26
        static let stopButtonSize: CGFloat = 32
        static let thumbnailSize: CGFloat = 34
        static let nowPlayingMaximumWidth: CGFloat = 247
        static let thumbnailNameGap: CGFloat = 9
        static let rightClusterGap: CGFloat = 14
    }

    enum DisplayTarget {
        static let previewBox = CGSize(width: 156, height: 104)
        static let fallbackAspectRatio: CGFloat = 16.0 / 10.0
        static let inset: CGFloat = 12
        static let gap: CGFloat = 12
        static let maximumWidth: CGFloat = 640
        static let windowMargin: CGFloat = 24
        static let topInset: CGFloat = 12
    }

    enum DisplayPicker {
        static let contentWidth: CGFloat = 324
        static let rowHeight: CGFloat = 40
        static let maximumListHeight: CGFloat = 240
    }

    enum LocalDrag {
        static let holdDuration: Double = 0.30
        static let posterSide: CGFloat = 104
        static let pointerOffset: CGFloat = 12
    }

    /// 界面精修（方案 A，2026-12-07）：设置页与叠加层窗口的分组卡片。
    enum Card {
        static let radius: CGFloat = 12
        static let horizontalInset: CGFloat = 14
        static let verticalInset: CGFloat = 12
        /// 卡片内相邻两行的间距。
        static let rowSpacing: CGFloat = 10
        /// 相邻两张卡片的间距。
        static let groupSpacing: CGFloat = 14
        static let fillOpacity: Double = 0.05
        static let strokeOpacity: Double = 0.08
    }

    static let accent = Color(red: 88.0 / 255.0, green: 191.0 / 255.0, blue: 218.0 / 255.0)
}

/// 方案 A：一组相关设置放进一张卡片。只改外观，不改里面的控件、绑定与顺序。
struct KineticCard<Content: View>: View {
    var spacing: CGFloat = MainWindowDesignTokens.Card.rowSpacing
    @ViewBuilder var content: Content

    var body: some View {
        let tokens = MainWindowDesignTokens.Card.self
        let shape = RoundedRectangle(cornerRadius: tokens.radius, style: .continuous)
        VStack(alignment: .leading, spacing: spacing) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, tokens.horizontalInset)
            .padding(.vertical, tokens.verticalInset)
            .background(shape.fill(Color.primary.opacity(tokens.fillOpacity)))
            .overlay(shape.strokeBorder(Color.primary.opacity(tokens.strokeOpacity), lineWidth: 0.5))
    }
}

/// 卡片里的一行：标题在左，控件靠右。控件自己的标题只留给辅助功能。
struct KineticRow<Control: View>: View {
    let title: Text
    @ViewBuilder var control: Control

    init(_ title: LocalizedStringKey, @ViewBuilder control: () -> Control) {
        self.title = Text(title); self.control = control()
    }
    init(verbatim title: String, @ViewBuilder control: () -> Control) {
        self.title = Text(verbatim: title); self.control = control()
    }

    var body: some View {
        HStack(spacing: 12) {
            title.fixedSize().layoutPriority(1)
            Spacer(minLength: 12)
            control.labelsHidden()
        }
    }
}

extension View {
    /// 设置说明文字：比正文小一号的次要颜色，可换行。
    func kineticNote() -> some View {
        font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
    /// 叠加层设置窗口的内容：卡片之间的间距与窗口留白统一。
    func kineticOverlayPage() -> some View {
        frame(maxWidth: .infinity, alignment: .topLeading).padding(20)
    }
    /// 搜索框（资料库搜索页与 Workshop）：放大镜 + 无边框输入框，放在一条浅色胶囊里。
    /// 只是外观；焦点、提交与绑定仍由调用处的 TextField 自己处理。
    func kineticSearchField() -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                .accessibilityHidden(true)
            self.textFieldStyle(.plain).font(.system(size: 14))
        }
        .padding(.horizontal, 12).frame(height: 34)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))
    }
    /// 卡片外的说明，左右与卡片里的文字对齐。
    func kineticCardFootnote() -> some View {
        kineticNote().padding(.horizontal, MainWindowDesignTokens.Card.horizontalInset)
    }
}

/// 1.0 Module 10（规格 4）：「本地」使用用户确定的小房子图标：#58BFDA、细线、无背景。
/// 侧栏「本地」与之后 Steam 下载完成时的「进入本地资料库」目标（House Target，Module 15）共用这一个图形。
enum LocalLibraryIcon {
    static let symbolName = "house"
    static let color = MainWindowDesignTokens.accent
}
