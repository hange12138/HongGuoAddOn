import Foundation

// 插件全部持久化都走这里，键名统一 hongguo.addon. 前缀，和宿主、
// 其他插件、guest 应用的数据隔离。JS 核心经 Native.kv* 存的匿名设备
// 身份也映射到同一前缀下（JS 侧键名如 hg.device.identity.v1 原样保留
// 在后缀里，方便对照上游排查）。
enum HongGuoStore {
    static let prefix = "hongguo.addon."

    private static var defaults: UserDefaults { .standard }

    // MARK: - JS 核心 kv 桥

    static func kvGet(_ key: String) -> String? {
        defaults.string(forKey: prefix + "kv." + key)
    }

    static func kvSet(_ key: String, _ value: String) {
        defaults.set(value, forKey: prefix + "kv." + key)
    }

    static func kvDelete(_ key: String) {
        defaults.removeObject(forKey: prefix + "kv." + key)
    }

    // MARK: - 插件设置

    static var danmakuEnabled: Bool {
        get { defaults.object(forKey: prefix + "danmaku.enabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: prefix + "danmaku.enabled") }
    }

    static var autoNextEnabled: Bool {
        get { defaults.object(forKey: prefix + "player.autoNext") as? Bool ?? true }
        set { defaults.set(newValue, forKey: prefix + "player.autoNext") }
    }

    // MARK: - 文件目录（解密缓存等）

    /// Application Support/hongguo.addon/，不存在则创建。
    static var filesDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("hongguo.addon", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var episodeCacheDirectory: URL {
        let dir = filesDirectory.appendingPathComponent("episodes", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

/// 一条续播记录（本地，不登录不同步）。
struct WatchRecord: Codable, Identifiable, Hashable {
    let seriesID: String
    var title: String
    var cover: String?
    var episodeVID: String
    var episodeNumber: Int
    var position: Double
    var duration: Double
    var updatedAt: Double

    var id: String { seriesID }
    var coverURL: URL? {
        guard let cover, !cover.isEmpty else { return nil }
        return URL(string: cover)
    }
    var progressText: String {
        "第\(episodeNumber)集 · \(HongGuoFormat.time(position))"
    }
}

enum HongGuoFormat {
    static func time(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let total = Int(seconds)
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%02d:%02d", m, s)
    }
}

/// 续播记录存取：整表 JSON 存一个键，最多留 50 部，最新在前。
enum HistoryStore {
    private static let key = HongGuoStore.prefix + "history.v1"
    private static let limit = 50

    static func all() -> [WatchRecord] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([WatchRecord].self, from: data) else { return [] }
        return list.sorted { $0.updatedAt > $1.updatedAt }
    }

    static func record(for seriesID: String) -> WatchRecord? {
        all().first { $0.seriesID == seriesID }
    }

    static func save(_ record: WatchRecord) {
        var list = all().filter { $0.seriesID != record.seriesID }
        list.insert(record, at: 0)
        if list.count > limit { list = Array(list.prefix(limit)) }
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func remove(seriesID: String) {
        let list = all().filter { $0.seriesID != seriesID }
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}
