import SwiftUI

/// iOS 視覺：與 macOS 同一套品牌色（寶藍→天藍、薰衣草），走 iOS 26／27 的做法——
/// 內容層是實心、安靜的卡片；Liquid Glass 只給控制層（tab bar、按鈕）；顏色與光交給花朵。
enum Aurora {
    static let royalBlue = Color("AccentColor")
    static let skyBlue = Color(red: 0.24, green: 0.66, blue: 1.0)
    static let violet = Color(red: 0.68, green: 0.60, blue: 0.95)       // 薰衣草（改寫）
    static let mint = Color(red: 0.42, green: 0.75, blue: 0.52)

    /// 全域底：冰藍／深藍實色，加一道很淡的藍光（花朵所在的上半部）。靜態、不模糊、不動畫。
    struct Backdrop: View {
        @Environment(\.colorScheme) private var scheme
        var body: some View {
            let dark = scheme == .dark
            ZStack {
                dark ? Color(red: 0.033, green: 0.060, blue: 0.14) : Color(red: 0.946, green: 0.965, blue: 1)
                RadialGradient(colors: [Aurora.royalBlue.opacity(dark ? 0.18 : 0.12), .clear],
                               center: UnitPoint(x: 0.5, y: 0.30), startRadius: 0, endRadius: 420)
            }
            .ignoresSafeArea()
        }
    }

    /// 卡片底色：淡色＝白、深色＝海軍藍（對齊 iOS grouped 儲存格，不透明、不描邊）。
    static func cardFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.08, green: 0.12, blue: 0.22) : .white
    }
}

extension View {
    /// 控制層玻璃（浮在內容上的小元件）：iOS 26 Liquid Glass；以下 material。
    @ViewBuilder
    func auroraGlass(cornerRadius: CGFloat = 20, tint: Color? = nil, interactive: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(iOS 26.0, *) {
            let glass: Glass = (tint.map { Glass.regular.tint($0) } ?? .regular).interactive(interactive)
            self.glassEffect(glass, in: shape)
        } else {
            self.background(.regularMaterial, in: shape)
        }
    }

    /// iPad／寬視窗：清單與表單收在可讀寬度置中（Apple 自家 iPad app 的做法），
    /// 不讓一列拉滿 1,300 pt。iPhone（compact 寬度）完全不動。
    func readableContentWidth(_ maxWidth: CGFloat = 720) -> some View {
        modifier(ReadableContentWidth(maxWidth: maxWidth))
    }

    /// 內容卡片：實心、不描邊、連續圓角。
    func auroraCard(cornerRadius: CGFloat = 22, padding: CGFloat = 16) -> some View {
        modifier(AuroraCard(cornerRadius: cornerRadius, padding: padding))
    }

    @ViewBuilder
    func auroraProminentButton() -> some View {
        if #available(iOS 26.0, *) {
            self.buttonStyle(.glassProminent)
        } else {
            self.buttonStyle(.borderedProminent)
        }
    }

    @ViewBuilder
    func auroraGlassButton() -> some View {
        if #available(iOS 26.0, *) {
            self.buttonStyle(.glass)
        } else {
            self.buttonStyle(.bordered)
        }
    }
}

struct ReadableContentWidth: ViewModifier {
    var maxWidth: CGFloat
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var metrics = Metrics()

    private struct Metrics: Equatable {
        var width: CGFloat = 0
        var leadingSafeArea: CGFloat = 0
        var trailingSafeArea: CGFloat = 0
    }

    func body(content: Content) -> some View {
        // 量的是含安全區的總寬度與左右安全區（Duo 內螢幕橫放時右側時鐘與分頁列屬系統安全區，
        // 不能只算總寬度再左右平分，否則 contentMargins 會覆蓋右側安全區導致最上方的卡片右緣被切平）。
        let safeWidth = max(0, metrics.width - metrics.leadingSafeArea - metrics.trailingSafeArea)
        let extra = (safeWidth - maxWidth) / 2
        let active = sizeClass == .regular && extra >= 24
        let leadingMargin: CGFloat? = active ? metrics.leadingSafeArea + extra : nil
        let trailingMargin: CGFloat? = active ? metrics.trailingSafeArea + extra : nil
        content
            .contentMargins(.leading, leadingMargin, for: .scrollContent)
            .contentMargins(.trailing, trailingMargin, for: .scrollContent)
            .background {
                Color.clear
                    .ignoresSafeArea()
                    .onGeometryChange(for: Metrics.self) { proxy in
                        Metrics(
                            width: proxy.size.width,
                            leadingSafeArea: proxy.safeAreaInsets.leading,
                            trailingSafeArea: proxy.safeAreaInsets.trailing
                        )
                    } action: { newValue in
                        metrics = newValue
                    }
            }
    }
}

struct AuroraCard: ViewModifier {
    var cornerRadius: CGFloat
    var padding: CGFloat
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(Aurora.cardFill(scheme)))
    }
}

/// 主畫面與開麥克風頁直接使用鍵盤的花瓣。只有正在聽的畫面才讀取音量。
struct LiveBloom: View {
    var listening: Bool
    var editing = false
    var level: () -> Float?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var energy: Float = 0

    var body: some View {
        let active = listening && scenePhase == .active
        Petals(energy: active ? energy : 0, editing: editing, reduceMotion: reduceMotion)
            .accessibilityHidden(true)
            .task(id: active) {
                energy = 0
                guard active else { return }
                var normalizer = VoiceLevel.Normalizer()
                let dt: Float = 1 / 30
                #if DEBUG
                let demo = UserDefaults.standard.bool(forKey: "utuvo.type.ios.orbDemo")
                let start = CACurrentMediaTime()
                #endif
                while !Task.isCancelled {
                    var target = level().map { normalizer.energy(dbfs: $0, dt: dt) } ?? 0
                    #if DEBUG
                    if demo { target = OrbView.syntheticEnergy(CACurrentMediaTime() - start) }
                    #endif
                    let next = VoiceLevel.bloomEnergy(energy, toward: target, dt: dt)
                    energy = next < 0.002 ? 0 : next
                    try? await Task.sleep(for: .milliseconds(33))
                }
            }
    }

    private struct Petals: UIViewRepresentable {
        let energy: Float
        let editing: Bool
        let reduceMotion: Bool

        func makeUIView(context: Context) -> VoiceBloomView { VoiceBloomView() }
        func updateUIView(_ view: VoiceBloomView, context: Context) {
            view.isEditingSelection = editing
            view.display(energy: energy, reduceMotion: reduceMotion)
        }
    }
}

/// 按下花朵：稍微縮、放開彈回（系統 spring），不疊任何亮面。
struct BloomPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.spring(response: 0.28, dampingFraction: 0.62), value: configuration.isPressed)
    }
}
