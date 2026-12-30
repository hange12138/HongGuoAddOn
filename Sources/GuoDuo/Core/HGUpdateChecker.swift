import Foundation
import UIKit

struct HGUpdate: Equatable, Identifiable {
    let version: String
    let tag: String
    var notes: String
    var id: String { tag }
    var pageURL: URL { HGUpdateChecker.updatePage }
}

/// 插件版禁用更新检查：不连作者服务器。
/// 版本号读插件 framework 自己的 Info.plist（不是宿主 LC 的）；
/// 手动检查直接报「已是最新」，启动检查永不弹窗。
enum HGUpdateChecker {
    static let repo = "hange12138/HongGuoAddOn"
    static let updatePage = URL(string: "https://github.com/hange12138/HongGuoAddOn")!
    static let upstreamRepo = "81199000/GuoDuo"
    static let dismissedKey = "hg.update.dismissed.v1"

    static var repoURL: URL { URL(string: "https://github.com/\(repo)")! }
    static var releasesURL: URL { updatePage }
    static var upstreamURL: URL { URL(string: "https://github.com/\(upstreamRepo)")! }

    static var currentVersion: String { HGResources.info("CFBundleShortVersionString") ?? "0" }
    static var currentBuild: String { HGResources.info("CFBundleVersion") ?? "0" }

    static var dismissedVersion: String {
        get { UserDefaults.standard.string(forKey: dismissedKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: dismissedKey) }
    }

    enum Failure: Error, LocalizedError {
        case network, noRelease
        var errorDescription: String? {
            switch self {
            case .network: "插件版不检查更新，新版在 GitHub 仓库构建"
            case .noRelease: "插件版不检查更新，新版在 GitHub 仓库构建"
            }
        }
    }

    static func latest() async throws -> HGUpdate {
        HGUpdate(version: currentVersion, tag: "v\(currentVersion)", notes: "")
    }

    static func notes(for tag: String, fallback: String = "") async -> String { fallback }

    static func isNewer(_ remote: String, than local: String) -> Bool {
        func parts(_ s: String) -> [Int] {
            s.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        }
        let a = parts(remote), b = parts(local)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    static func checkAtLaunch() async -> HGUpdate? { nil }

    static func dismiss(_ update: HGUpdate) { dismissedVersion = update.version }
}
