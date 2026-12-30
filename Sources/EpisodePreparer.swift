import Foundation

/// 一集准备好的播放地址：未加密片源直接流播，加密片源整集下载解密后
/// 落到插件缓存目录再播（二次打开直接命中缓存）。
enum PreparedEpisode {
    case stream(URL, headers: [String: String])
    case file(URL)

    var url: URL {
        switch self {
        case .stream(let url, _): return url
        case .file(let url): return url
        }
    }
}

enum EpisodePreparer {
    /// 取源 → 选档 → （需要时）下载解密。progress 为 0...1，
    /// 流播时不回调（直接就绪）。
    static func prepare(vid: String,
                        quality: HongGuoQuality = HongGuoStore.quality,
                        progress: @escaping @Sendable (Double) -> Void) async throws -> PreparedEpisode {
        let cached = cacheURL(for: vid, quality: quality)
        if FileManager.default.fileExists(atPath: cached.path) {
            return .file(cached)
        }
        let source = try await HongGuoAPI.source(vid: vid)
        guard let variant = pickVariant(from: source.variants, quality: quality) else {
            throw HongGuoError.message("本集没有可播的片源")
        }
        guard let url = URL(string: variant.url), url.scheme == "https" else {
            throw HongGuoError.message("片源地址无效")
        }
        var headers: [String: String] = [:]
        headers["User-Agent"] = (variant.userAgent?.isEmpty == false)
            ? variant.userAgent! : "Mozilla/5.0"
        if let referer = variant.referer, !referer.isEmpty {
            headers["Referer"] = referer
        }
        guard variant.isEncrypted, let key = variant.contentKey else {
            return .stream(url, headers: headers)
        }
        let downloaded = try await download(url: url, headers: headers, progress: progress)
        defer { try? FileManager.default.removeItem(at: downloaded) }
        let encrypted = try Data(contentsOf: downloaded)
        guard encrypted.count > 0, encrypted.count <= CencDecryptor.maxBytes else {
            throw HongGuoError.message("视频大小无效")
        }
        try Task.checkCancellation()
        // 解密是 CPU 活，放后台队列，别卡 UI。
        let plain = try await Task.detached(priority: .userInitiated) {
            try CencDecryptor.decrypt(encrypted, keyHex: key)
        }.value
        let part = cached.appendingPathExtension("part")
        try plain.write(to: part, options: .atomic)
        try? FileManager.default.removeItem(at: cached)
        try FileManager.default.moveItem(at: part, to: cached)
        trimCache()
        return .file(cached)
    }

    /// 选档。自动：有未加密且高度 ≥480 的档直接流播（秒开）；
    /// 否则加密档里挑高度最接近 720 的，兼顾清晰度和整集下载
    /// 等待。指定档位：挑高度最接近目标的一档（没有这一档自动
    /// 换最近的，对齐 GuoDuo），同距优先未加密（流播秒开）、
    /// 再优先更高。高度缺失时按 quality 文案猜，再不行取第一档。
    static func pickVariant(from variants: [HGVariant],
                            quality: HongGuoQuality = HongGuoStore.quality) -> HGVariant? {
        guard !variants.isEmpty else { return nil }
        let height: (HGVariant) -> Int = { variant in
            if let h = variant.height, h > 0 { return h }
            let text = (variant.quality ?? "").lowercased()
            for candidate in [1080, 720, 540, 480, 360] where text.contains("\(candidate)") {
                return candidate
            }
            return 0
        }
        if quality != .auto {
            let known = variants.filter { height($0) > 0 }
            if let best = known.min(by: { a, b in
                let da = abs(height(a) - quality.rawValue)
                let db = abs(height(b) - quality.rawValue)
                if da != db { return da < db }
                if a.isEncrypted != b.isEncrypted { return !a.isEncrypted }
                return height(a) > height(b)
            }) {
                return best
            }
        }
        let plain = variants.filter { !$0.isEncrypted && height($0) >= 480 }
        if let best = plain.max(by: { height($0) < height($1) }) {
            return best
        }
        let encrypted = variants.filter { $0.isEncrypted }
        let pool = encrypted.isEmpty ? variants : encrypted
        return pool.min { a, b in
            let da = abs(height(a) - 720), db = abs(height(b) - 720)
            if height(a) == 0 { return false }
            if height(b) == 0 { return true }
            return da < db
        } ?? pool.first
    }

    /// 缓存按清晰度分文件：切档不会播到旧档的缓存。自动档沿用
    /// 无后缀的旧文件名，已缓存的集不失效。
    private static func cacheURL(for vid: String, quality: HongGuoQuality) -> URL {
        let safe = vid.filter { $0.isNumber || $0.isLetter || $0 == "-" || $0 == "_" }
        let suffix = quality == .auto ? "" : ".\(quality.rawValue)"
        return HongGuoStore.episodeCacheDirectory
            .appendingPathComponent("hongguo.addon.episode.\(safe)\(suffix).mp4")
    }

    /// 缓存上限：最多 30 集 / 约 800MB，超了按修改时间删最旧的。
    private static func trimCache() {
        let dir = HongGuoStore.episodeCacheDirectory
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) else { return }
        let episodes = files
            .filter { $0.pathExtension == "mp4" }
            .map { url -> (url: URL, size: Int, date: Date) in
                let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                return (url, values?.fileSize ?? 0, values?.contentModificationDate ?? .distantPast)
            }
            .sorted { $0.date > $1.date }
        var total = 0
        for (index, file) in episodes.enumerated() {
            total += file.size
            if index >= 30 || total > 800 * 1024 * 1024 {
                try? FileManager.default.removeItem(at: file.url)
            }
        }
    }

    // MARK: - 带进度下载

    private static func download(url: URL, headers: [String: String],
                                 progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        var request = URLRequest(url: url)
        request.timeoutInterval = 120
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        let delegate = DownloadProgressDelegate(progress: progress)
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (fileURL, response) = try await withTaskCancellationHandler {
            try await session.download(for: request)
        } onCancel: {
            session.invalidateAndCancel()
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            try? FileManager.default.removeItem(at: fileURL)
            throw HongGuoError.message("视频下载失败（HTTP \(status)）")
        }
        return fileURL
    }
}

private final class DownloadProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let progress: @Sendable (Double) -> Void
    private var lastReport = Date.distantPast
    private let lock = NSLock()

    init(progress: @escaping @Sendable (Double) -> Void) {
        self.progress = progress
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        lock.lock()
        let now = Date()
        let shouldReport = now.timeIntervalSince(lastReport) > 0.15
        if shouldReport { lastReport = now }
        lock.unlock()
        if shouldReport {
            progress(min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {}
}
