import Foundation
import OSLog

/// DouDuo DYStorageFiles 原样搬：按目录归类统计占用、清理缓存、启动时清残留。
/// 目录换成果多的：视频缓存 Library/Caches/episodes，离线视频 Library/Application Support/Downloads。
actor DYStorageFiles {
    static let shared = DYStorageFiles()
    private static let log = Logger(subsystem: "com.hongguo.addon", category: "Storage")
    static let videoWorkDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("hg-video-work", isDirectory: true)

    static let offlineDirectoryName = "Downloads"
    /// 离线下载功能已下线（0.6.5）：后台删掉老版本存的整部剧明文 MP4 和下载索引，只跑一次
    static func removeRetiredOfflineDownloads() {
        let key = "hg.offlineRetired.v1"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            let base = HGResources.appSupportRoot
            try? fm.removeItem(at: base.appendingPathComponent(offlineDirectoryName, isDirectory: true))
            try? fm.removeItem(at: base.appendingPathComponent("downloads.json"))
            let tmp = fm.temporaryDirectory
            try? fm.removeItem(at: tmp.appendingPathComponent(offlineWorkDirectoryName, isDirectory: true))
            // 插件版不删共享 tmp 里的 mp4（可能是宿主/guest app 的文件）
        }
    }
    static let offlineWorkDirectoryName = "hg-offline-work"
    static let videoCacheDirectoryName = "episodes"

    enum Category: String, CaseIterable {
        case video
        case offline
        case images
        case web
        case diagnostics
        case other
    }

    enum OtherArea: String, CaseIterable {
        case documents = "文稿"
        case appSupport = "本地应用资料"
        case caches = "其他运行缓存"
        case preferences = "偏好设置"
        case temporary = "临时文件"
        case library = "其他资料库文件"

        init(path: [String]) {
            let parts = path.prefix(2)
            if parts.starts(with: ["Documents"]) { self = .documents }
            else if parts.starts(with: ["tmp"]) { self = .temporary }
            else if Array(parts) == ["Library", "Application Support"] { self = .appSupport }
            else if Array(parts) == ["Library", "Caches"] { self = .caches }
            else if Array(parts) == ["Library", "Preferences"] { self = .preferences }
            else { self = .library }
        }
    }

    struct Usage: Equatable {
        var app: Int64 = 0
        var deviceCapacity: Int64?
        var isPartial = false
        var categories: [Category: Int64] = [:]
        var otherAreas: [OtherArea: Int64] = [:]
        var data: Int64 { categories.values.reduce(0, +) }
        var total: Int64 { app + data }
    }

    /// 按磁盘已分配字节统计。插件版只统计插件自己的隔离目录
    /// （ApplicationSupport/com.hongguo.addon + Caches/com.hongguo.addon
    /// + 自己的 tmp 工作目录），不扫宿主 LC 的整个容器。
    func scan(
        home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
        bundle: URL = HGResources.bundle.bundleURL,
        includeApp: Bool = true
    ) throws -> Usage {
        var usage = Usage()
        if let capacity = try? home.resourceValues(forKeys: [.volumeTotalCapacityKey]).volumeTotalCapacity {
            usage.deviceCapacity = Int64(capacity)
        }
        if includeApp {
            let bundleComplete = try Self.enumerateFiles(in: bundle) { _, _, bytes in usage.app += bytes }
            usage.isPartial = !bundleComplete
        }
        let roots = [HGResources.appSupportRoot, HGResources.cachesRoot,
                     Self.videoWorkDirectory,
                     FileManager.default.temporaryDirectory.appendingPathComponent(Self.offlineWorkDirectoryName, isDirectory: true)]
        for directory in roots {
            let complete = try Self.enumerateFiles(in: directory) { file, level, bytes in
                let relativePath = file.pathComponents.suffix(level)
                let category = Self.category(Array(relativePath))
                usage.categories[category, default: 0] += bytes
            }
            if !complete { usage.isPartial = true }
        }
        if usage.isPartial && usage.total == 0 { throw CocoaError(.fileReadUnknown) }
        return usage
    }

    private static func enumerateFiles(in directory: URL, visit: (URL, Int, Int64) -> Void) throws -> Bool {
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
        let resourceKeys = Set(keys)
        var firstError: NSError?
        func record(_ error: Error) {
            // 活跃缓存可能在扫描过程中消失。
            if firstError == nil && !isMissing(error) { firstError = error as NSError }
        }
        let enumerator = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: keys,
            errorHandler: { _, error in
                record(error)
                return true
            }
        )
        guard let enumerator else { return false }

        for case let file as URL in enumerator {
            try Task.checkCancellation()
            do {
                let values = try file.resourceValues(forKeys: resourceKeys)
                guard values.isRegularFile == true else { continue }
                let bytes = values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize
                if let bytes {
                    visit(file, enumerator.level, Int64(bytes))
                } else {
                    record(CocoaError(.fileReadUnknown))
                }
            } catch {
                record(error)
            }
        }
        try Task.checkCancellation()
        guard let error = firstError else { return true }
        log.warning("Partial scan in \(directory.lastPathComponent, privacy: .public): \(error.domain, privacy: .public) (\(error.code))")
        return false
    }

    private static func category(_ path: [String]) -> Category {
        let name = path.first ?? ""
        switch name {
        case videoCacheDirectoryName: return .video
        case offlineDirectoryName, offlineWorkDirectoryName: return .offline
        case HGImageCache.directoryName, "ImageCache": return .images
        case "hg-trace.log": return .diagnostics
        case videoWorkDirectory.lastPathComponent: return .video
        default:
            if name.hasPrefix("hgseg-") { return .video }
            return .other
        }
    }

    private static func isLegacyVideoWork(_ name: String) -> Bool {
        name.hasPrefix("hgseg-")
            && UUID(uuidString: String(name.suffix(36))) != nil
    }

    /// 视频下载被取消（划走了）时系统留下的半截下载 CFNetworkDownload_*.tmp。
    /// 只算超过 10 分钟没动的，正在下载的不碰
    private static func isStaleSystemDownload(_ file: URL) -> Bool {
        guard file.lastPathComponent.hasPrefix("CFNetworkDownload_"), file.pathExtension == "tmp" else { return false }
        let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        return Date().timeIntervalSince(modified) > 600
    }

    /// 只清理视频缓存器拥有的临时目录，避开导出到相册时使用的其他暂存文件。
    static func removeVideoWork() -> Bool {
        var success = removeIfPresent(videoWorkDirectory)
        do {
            let files = try FileManager.default.contentsOfDirectory(
                at: FileManager.default.temporaryDirectory, includingPropertiesForKeys: nil
            )
            for file in files where isLegacyVideoWork(file.lastPathComponent) {
                if !removeIfPresent(file) { success = false }
            }
        } catch {
            if !isMissing(error) { success = false }
        }
        return success
    }

    /// 启动时自动清理：以前版本漏删的分段下载目录 ddseg-/ddrest-、
    /// 超过 10 分钟没动的系统半截下载。只清超过 2 分钟没动的，正在下的不碰。后台线程跑，不卡启动。
    static func cleanLeftoversAtLaunch() {
        DispatchQueue.global(qos: .utility).async {
            let fm = FileManager.default
            guard let files = try? fm.contentsOfDirectory(at: fm.temporaryDirectory,
                                                          includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
            var removed = 0
            var bytes: Int64 = 0
            for file in files {
                let name = file.lastPathComponent
                let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                let idle = Date().timeIntervalSince(modified)
                let leftover = isLegacyVideoWork(name) && idle > 120
                guard leftover else { continue }
                let size = directorySize(file)
                if removeIfPresent(file) { removed += 1; bytes += size }
            }
            if removed > 0 {
                let mb = bytes / 1024 / 1024
                print("HGSTORAGE launch cleanup removed=\(removed) freed=\(mb)MB")
            }
        }
    }

    private static func directorySize(_ url: URL) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue { return Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
        var total: Int64 = 0
        if let e = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let f as URL in e { total += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
        }
        return total
    }

    static func removeIfPresent(_ url: URL) -> Bool {
        do {
            try FileManager.default.removeItem(at: url)
            return true
        } catch {
            return isMissing(error)
        }
    }

    static func resetCacheDirectory(_ directory: URL) -> Bool {
        guard removeIfPresent(directory) else { return false }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return true
        } catch {
            return false
        }
    }

    private static func isMissing(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSPOSIXErrorDomain {
            return nsError.code == Int(POSIXErrorCode.ENOENT.rawValue)
        }
        return nsError.domain == NSCocoaErrorDomain
            && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(nsError.code)
    }
}
