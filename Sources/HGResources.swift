import Foundation
import UIKit
import SwiftUI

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
