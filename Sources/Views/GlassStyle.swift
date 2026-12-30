import SwiftUI

/// 系统玻璃材质的 iOS 16 兼容实现。
///
/// 真正的 `glassEffect` 是 iOS 26 API，当前 CI（macos-15-intel / iOS 18 SDK）
/// 编译不过、部署目标 iOS 16 也用不了，所以这里用系统材质模拟：
/// ultraThinMaterial 毛玻璃 + 一层极淡白 tint 提亮 + 1pt 白色渐变描边
/// （左上亮、右下暗，模拟玻璃边缘高光）+ 轻阴影。零依赖、零素材，
/// 首页与播放页共用。
extension View {
    /// 给视图套一层玻璃条背景。内容自身的 padding 请在调用前加好，
    /// 例如 `HStack { ... }.padding(12).glassBar()`。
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
}
