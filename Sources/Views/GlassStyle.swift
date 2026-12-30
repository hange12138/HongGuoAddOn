import SwiftUI

/// 玻璃/浮层材质策略（省电为主）：
/// - 真系统玻璃 `glassEffect` 是 iOS 26 API，当前 CI（macos-15-intel /
///   iOS 18 SDK）编译不过、部署目标 iOS 16 也用不了；能用的系统材质
///   是 ultraThinMaterial，它是系统合成的毛玻璃，不是自绘实时模糊。
/// - `glassBar`（系统 material）只用在静态小面积浮层：首页分类条、
///   大图信息条、加载更多按钮。
/// - 盖在播放视频上的浮层（播放控件条、集数提示、滑动提示）用
///   GuoDuo 式半透明深色（`darkCapsule`/深色渐变），不做实时模糊，
///   避免视频播放时持续 GPU 合成耗电。
/// - 滚动中的海报卡片不加任何模糊层，badge 用半透明深色胶囊。
extension View {
    /// 系统材质玻璃条：ultraThinMaterial + 极淡白 tint + 1pt 白色
    /// 渐变描边（左上亮、右下暗，模拟玻璃边缘高光）+ 轻阴影。
    /// 内容自身的 padding 请在调用前加好。
    func glassBar(cornerRadius: CGFloat = 16) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return self
            .background(Color.white.opacity(0.06), in: shape)
            .background(.ultraThinMaterial, in: shape)
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.45), Color.white.opacity(0.12)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
            )
            .shadow(color: Color.black.opacity(0.28), radius: 12, x: 0, y: 6)
    }

    /// GuoDuo 式半透明深色浮层：纯色半透明 + 细描边，零模糊，
    /// 用在播放视频之上的控件/提示，省电。
    func darkCapsule(cornerRadius: CGFloat = 16) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return self
            .background(Color.black.opacity(0.55), in: shape)
            .overlay(shape.strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
    }
}
