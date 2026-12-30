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

    // 设置页与各页面共用的键名（@AppStorage 直接绑同一键，改完即时
    // 生效，不靠通知）。已有两键的常量与上面 getter 里的字面量一致。
    static let danmakuEnabledKey = prefix + "danmaku.enabled"
    static let autoNextEnabledKey = prefix + "player.autoNext"
    static let appearanceKey = prefix + "appearance"
    static let danmakuOpacityKey = prefix + "danmaku.opacity"
    static let danmakuFontSizeKey = prefix + "danmaku.fontSize"
    static let danmakuSpeedKey = prefix + "danmaku.speed"
    static let danmakuDensityKey = prefix + "danmaku.density"
    static let preloadEnabledKey = prefix + "player.preload"
    static let qualityKey = prefix + "player.quality"
    static let rateKey = prefix + "player.rate"
    static let nowPlayingKey = prefix + "player.nowPlaying"
    static let fillWidthKey = prefix + "player.fillWidth"
    static let autoImmersiveKey = prefix + "player.autoImmersive"
    static let backgroundPlayKey = prefix + "player.backgroundPlay"
    static let danmakuPlacementKey = prefix + "danmaku.placement"

    /// 外观：auto 跟随系统（默认），light/dark 强制。只作用于插件
    /// 自己的根视图与设置页，不影响宿主其他页面。
    static var appearance: HongGuoAppearance {
        get {
            HongGuoAppearance(rawValue: defaults.string(forKey: appearanceKey) ?? "")
                ?? .auto
        }
        set { defaults.set(newValue.rawValue, forKey: appearanceKey) }
    }

    /// 弹幕透明度 0.2–1，默认 1（与加设置前的表现一致）。
    static var danmakuOpacity: Double {
        get { defaults.object(forKey: danmakuOpacityKey) as? Double ?? 1 }
        set { defaults.set(newValue, forKey: danmakuOpacityKey) }
    }

    /// 弹幕字号（pt）12–20，默认 15。
    static var danmakuFontSize: Double {
        get { defaults.object(forKey: danmakuFontSizeKey) as? Double ?? 15 }
        set { defaults.set(newValue, forKey: danmakuFontSizeKey) }
    }

    /// 弹幕速度倍率 0.5–2，默认 1（8 秒飘完一屏）。
    static var danmakuSpeed: Double {
        get { defaults.object(forKey: danmakuSpeedKey) as? Double ?? 1 }
        set { defaults.set(newValue, forKey: danmakuSpeedKey) }
    }

    /// 弹幕密度倍率（0.5 少 / 1 适中 / 1.5 多），默认 1
    /// （6 条轨道、同屏上限 36）。
    static var danmakuDensity: Double {
        get { defaults.object(forKey: danmakuDensityKey) as? Double ?? 1 }
        set { defaults.set(newValue, forKey: danmakuDensityKey) }
    }

    /// 预加载下一集，默认开。播放页读取此键决定是否提前准备下一集。
    static var preloadEnabled: Bool {
        get { defaults.object(forKey: preloadEnabledKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: preloadEnabledKey) }
    }

    /// 默认清晰度，默认自动（未加密档流播优先、加密档接近 720）。
    static var quality: HongGuoQuality {
        get { HongGuoQuality(rawValue: defaults.integer(forKey: qualityKey)) ?? .auto }
        set { defaults.set(newValue.rawValue, forKey: qualityKey) }
    }

    /// 默认倍速，默认 1。播放页改倍速也写回这里（对齐 GuoDuo）。
    static var rate: Double {
        get {
            let value = defaults.double(forKey: rateKey)
            return HongGuoRate.all.contains(value) ? value : 1
        }
        set { defaults.set(newValue, forKey: rateKey) }
    }

    /// 锁屏/灵动岛媒体卡片（Now Playing），默认开。
    static var nowPlayingEnabled: Bool {
        get { defaults.object(forKey: nowPlayingKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: nowPlayingKey) }
    }

    /// 铺满全屏（裁切填满），默认关（完整画面）。
    static var fillWidthEnabled: Bool {
        get { defaults.object(forKey: fillWidthKey) as? Bool ?? false }
        set { defaults.set(newValue, forKey: fillWidthKey) }
    }

    /// 自动沉浸（控件自动隐藏），默认开。
    static var autoImmersiveEnabled: Bool {
        get { defaults.object(forKey: autoImmersiveKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: autoImmersiveKey) }
    }

    /// 听书模式（切后台继续出声），默认关。依赖宿主后台音频模式。
    static var backgroundPlayEnabled: Bool {
        get { defaults.object(forKey: backgroundPlayKey) as? Bool ?? false }
        set { defaults.set(newValue, forKey: backgroundPlayKey) }
    }

    /// 弹幕位置：top 顶部（默认）/ bottom 底部。
    static var danmakuPlacement: String {
        get { defaults.string(forKey: danmakuPlacementKey) ?? "top" }
        set { defaults.set(newValue, forKey: danmakuPlacementKey) }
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

/// 插件外观档位（设置页三选，存 HongGuoStore.appearanceKey）。
enum HongGuoAppearance: String, CaseIterable, Identifiable {
    case auto, light, dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "自动"
        case .light: return "浅色"
        case .dark: return "深色"
        }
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

    /// 清空全部观看历史（设置页「数据」用）。
    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}

/// 点赞 / 收藏：无账号接口，纯本地按 seriesID 存集合（字符串数组），
/// 键同样走 hongguo.addon. 前缀。只记「赞过/藏过」，没有计数；
/// 播放页与刷剧页共用同一份状态。
enum ReactionStore {
    private static let likedKey = HongGuoStore.prefix + "liked.v1"
    private static let favoriteKey = HongGuoStore.prefix + "favorite.v1"

    static func likedIDs() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: likedKey) ?? [])
    }

    static func favoriteIDs() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: favoriteKey) ?? [])
    }

    static func isLiked(seriesID: String) -> Bool {
        likedIDs().contains(seriesID)
    }

    static func isFavorited(seriesID: String) -> Bool {
        favoriteIDs().contains(seriesID)
    }

    static func setLiked(_ liked: Bool, seriesID: String) {
        var ids = likedIDs()
        if liked { ids.insert(seriesID) } else { ids.remove(seriesID) }
        UserDefaults.standard.set(Array(ids), forKey: likedKey)
    }

    static func setFavorited(_ favorited: Bool, seriesID: String) {
        var ids = favoriteIDs()
        if favorited { ids.insert(seriesID) } else { ids.remove(seriesID) }
        UserDefaults.standard.set(Array(ids), forKey: favoriteKey)
    }
}

/// 清晰度档位：rawValue 为目标高度，0 = 自动。实际片源没有
/// 这一档时选最接近的一档（见 EpisodePreparer.pickVariant）。
enum HongGuoQuality: Int, CaseIterable, Identifiable {
    case auto = 0
    case p1080 = 1080
    case p720 = 720
    case p540 = 540
    case p480 = 480

    var id: Int { rawValue }
    var title: String { self == .auto ? "自动" : "\(rawValue)p" }
}

/// 倍速档位（设置页与播放页共用）。
enum HongGuoRate {
    static let all: [Double] = [0.75, 1, 1.25, 1.5, 2]
    static func title(_ rate: Double) -> String {
        rate == 1 ? "1×" : String(format: "%g×", rate)
    }
}
