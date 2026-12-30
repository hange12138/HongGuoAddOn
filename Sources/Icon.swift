import UIKit

// 插件图标：代码绘制（红底圆角方 + 白色果形 + 播放三角），
// 不用 GuoDuo 的品牌图、不带任何第三方素材。Resources/icon.png
// 是同一画法的静态导出，给宿主若按文件取图标时用。
enum HongGuoIcon {
    static func image(size: CGFloat = 180) -> UIImage {
        let rect = CGRect(x: 0, y: 0, width: size, height: size)
        let renderer = UIGraphicsImageRenderer(size: rect.size)
        return renderer.image { context in
            let cg = context.cgContext
            // 红色渐变底
            let colors = [UIColor(red: 0.98, green: 0.25, blue: 0.22, alpha: 1).cgColor,
                          UIColor(red: 0.85, green: 0.08, blue: 0.16, alpha: 1).cgColor]
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                         colors: colors as CFArray, locations: [0, 1]) {
                cg.saveGState()
                UIBezierPath(roundedRect: rect, cornerRadius: size * 0.22).addClip()
                cg.drawLinearGradient(gradient,
                                      start: CGPoint(x: 0, y: 0),
                                      end: CGPoint(x: size, y: size),
                                      options: [])
                cg.restoreGState()
            }
            // 白色果身（圆）
            let fruit = CGRect(x: size * 0.24, y: size * 0.30,
                               width: size * 0.52, height: size * 0.52)
            UIColor.white.setFill()
            UIBezierPath(ovalIn: fruit).fill()
            // 叶子
            let leaf = UIBezierPath()
            leaf.move(to: CGPoint(x: size * 0.50, y: size * 0.30))
            leaf.addQuadCurve(to: CGPoint(x: size * 0.72, y: size * 0.16),
                              controlPoint: CGPoint(x: size * 0.52, y: size * 0.14))
            leaf.addQuadCurve(to: CGPoint(x: size * 0.50, y: size * 0.30),
                              controlPoint: CGPoint(x: size * 0.70, y: size * 0.30))
            UIColor(red: 0.25, green: 0.75, blue: 0.35, alpha: 1).setFill()
            leaf.fill()
            // 果柄
            let stem = UIBezierPath()
            stem.move(to: CGPoint(x: size * 0.50, y: size * 0.32))
            stem.addLine(to: CGPoint(x: size * 0.53, y: size * 0.20))
            stem.lineWidth = size * 0.035
            stem.lineCapStyle = .round
            UIColor(red: 0.35, green: 0.22, blue: 0.12, alpha: 1).setStroke()
            stem.stroke()
            // 播放三角（红色，居果身中央偏右）
            let triangle = UIBezierPath()
            triangle.move(to: CGPoint(x: size * 0.45, y: size * 0.44))
            triangle.addLine(to: CGPoint(x: size * 0.45, y: size * 0.68))
            triangle.addLine(to: CGPoint(x: size * 0.65, y: size * 0.56))
            triangle.close()
            UIColor(red: 0.90, green: 0.12, blue: 0.18, alpha: 1).setFill()
            triangle.fill()
        }
    }
}
