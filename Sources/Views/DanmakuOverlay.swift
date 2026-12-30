import SwiftUI

/// 弹幕层：按播放进度把到点的弹幕放进轨道，从右向左飘过。
/// 薄版只做滚动弹幕（mode 忽略，顶部/底部弹幕也按滚动处理），
/// 并发上限随密度设置（默认 36 条），超出直接丢弃，避免卡顿。
/// 透明度/字号/速度/密度经 @AppStorage 读设置页同一批键，播放中
/// 改设置即时生效（已飘出的弹幕字号/透明度立刻变，速度对新弹幕
/// 生效）；默认值与加设置前一致（不透明、15pt、8 秒一屏、6 轨道）。
struct DanmakuOverlay: View {
    let items: [HGDanmakuItem]
    let currentTime: Double
    let isPlaying: Bool
    /// 换集标识（vid），变化时清屏重新对齐。
    let resetKey: String

    @AppStorage(HongGuoStore.danmakuOpacityKey)
    private var opacity = 1.0
    @AppStorage(HongGuoStore.danmakuFontSizeKey)
    private var fontSize = 15.0
    @AppStorage(HongGuoStore.danmakuSpeedKey)
    private var speed = 1.0
    @AppStorage(HongGuoStore.danmakuDensityKey)
    private var density = 1.0
    @AppStorage(HongGuoStore.danmakuPlacementKey)
    private var placement = "top"

    @State private var bullets: [Bullet] = []
    @State private var lastTime: Double = 0
    @State private var nextIndex = 0

    private struct Bullet: Identifiable {
        let id = UUID()
        let text: String
        let color: Color
        let lane: Int
    }

    /// 密度倍率换轨道数：0.5→3、1→6、1.5→9。
    private var laneCount: Int {
        min(max(Int((6 * density).rounded()), 3), 12)
    }

    /// 密度倍率换同屏上限：0.5→18、1→36、1.5→54。
    private var maxConcurrent: Int {
        min(max(Int((36 * density).rounded()), 12), 72)
    }

    /// 飘完一屏的秒数：默认速度 8 秒，速度越快越短。
    private var bulletDuration: Double { 8 / max(speed, 0.1) }

    /// 顶部：轨道自上而下；底部：轨道自下而上（避开底部
    /// 控件区，留 90pt）。
    private func laneOffset(lane: Int, height: CGFloat) -> CGFloat {
        let step = CGFloat(fontSize) + 11
        if placement == "bottom" {
            return height - 90 - CGFloat(lane + 1) * step
        }
        return CGFloat(lane) * step + 8
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                ForEach(bullets) { bullet in
                    BulletView(text: bullet.text, color: bullet.color,
                               width: geometry.size.width,
                               isPlaying: isPlaying,
                               fontSize: CGFloat(fontSize),
                               opacity: opacity,
                               duration: bulletDuration) {
                        bullets.removeAll { $0.id == bullet.id }
                    }
                    .offset(y: laneOffset(lane: bullet.lane,
                                          height: geometry.size.height))
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height,
                   alignment: .topLeading)
            .clipped()
        }
        .allowsHitTesting(false)
        .onChange(of: currentTime) { now in
            spawn(upTo: now)
        }
        .onChange(of: resetKey) { _ in
            bullets = []
            nextIndex = 0
            lastTime = 0
        }
        .onChange(of: items.count) { _ in
            // 本集弹幕拉回来后，从当前进度对齐，不补发已播过的。
            nextIndex = items.firstIndex { $0.time >= currentTime } ?? items.count
            lastTime = currentTime
        }
    }

    private func spawn(upTo now: Double) {
        // 拖动进度（大幅跳变）时重新对齐，不补发跳过的弹幕。
        if now < lastTime - 1 || now > lastTime + 3 {
            nextIndex = items.firstIndex { $0.time >= now } ?? items.count
            lastTime = now
            return
        }
        lastTime = now
        guard isPlaying else { return }
        while nextIndex < items.count, items[nextIndex].time <= now {
            let item = items[nextIndex]
            nextIndex += 1
            guard bullets.count < maxConcurrent else { continue }
            let lane = abs(item.text.hashValue) % laneCount
            bullets.append(Bullet(text: item.text,
                                  color: Self.color(from: item.color),
                                  lane: lane))
        }
    }

    private static func color(from hex: String?) -> Color {
        guard let hex, !hex.isEmpty else { return .white }
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return .white }
        return Color(red: Double((value >> 16) & 0xff) / 255,
                     green: Double((value >> 8) & 0xff) / 255,
                     blue: Double(value & 0xff) / 255)
    }
}

private struct BulletView: View {
    let text: String
    let color: Color
    let width: CGFloat
    let isPlaying: Bool
    let fontSize: CGFloat
    let opacity: Double
    /// 飘完一屏的秒数（速度设置换算，出现时定格）。
    let duration: Double
    let onFinish: () -> Void

    @State private var offsetX: CGFloat = 0
    @State private var started = false

    var body: some View {
        Text(text)
            .font(.system(size: fontSize, weight: .medium))
            .foregroundColor(color)
            .shadow(color: .black.opacity(0.7), radius: 1, x: 0, y: 1)
            .opacity(opacity)
            .lineLimit(1)
            .fixedSize()
            .offset(x: offsetX)
            .onAppear {
                offsetX = width
                // 下一帧再启动动画，保证起点生效。
                DispatchQueue.main.async {
                    started = true
                    withAnimation(.linear(duration: duration)) {
                        offsetX = -width
                    }
                    DispatchQueue.main.asyncAfter(
                        deadline: .now() + duration + 0.2) {
                        onFinish()
                    }
                }
            }
    }
}
