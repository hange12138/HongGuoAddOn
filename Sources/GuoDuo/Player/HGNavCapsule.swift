import SwiftUI
import UIKit

// 播放页菜单：照 DouDuo 概念模式的「下胶囊」搬过来——
// 右下（或左下）一根竖玻璃胶囊，按住滑动有放大镜，「更多」就地弹出漫画对话框面板；
// 胶囊颜色、靠左 / 靠右在设置里改。点赞 / 评论 / 收藏放到底部一排（TikTok 摆法）。

enum HGNavMetrics {
    static let width: CGFloat = 50
    static let edge: CGFloat = 6
    static let itemHeight: CGFloat = 36
    static let padding: CGFloat = 4
    /// 黑色档的玻璃着色浓度（DouDuo DYConceptMetrics.navTint）
    static let blackTint: Double = 0.45
    /// 设置「菜单栏位置」：胶囊靠左
    static let leftKey = "hg.player.capsuleLeft.v1"
    static func height(items: Int) -> CGFloat { itemHeight * CGFloat(items) + padding * 2 }
}

// MARK: - 胶囊颜色（DouDuo DYNavTint）

enum DYNavTint: String, CaseIterable, Identifiable {
    case black, clear, rainbow, white, gray, red, orange, yellow, green, mint, blue, indigo, purple, pink, custom
    var id: String { rawValue }

    static let key = "hg.player.navTint.v1"
    static let customKey = "hg.player.navTintCustom.v1"
    static let defaultCustom = "#3A7BFF"

    var title: String {
        switch self {
        case .black: "黑色"
        case .clear: "透明"
        case .rainbow: "彩虹"
        case .white: "白色"
        case .gray: "灰色"
        case .red: "红色"
        case .orange: "橙色"
        case .yellow: "黄色"
        case .green: "绿色"
        case .mint: "薄荷"
        case .blue: "蓝色"
        case .indigo: "靛蓝"
        case .purple: "紫色"
        case .pink: "粉色"
        case .custom: "自定义"
        }
    }

    func solid(custom: String) -> Color? {
        switch self {
        case .black: Color.black
        case .clear, .rainbow: nil
        case .white: Color(uiColor: .white)
        case .gray: Color(uiColor: .systemGray)
        case .red: Color(uiColor: .systemRed)
        case .orange: Color(uiColor: .systemOrange)
        case .yellow: Color(uiColor: .systemYellow)
        case .green: Color(uiColor: .systemGreen)
        case .mint: Color(uiColor: .systemMint)
        case .blue: Color(uiColor: .systemBlue)
        case .indigo: Color(uiColor: .systemIndigo)
        case .purple: Color(uiColor: .systemPurple)
        case .pink: Color(uiColor: .systemPink)
        case .custom: Self.color(hex: custom) ?? Color(uiColor: .systemBlue)
        }
    }

    var tintOpacity: Double {
        switch self {
        case .black: HGNavMetrics.blackTint
        case .white: 0.7
        default: 0.6
        }
    }

    static let rainbowColors: [Color] = [
        Color(uiColor: .systemRed), Color(uiColor: .systemOrange), Color(uiColor: .systemYellow),
        Color(uiColor: .systemGreen), Color(uiColor: .systemBlue), Color(uiColor: .systemPurple),
    ]

    func prefersDarkGlyph(custom: String) -> Bool {
        switch self {
        case .white, .yellow: return true
        case .custom:
            guard let c = Self.rgb(hex: custom) else { return false }
            return 0.299 * c.r + 0.587 * c.g + 0.114 * c.b > 0.7
        default: return false
        }
    }

    func needsOutline(custom: String) -> Bool {
        switch self {
        case .black: return true
        case .custom:
            guard let c = Self.rgb(hex: custom) else { return false }
            return 0.299 * c.r + 0.587 * c.g + 0.114 * c.b < 0.25
        default: return false
        }
    }

    static func rgb(hex: String) -> (r: Double, g: Double, b: Double)? {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        return (Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
    }

    static func color(hex: String) -> Color? {
        rgb(hex: hex).map { Color(uiColor: UIColor(red: $0.r, green: $0.g, blue: $0.b, alpha: 1)) }
    }

    static func hex(_ color: Color) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        func c(_ x: CGFloat) -> Int { Int((min(max(x, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", c(r), c(g), c(b))
    }
}

/// 胶囊玻璃底：按颜色设置着色（默认透明，本身就是液态玻璃）
struct DYNavTintGlass: ViewModifier {
    @AppStorage(DYNavTint.key) private var raw = DYNavTint.clear.rawValue
    @AppStorage(DYNavTint.customKey) private var custom = DYNavTint.defaultCustom

    func body(content: Content) -> some View {
        let t = DYNavTint(rawValue: raw) ?? .clear
        switch t {
        case .clear:
            content.ddMediaGlassCapsule()
        case .rainbow:
            content
                .background(LinearGradient(colors: DYNavTint.rainbowColors, startPoint: .top, endPoint: .bottom)
                    .opacity(0.55), in: Capsule())
                .hgTintedGlass(nil, in: Capsule())
        default:
            let outline = t.needsOutline(custom: custom)
            content
                .hgTintedGlass((t.solid(custom: custom) ?? .black).opacity(t.tintOpacity), in: Capsule())
                .overlay { if outline { Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75) } }
                .shadow(color: Color.white.opacity(outline ? 0.12 : 0), radius: 6)
        }
    }
}

extension View {
    /// 着色玻璃：iOS 26 液态玻璃；老系统退到材质 + 颜色
    @ViewBuilder func hgTintedGlass<S: Shape>(_ tint: Color?, in shape: S) -> some View {
        if #available(iOS 26.0, *) {
            if let tint { self.glassEffect(.regular.tint(tint), in: shape) } else { self.glassEffect(.regular, in: shape) }
        } else {
            self.background { shape.fill(.ultraThinMaterial).overlay(shape.fill(tint ?? .clear)) }
        }
    }
}

/// 设置 → 菜单胶囊颜色（DouDuo DYNavTintScreen）
struct DYNavTintScreen: View {
    @AppStorage(DYNavTint.key) private var raw = DYNavTint.clear.rawValue
    @AppStorage(DYNavTint.customKey) private var custom = DYNavTint.defaultCustom
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 5)

    var body: some View {
        List {
            Section {
                HStack { Spacer(); preview; Spacer() }
                    .listRowBackground(Color.clear)
            }
            Section {
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(DYNavTint.allCases.filter { $0 != .custom }) { t in swatch(t) }
                }
                .padding(.vertical, 8)
            } header: { Text("颜色") }
            .listRowBackground(HGTheme.groupedRow)
            Section {
                ColorPicker(selection: Binding(
                    get: { DYNavTint.color(hex: custom) ?? Color(uiColor: .systemBlue) },
                    set: { custom = DYNavTint.hex($0); raw = DYNavTint.custom.rawValue }),
                            supportsOpacity: false) {
                    HStack(spacing: 10) {
                        Text("自定义颜色")
                        if raw == DYNavTint.custom.rawValue {
                            Image(systemName: "checkmark").font(.footnote.weight(.bold)).foregroundStyle(.tint)
                        }
                    }
                }
                .accessibilityIdentifier("hg.settings.navTint.custom")
            } footer: {
                Text("浅色底（白、黄、浅色自定义）时图标自动换成深色。")
            }
            .listRowBackground(HGTheme.groupedRow)
        }
        .scrollContentBackground(.hidden)
        .background(HGTheme.groupedBackground)
        .navigationTitle("菜单胶囊颜色")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var preview: some View {
        let t = DYNavTint(rawValue: raw) ?? .clear
        let glyph: Color = t.prefersDarkGlyph(custom: custom) ? .black : .white
        return ZStack {
            LinearGradient(colors: [Color(uiColor: .systemTeal), Color(uiColor: .systemIndigo)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .frame(width: 140, height: 220)
                .clipShape(RoundedRectangle(cornerRadius: 18))
            VStack(spacing: 0) {
                ForEach(["info.circle", "arrow.up.left.and.arrow.down.right", "rectangle.expand.vertical", "tv", "ellipsis"],
                        id: \.self) { icon in
                    Image(systemName: icon)
                        .font(.system(size: 17, weight: .regular, design: .rounded))
                        .foregroundStyle(glyph.opacity(icon == "info.circle" ? 1 : 0.62))
                        .frame(width: HGNavMetrics.width, height: HGNavMetrics.itemHeight)
                }
            }
            .padding(.vertical, HGNavMetrics.padding)
            .modifier(DYNavTintGlass())
            .environment(\.colorScheme, .dark)
        }
        .accessibilityIdentifier("hg.settings.navTint.preview")
    }

    private func swatch(_ t: DYNavTint) -> some View {
        let on = raw == t.rawValue
        return Button { raw = t.rawValue } label: {
            VStack(spacing: 6) {
                ZStack {
                    switch t {
                    case .clear:
                        Circle().strokeBorder(Color.secondary, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    case .rainbow:
                        Circle().fill(AngularGradient(colors: DYNavTint.rainbowColors + [DYNavTint.rainbowColors[0]], center: .center))
                    default:
                        Circle().fill(t.solid(custom: custom) ?? .black)
                            .overlay(Circle().strokeBorder(Color.secondary.opacity(0.35), lineWidth: 0.5))
                    }
                    if on {
                        Image(systemName: "checkmark").font(.system(size: 14, weight: .bold))
                            .foregroundStyle(t.prefersDarkGlyph(custom: custom) || t == .clear ? Color.primary : Color.white)
                    }
                }
                .frame(width: 40, height: 40)
                .overlay(Circle().strokeBorder(on ? Color.accentColor : Color.clear, lineWidth: 2).padding(-4))
                Text(t.title).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(t.title)
        .accessibilityValue(on ? "已选择" : "")
        .accessibilityIdentifier("hg.settings.navTint.\(t.rawValue)")
    }
}

// MARK: - 双指上下滑（DouDuo DYTwoFingerSwipe 的设置项）

enum HGTwoFingerChoice: String, CaseIterable, Identifiable {
    case more, immersive, episodes, none
    var id: String { rawValue }
    var title: String {
        switch self {
        case .more: "打开更多菜单"
        case .immersive: "进入 / 退出沉浸"
        case .episodes: "打开选集"
        case .none: "不响应"
        }
    }
    static let upKey = "hg.twoFinger.up.v1"
    static let downKey = "hg.twoFinger.down.v1"
    static let upDefault = HGTwoFingerChoice.more
    static let downDefault = HGTwoFingerChoice.immersive
}

struct HGNavEntry {
    let id: String
    let title: String
    let icon: String
    var selected = false
    let action: () -> Void
}

// MARK: - 胶囊本体（DouDuo DYConceptNavCapsule）

/// 下胶囊：只放标签格。「更多」菜单统一走右上角三点 / 双指手势的
/// 系统原生菜单，胶囊里不再有三点和自绘面板。
struct HGNavCapsule: View {
    let entries: [HGNavEntry]
    var onLeft = false
    /// 播放页：进度画在胶囊玻璃边上（DouDuo 概念模式）
    var progress: (() -> Double)? = nil
    var seeking = false
    @AppStorage(DYNavTint.key) private var navTintRaw = DYNavTint.clear.rawValue
    @AppStorage(DYNavTint.customKey) private var navTintCustom = DYNavTint.defaultCustom
    @GestureState private var touch: Touch?
    private struct Touch: Equatable { var start: Int; var current: Int }

    private var navGlyph: Color {
        (DYNavTint(rawValue: navTintRaw) ?? .clear).prefersDarkGlyph(custom: navTintCustom) ? .black : .white
    }
    private var glyphShadow: Bool {
        (DYNavTint(rawValue: navTintRaw) ?? .clear) == .rainbow
    }

    var body: some View {
        capsule
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("hg.navCapsule")
    }

    private var capsule: some View {
        let list = entries
        return VStack(spacing: 0) {
            ForEach(list.indices, id: \.self) { i in cell(list[i], index: i) }
        }
        .padding(.vertical, HGNavMetrics.padding)
        .frame(width: HGNavMetrics.width)
        .modifier(DYNavTintGlass())
        .environment(\.colorScheme, .dark)
        .overlay {
            if let progress { HGNavProgressOverlay(read: progress, seeking: seeking) }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .updating($touch) { v, state, _ in
                    state = Touch(start: index(v.startLocation.y, list.count), current: index(v.location.y, list.count))
                }
                .onEnded { v in
                    let from = index(v.startLocation.y, list.count), to = index(v.location.y, list.count)
                    guard from != to, abs(v.location.x - HGNavMetrics.width / 2) < 70 else { return }
                    list[to].action()
                }
        )
        .overlay(alignment: onLeft ? .topLeading : .topTrailing) { lens(list) }
        .scaleEffect(touch == nil ? 1 : 1.1, anchor: onLeft ? .bottomLeading : .bottomTrailing)
        .animation(.spring(response: 0.28, dampingFraction: 0.72), value: touch)
        .sensoryFeedback(.selection, trigger: touch?.current)
    }

    private func index(_ y: CGFloat, _ n: Int) -> Int {
        min(n - 1, max(0, Int((y - HGNavMetrics.padding) / HGNavMetrics.itemHeight)))
    }

    @ViewBuilder private func cell(_ e: HGNavEntry, index i: Int) -> some View {
        Button(action: e.action) {
            Image(systemName: e.icon)
                .font(.system(size: 19, weight: e.selected ? .semibold : .regular, design: .rounded))
                .foregroundStyle(navGlyph.opacity(e.selected ? 1 : 0.62))
                .shadow(color: .black.opacity(glyphShadow ? 0.5 : 0), radius: 1.5, y: 0.5)
                .opacity(touch?.current == i ? 0 : 1)
                .frame(width: HGNavMetrics.width, height: HGNavMetrics.itemHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(e.title)
        .accessibilityIdentifier("hg.nav.\(e.id)")
    }

    /// 放大镜：指下那格的图标放大在玻璃圆里，旁边一块文字
    @ViewBuilder private func lens(_ list: [HGNavEntry]) -> some View {
        if let t = touch {
            let e = list[t.current]
            let d: CGFloat = 54
            HStack(spacing: 6) {
                if onLeft { lensIcon(e, d: d); lensTitle(e) } else { lensTitle(e); lensIcon(e, d: d) }
            }
            .environment(\.colorScheme, .dark)
            .offset(x: onLeft ? -(d - HGNavMetrics.width) / 2 + 2 : (d - HGNavMetrics.width) / 2 - 2,
                    y: HGNavMetrics.padding + HGNavMetrics.itemHeight * (CGFloat(t.current) + 0.5) - d / 2)
            .allowsHitTesting(false)
            .transition(.scale(scale: 0.6, anchor: onLeft ? .leading : .trailing).combined(with: .opacity))
            .accessibilityHidden(true)
        }
    }

    private func lensTitle(_ e: HGNavEntry) -> some View {
        Text(e.title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .fixedSize()
            .padding(.horizontal, 12).frame(height: 32)
            .hgTintedGlass(Color.black.opacity(0.6), in: Capsule())
    }

    private func lensIcon(_ e: HGNavEntry, d: CGFloat) -> some View {
        Image(systemName: e.icon)
            .font(.system(size: 30, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: d, height: d)
            .hgTintedGlass(nil, in: Circle())
            .overlay(Circle().strokeBorder(Color.white.opacity(0.45), lineWidth: 1))
    }

}

// MARK: - 底部一排（DouDuo TikTok 概念版）

enum DYTikTokBar {
    static let glyph: CGFloat = 21.5
    static let iconBox: CGFloat = 28
    static let number: CGFloat = 14
    static let iconTextGap: CGFloat = 5
    static let rowHeight: CGFloat = 40
    static let gapAboveBar: CGFloat = 12
    static func iconScale(_ icon: String) -> CGFloat {
        switch icon {
        case "ellipsis.bubble.fill": min(121.0 / 132, 108.0 / 120)
        case "star.fill": min(121.0 / 128, 108.0 / 123)
        case "arrowshape.turn.up.right.fill": min(121.0 / 125, 108.0 / 108)
        default: 1
        }
    }
}

/// 底部那排的一格：图标左、数字右，四格等宽、内容靠左
struct DYTikTokBarButton: View {
    let icon: String
    let text: String
    let tint: Color
    let id: String
    let name: String
    var iconScale: CGFloat = 1
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: DYTikTokBar.iconTextGap) {
                Image(systemName: icon)
                    .font(.system(size: DYTikTokBar.glyph * DYTikTokBar.iconScale(icon) * iconScale, weight: .regular))
                    .foregroundStyle(tint)
                    .frame(width: DYTikTokBar.iconBox, height: DYTikTokBar.iconBox)
                Text(text).font(.system(size: DYTikTokBar.number, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.6)
            }
            .frame(height: DYTikTokBar.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel(name + "，" + text)
        .accessibilityIdentifier(id)
    }
}


// MARK: - 固定位置（DouDuo DYConceptMetrics.edge / bottom + DYStatusColumnAlign）

/// 下胶囊在所有页面同一个位置：贴窗口物理边（不认安全区），离底 34pt；
/// 有竖着的系统状态列（Duo 灵动岛 / 时间信号那根竖胶囊）时，中线跟它对齐
enum HGNavPlacement {
    static let bottom: CGFloat = 34
    @MainActor static var windowInsets: UIEdgeInsets {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.safeAreaInsets ?? .zero
    }
    /// 胶囊中线离贴靠那一侧窗口边的距离
    /// 设置里「下胶囊离边」：在自动位置上再往里收多少（被右侧状态胶囊挡住时调）
    static let insetKey = "hg.nav.extraInset"
    @MainActor static func centerFromEdge(left: Bool) -> CGFloat {
        let extra = CGFloat(UserDefaults.standard.double(forKey: insetKey))
        return autoCenter(left: left) + extra
    }
    @MainActor private static func autoCenter(left: Bool) -> CGFloat {
        let base = HGNavMetrics.edge + HGNavMetrics.width / 2
        let column = left ? windowInsets.left : windowInsets.right
        guard column > 20 else { return base }
        // 直板机横屏：这一侧的安全区是灵动岛 / 刘海，胶囊整根挪到安全区里面，别被岛挡住
        if !DYDuoMetrics.isDuoHardware { return column + HGNavMetrics.edge + HGNavMetrics.width / 2 }
        return min(max(base, column / 2 + 6), base + 120)
    }
    /// 内容要给胶囊让出的宽度（胶囊外沿 + 8pt 缝）
    @MainActor static func reserve(left: Bool) -> CGFloat {
        centerFromEdge(left: left) + HGNavMetrics.width / 2 + 8
    }
}

struct HGNavPlaced: ViewModifier {
    let onLeft: Bool
    /// 宿主 LC tab 栏显示时额外抬高，胶囊不被 tab 栏遮挡（播放页为 0）
    var extraBottom: CGFloat = 0
    @AppStorage(HGNavPlacement.insetKey) private var extra = 0.0   // 设置一改就重排
    func body(content: Content) -> some View {
        content
            .padding(onLeft ? .leading : .trailing, HGNavPlacement.centerFromEdge(left: onLeft) - HGNavMetrics.width / 2)
            .padding(.bottom, HGNavPlacement.bottom + extraBottom)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: onLeft ? .bottomLeading : .bottomTrailing)
            .ignoresSafeArea()
    }
}

// MARK: - 胶囊边上的播放进度（DouDuo DYConceptProgressRing / DYRainbowCapsuleView）

struct HGNavProgressRing: UIViewRepresentable {
    let fraction: Double
    var seeking = false
    func makeUIView(context: Context) -> HGRainbowCapsuleView { HGRainbowCapsuleView() }
    func updateUIView(_ v: HGRainbowCapsuleView, context: Context) {
        v.setSeeking(seeking)
        v.set(fraction)
    }
}

/// 玻璃边彩虹反光进度：很细、很淡的角向彩虹，缓慢流转；从胶囊顶端正中出发顺时针一圈
final class HGRainbowCapsuleView: UIView {
    private let track = CAShapeLayer()
    private let lineBox = CALayer(), lineGradient = CAGradientLayer(), lineMask = CAShapeLayer()
    private let glowBox = CALayer(), glowGradient = CAGradientLayer(), glowMask = CAShapeLayer()
    private var last: Double = -1
    private var lineWidth: CGFloat = 1.2
    private var progressScale: CGFloat = 1.5
    private var lineOpacity: Float = 0.42
    private var glowOpacity: Float = 0.12
    private var baseWidth: CGFloat = 1.2

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        backgroundColor = .clear
        track.fillColor = UIColor.clear.cgColor
        track.strokeColor = UIColor.white.withAlphaComponent(0.07).cgColor
        layer.addSublayer(track)
        let hues: [CGFloat] = [0.0, 0.08, 0.15, 0.33, 0.5, 0.6, 0.75, 0.88, 1.0]
        let colors = hues.map { UIColor(hue: $0.truncatingRemainder(dividingBy: 1), saturation: 0.45, brightness: 1, alpha: 1).cgColor }
        for (box, gradient, mask) in [(glowBox, glowGradient, glowMask), (lineBox, lineGradient, lineMask)] {
            gradient.type = .conic
            gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
            gradient.endPoint = CGPoint(x: 0.5, y: 0)
            gradient.colors = colors
            box.addSublayer(gradient)
            mask.fillColor = UIColor.clear.cgColor
            mask.strokeColor = UIColor.black.cgColor
            mask.lineCap = .round
            mask.strokeStart = 0
            mask.strokeEnd = 0
            box.mask = mask
            layer.addSublayer(box)
        }
        lineBox.opacity = lineOpacity
        glowBox.opacity = glowOpacity
    }
    required init?(coder: NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        spin()
    }

    private func spin() {
        guard window != nil, !UIAccessibility.isReduceMotionEnabled else { return }
        for g in [lineGradient, glowGradient] where g.animation(forKey: "spin") == nil {
            let a = CABasicAnimation(keyPath: "transform.rotation.z")
            a.fromValue = 0
            a.toValue = 2 * Double.pi
            a.duration = 8
            a.repeatCount = .infinity
            a.isRemovedOnCompletion = false
            g.add(a, forKey: "spin")
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let progressWidth = lineWidth * progressScale
        let path = Self.capsulePath(bounds.insetBy(dx: progressWidth / 2, dy: progressWidth / 2))
        let side = hypot(bounds.width, bounds.height) + 24
        let square = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        track.frame = bounds; track.path = path; track.lineWidth = lineWidth
        for (box, gradient, mask, width) in [(lineBox, lineGradient, lineMask, progressWidth), (glowBox, glowGradient, glowMask, lineWidth * 3.5)] {
            box.frame = bounds
            gradient.frame = square
            mask.frame = bounds
            mask.path = path
            mask.lineWidth = width
        }
        CATransaction.commit()
        spin()
    }

    static func capsulePath(_ r: CGRect) -> CGPath {
        let radius = min(r.width, r.height) / 2
        let p = UIBezierPath()
        p.move(to: CGPoint(x: r.midX, y: r.minY))
        if r.width > r.height {
            p.addLine(to: CGPoint(x: r.maxX - radius, y: r.minY))
            p.addArc(withCenter: CGPoint(x: r.maxX - radius, y: r.midY), radius: radius,
                     startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: true)
            p.addLine(to: CGPoint(x: r.minX + radius, y: r.maxY))
            p.addArc(withCenter: CGPoint(x: r.minX + radius, y: r.midY), radius: radius,
                     startAngle: .pi / 2, endAngle: 1.5 * .pi, clockwise: true)
            p.close()
            return p.cgPath
        }
        p.addArc(withCenter: CGPoint(x: r.midX, y: r.minY + radius), radius: radius,
                 startAngle: -.pi / 2, endAngle: 0, clockwise: true)
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - radius))
        p.addArc(withCenter: CGPoint(x: r.midX, y: r.maxY - radius), radius: radius,
                 startAngle: 0, endAngle: .pi, clockwise: true)
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + radius))
        p.addArc(withCenter: CGPoint(x: r.midX, y: r.minY + radius), radius: radius,
                 startAngle: .pi, endAngle: 1.5 * .pi, clockwise: true)
        return p.cgPath
    }

    func setSeeking(_ on: Bool) {
        let w: CGFloat = on ? max(2.5, baseWidth + 1) : baseWidth
        guard w != lineWidth else { return }
        lineWidth = w
        lineBox.opacity = on ? max(0.9, lineOpacity) : lineOpacity
        glowBox.opacity = on ? max(0.35, glowOpacity) : glowOpacity
        setNeedsLayout()
    }

    func set(_ f: Double) {
        let v = CGFloat(max(0, min(1, f)))
        guard Double(v) != last else { return }
        let back = last >= 0 && Double(v) < last
        last = Double(v)
        CATransaction.begin()
        if back { CATransaction.setDisableActions(true) }
        else { CATransaction.setAnimationDuration(0.25); CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .linear)) }
        lineMask.strokeEnd = v
        glowMask.strokeEnd = v
        CATransaction.commit()
    }
}

/// 单独一小块读播放进度：进度每 0.25s 变一次只重画这一圈，不连带整根胶囊
private struct HGNavProgressOverlay: View {
    let read: () -> Double
    let seeking: Bool
    var body: some View {
        let f = read()
        HGNavProgressRing(fraction: max(f, 0.004), seeking: seeking)
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("hg.nav.progress")
            .accessibilityValue("\(Int(f * 100))%")
    }
}
