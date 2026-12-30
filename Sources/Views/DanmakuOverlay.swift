import SwiftUI

/// 弹幕层：按播放进度把到点的弹幕放进轨道，从右向左飘过。
/// 薄版只做滚动弹幕（mode 忽略，顶部/底部弹幕也按滚动处理），
/// 并发上限 36 条，超出直接丢弃，避免卡顿。
struct DanmakuOverlay: View {
    let items: [HGDanmakuItem]
    let currentTime: Double
    let isPlaying: Bool
    /// 换集标识（vid），变化时清屏重新对齐。
    let resetKey: String

    @State private var bullets: [Bullet] = []
    @State private var lastTime: Double = 0
    @State private var nextIndex = 0

    private struct Bullet: Identifiable {
        let id = UUID()
        let text: String
        let color: Color
        let lane: Int
    }

    private let laneCount = 6
    private let maxConcurrent = 36

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                ForEach(bullets) { bullet in
                    BulletView(text: bullet.text, color: bullet.color,
                               width: geometry.size.width,
                               isPlaying: isPlaying) {
                        bullets.removeAll { $0.id == bullet.id }
                    }
                    .offset(y: CGFloat(bullet.lane) * 26 + 8)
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
    let onFinish: () -> Void

    @State private var offsetX: CGFloat = 0
    @State private var started = false

    var body: some View {
        Text(text)
            .font(.system(size: 15, weight: .medium))
            .foregroundColor(color)
            .shadow(color: .black.opacity(0.7), radius: 1, x: 0, y: 1)
            .lineLimit(1)
            .fixedSize()
            .offset(x: offsetX)
            .onAppear {
                offsetX = width
                // 下一帧再启动动画，保证起点生效。
                DispatchQueue.main.async {
                    started = true
                    withAnimation(.linear(duration: 8)) {
                        offsetX = -width
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 8.2) {
                        onFinish()
                    }
                }
            }
    }
}
