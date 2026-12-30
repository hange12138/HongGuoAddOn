import Foundation
import UIKit
import SwiftUI
import UniformTypeIdentifiers
import CoreTransferable

/// 插件 framework 自己的 bundle 与资源/数据隔离根。
///
/// 果多原版是独立 App，Bundle.main 就是它自己；移植成 LiveContainer
/// 插件后 Bundle.main 是宿主 LC，hgcore.js、字体、Logo 都在
/// framework bundle 里，必须按 bundle id / 类所在镜像定位。
enum HGResources {
    static let bundle: Bundle =
        Bundle(identifier: "com.hongguo.addon") ?? Bundle(for: HGCore.self)

    static func url(_ name: String, _ ext: String) -> URL? {
        bundle.url(forResource: name, withExtension: ext)
    }

    /// loose PNG 加载（无 asset catalog 编译，图平铺在 framework 根目录）。
    static func image(_ name: String) -> UIImage? {
        guard let u = url(name, "png") else { return nil }
        return UIImage(contentsOfFile: u.path)
    }

    static func info(_ key: String) -> String? {
        bundle.infoDictionary?[key] as? String
    }

    /// 插件数据隔离根：与宿主 LC 同沙盒，所有持久化文件收进
    /// com.hongguo.addon 子目录，避免与宿主/其他插件撞名或误删。
    static var appSupportRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let root = base.appendingPathComponent("com.hongguo.addon", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    static var cachesRoot: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let root = base.appendingPathComponent("com.hongguo.addon", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}

func hgFileSize(_ url: URL) -> Int {
    ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.intValue ?? 0
}

func hgBytes(_ n: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file)
}

/// 果多 Image("AppLogo") 等 asset catalog 图的插件替代：
/// 从 framework bundle 的 loose PNG 加载，找不到时占位不崩。
struct HGAssetImage: View {
    let name: String
    var body: some View {
        if let img = HGResources.image(name) {
            Image(uiImage: img).resizable()
        } else {
            Color.clear
        }
    }
}

/// multipart 表单拼装（电视广场上传停用后仅保留工具）。
struct HGMultipartForm {
    private let boundary = "hg-" + UUID().uuidString
    private(set) var body = Data()
    var contentType: String { "multipart/form-data; boundary=\(boundary)" }
    mutating func field(_ name: String, _ value: String) {
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
    }
    mutating func file(_ name: String, _ filename: String, _ type: String, _ data: Data) {
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\nContent-Type: \(type)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n".utf8))
    }
    func finished() -> Data { body + Data("--\(boundary)--\r\n".utf8) }
}

/// 相册选视频的 Transferable（原在反馈文件里，反馈去掉后电视壁纸/广场仍要用）。
struct HGPickedMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { SentTransferredFile($0.url) } importing: { r in
            let ext = r.file.pathExtension.isEmpty ? "mov" : r.file.pathExtension
            let dst = FileManager.default.temporaryDirectory.appendingPathComponent("hg-src-\(UUID().uuidString.prefix(8)).\(ext)")
            try FileManager.default.copyItem(at: r.file, to: dst)
            return Self(url: dst)
        }
    }
}

// MARK: - iOS 27.1 折叠屏 API 编译垫片
// CI 的 macos-26-intel 池 SDK 里还没有 reservedRegions / onHingeChange /
// toolbarVerticalBehavior（果多用更新的 Xcode 编）。这里给空实现让整套
// 折叠布局代码能编译：普通 iPhone 上本来就恒为无折痕/无遮挡区，行为不变；
// 将来 CI SDK 升到含这些 API 时删掉本段即可恢复折叠屏真功能。
enum HGReservedRegionKind { case division, occlusion }
enum HGReservedLayoutDirectionBehavior { case fixed }
struct HGReservedRegion { let frame: CGRect; let isActive: Bool }
extension GeometryProxy {
    func reservedRegions(kind: HGReservedRegionKind,
                         layoutDirectionBehavior: HGReservedLayoutDirectionBehavior = .fixed) -> [HGReservedRegion] { [] }
}
enum HGToolbarVerticalBehavior { case disabled }
struct HGHinge { enum Status { case closed, fullyOpen }; let status: Status }
struct HGHingeContext { let hinge: HGHinge? }
extension View {
    func toolbarVerticalBehavior(_ behavior: HGToolbarVerticalBehavior) -> some View { self }
    func onHingeChange(perform: @escaping (Bool?, HGHingeContext) -> Void) -> some View { self }
}
