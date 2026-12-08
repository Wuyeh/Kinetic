import SwiftUI

/// One visual style for feature switches. It changes no binding or feature action.
struct CapsuleToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label
            Spacer(minLength: 12)
            CapsuleSwitch(isOn: configuration.$isOn)
        }
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}

enum CapsuleSwitchGeometry {
    static let width: CGFloat = 42
    static let height: CGFloat = 24
    static let thumbWidth: CGFloat = 22
    static let thumbHeight: CGFloat = 20
    static let inset: CGFloat = 2
    static let travel = width - thumbWidth - inset * 2

    static func position(isOn: Bool, translation: CGFloat) -> CGFloat {
        min(travel, max(0, (isOn ? travel : 0) + translation))
    }
    static func value(isOn: Bool, translation: CGFloat) -> Bool {
        position(isOn: isOn, translation: translation) >= travel / 2
    }
}

private struct CapsuleSwitch: View {
    @Binding var isOn: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragPosition: CGFloat?

    private var position: CGFloat { dragPosition ?? (isOn ? CapsuleSwitchGeometry.travel : 0) }
    private var fillProgress: CGFloat { position / CapsuleSwitchGeometry.travel }
    private var transition: Animation? { reduceMotion ? nil : .linear(duration: 0.30) }

    var body: some View {
        Button {
            withAnimation(transition) { isOn.toggle() }
        } label: {
            ZStack(alignment: .leading) {
                Capsule().fill(.regularMaterial)
                // 界面精修（方案 A）：打开时用主题色，与选中、使用中状态一致（原来是系统绿色）。
                Capsule().fill(MainWindowDesignTokens.accent.opacity(fillProgress))
                Capsule().strokeBorder(Color.primary.opacity(0.25), lineWidth: 0.8)
                Capsule().fill(.white)
                    .frame(width: CapsuleSwitchGeometry.thumbWidth, height: CapsuleSwitchGeometry.thumbHeight)
                    .shadow(color: .black.opacity(0.18), radius: 1, y: 1)
                    .offset(x: CapsuleSwitchGeometry.inset + position)
            }
            .frame(width: CapsuleSwitchGeometry.width, height: CapsuleSwitchGeometry.height)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(isEnabled)
        .opacity(isEnabled ? 1 : 0.45)
        .highPriorityGesture(DragGesture(minimumDistance: 2)
            .onChanged { value in
                guard isEnabled else { return }
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    dragPosition = CapsuleSwitchGeometry.position(isOn: isOn, translation: value.translation.width)
                }
            }
            .onEnded { value in
                guard isEnabled else { return }
                withAnimation(transition) {
                    dragPosition = nil
                    isOn = CapsuleSwitchGeometry.value(isOn: isOn, translation: value.translation.width)
                }
            })
        .onChange(of: isEnabled) { enabled in
            if !enabled { dragPosition = nil }
        }
    }
}
