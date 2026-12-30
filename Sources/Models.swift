import Foundation

// 数据模型：字段名与 JS 核心 HG.* 返回的 JSON 对齐（多余字段
// Decodable 自动忽略；可选字段缺失不报错）。多平台（红果/西饭/河马）
// 的字段形状对照 GuoDuo core/entry.js、core/catalog-more.cjs、
// core/upstream/{xifan,hema}.js 与果多 HongGuo/Core/HGModels.swift。

enum HongGuoError: LocalizedError {
    case message(String)
    case js(String, code: String)

    var errorDescription: String? {
        switch self {
        case .message(let m): return m
        case .js(let m, _): return m
        }
    }

    var code: String {
        if case .js(_, let c) = self { return c }
        return ""
    }
}

/// 短剧平台。西饭/河马的剧集与分集编号带 `xifan:`/`hema:` 前缀，
/// JS 核心靠前缀路由（entry.js sourceOf），红果编号是纯数字。
/// 弹幕/评论/登录只有红果有；西饭/河马付费集锁定无法解锁。
enum HGSourceKind: String, CaseIterable, Identifiable, Hashable {
    case hongguo, xifan, hema

    init(id: String) {
        if id.hasPrefix("xifan:") {
            self = .xifan
        } else if id.hasPrefix("hema:") {
            self = .hema
        } else {
            self = .hongguo
        }
    }

    var id: String { rawValue }
    var title: String {
        switch self {
        case .hongguo: return "红果"
        case .xifan: return "西饭"
        case .hema: return "河马"
        }
    }
    /// 弹幕/评论入口只对红果开放。
    var supportsDanmakuAndComments: Bool { self == .hongguo }
}

struct HGSeries: Decodable, Identifiable, Hashable {
    let series_id: String
    let series_title: String
    var cover: String?
    var episode_count: Int?
    var description: String?
    var tags: [String]?
    var heat: String?
    var badge: String?
    /// 榜单名次（只有榜单里有，HG.rank 带回）。
    var rank: Int?
    /// 播放量（榜单/找剧带回）。
    var plays: Int?
    /// 预约中（还没上线，不能播；榜单预约榜带回）。
    var upcoming: Bool?

    var id: String { series_id }
    /// 所属平台，由编号前缀推导。JS 返回里西饭/河马条目还带
    /// `source` 字符串字段，这里不存、解码时忽略，推导结果一致，
    /// 且旧观看历史等本地 JSON 没有该字段也能解。
    var source: HGSourceKind { HGSourceKind(id: series_id) }
    var coverURL: URL? {
        guard let cover, !cover.isEmpty else { return nil }
        return URL(string: cover)
    }
}

/// 题材筛选一项（HG.browse 返回的 genres：红果分类页与西饭/河马
/// 目录都带，slug 直接回传 browse 的 genre 参数）。
struct HGGenre: Decodable, Hashable, Identifiable {
    let slug: String
    let label: String
    var id: String { slug }
}

struct HGPage: Decodable {
    let results: [HGSeries]
    var hasMore: Bool?
    var page: Int?
    var cursor: HGSearchCursor?
    var genres: [HGGenre]?
}

struct HGSearchCursor: Codable, Hashable {
    var search_id: String?
    var passback: String?
    var next_offset: Int?
}

struct HGEpisode: Decodable, Hashable, Identifiable {
    let vid: String
    let number: Int
    /// 锁定集（西饭/河马付费集）：不可播，UI 明示，不发起取源。
    var locked: Bool?
    var id: String { vid }
    var isLocked: Bool { locked == true }
}

struct HGDetail: Decodable, Hashable {
    let series_id: String
    let series_title: String
    var cover: String?
    var description: String?
    let episodes: [HGEpisode]

    var source: HGSourceKind { HGSourceKind(id: series_id) }
    /// 第一集可播集下标（刷剧/详情默认起播跳过锁定集）。
    var firstPlayableIndex: Int? {
        episodes.firstIndex { !$0.isLocked }
    }
}

struct HGVariant: Decodable, Hashable {
    let url: String
    var contentKey: String?
    var codec: String?
    var quality: String?
    var userAgent: String?
    var referer: String?
    var width: Int?
    var height: Int?
    var bitrate: Int?

    var isEncrypted: Bool {
        guard let contentKey else { return false }
        return !contentKey.isEmpty
    }
}

struct HGSource: Decodable {
    let vid: String
    let variants: [HGVariant]
    var width: Int?
    var height: Int?
}

struct HGDanmakuItem: Decodable, Identifiable {
    let time: Double
    let text: String
    var color: String?
    var mode: String?

    var id: String { "\(time)|\(text)" }
}

struct HGDanmakuPage: Decodable {
    let items: [HGDanmakuItem]
    var reported: Int?
}

struct HGComment: Decodable, Identifiable, Hashable {
    let author: String
    var avatar: String?
    let content: String
    var created_at: Double?
    var likes: Int?
    var replies: Int?

    var id: String { "\(author)|\(created_at ?? 0)|\(content.prefix(32))" }
    var avatarURL: URL? {
        guard let avatar, !avatar.isEmpty else { return nil }
        return URL(string: avatar)
    }
    var dateText: String {
        guard let created_at, created_at > 0 else { return "" }
        let seconds = created_at > 1e11 ? created_at / 1000 : created_at
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: Date(timeIntervalSince1970: seconds))
    }
}

struct HGCommentsPage: Decodable {
    var total: Int?
    let items: [HGComment]
    var hasMore: Bool?
    var cursor: String?
}

// MARK: - HG.rank / find / suggest / stats / seriesInfo / seasons / reviews

/// 官方榜单目录：分区（全部/真人剧/漫剧/AI 剧/系列剧）→ 各自的榜。
/// 第 1 页（offset=0）带回，续页为空数组。
struct HGRankBoard: Decodable, Hashable, Identifiable {
    let id: String
    let name: String
}

struct HGRankZone: Decodable, Hashable, Identifiable {
    let id: String
    let name: String
    let boards: [HGRankBoard]
}

struct HGRankPage: Decodable {
    let results: [HGSeries]
    let next: Int
    let session: String
    let hasMore: Bool
    var zones: [HGRankZone]?
}

/// 找剧筛选：一组（类型/排序/上新/题材/人设/背景/频道），
/// 第 1 页带回，续页为空数组。
struct HGFindOption: Decodable, Hashable, Identifiable {
    let id: String
    let name: String
}

struct HGFindFilter: Decodable, Hashable, Identifiable {
    let type: String
    let name: String
    let items: [HGFindOption]
    var id: String { type }
}

struct HGFindPage: Decodable {
    let results: [HGSeries]
    let next: Int
    let session: String
    let hasMore: Bool
    var filters: [HGFindFilter]?
}

/// 搜索联想一条（红果 query_result_v2）：series 带封面与编号，
/// title 只有剧名，actor 带「参演短剧·N部」小字，query 普通词。
struct HGSuggestItem: Decodable, Hashable, Identifiable {
    let text: String
    let kind: String
    var series_id: String?
    var cover: String?
    var abstract: String?
    var episodes: Int?
    var id: String { text }
}

/// 整剧统计：追剧数/播放量 + 每集评论数/点赞数（HG.stats，红果）。
struct HGEpisodeStat: Decodable, Hashable {
    let vid: String
    var comments: Int?
    var likes: Int?
}

struct HGSeriesStats: Decodable {
    var follows: Int?
    var plays: Int?
    let episodes: [HGEpisodeStat]
}

/// 详情补充（HG.seriesInfo，红果）：播放/在追/热度、角标、题材、
/// 演员、第几季、完结状态、系列编号（选季用）。
struct HGSeriesInfo: Decodable, Hashable {
    var series_id: String?
    var plays: Int?
    var followers: Int?
    var heat: Int?
    var badge: String?
    var tags: [String]?
    var actors: String?
    var season: Int?
    var episodes: Int?
    var status: String?
    var album: String?
}

/// 系列剧的一季（HG.seasons，红果）。
struct HGSeason: Decodable, Hashable, Identifiable {
    let season: Int
    let series_id: String
    let series_title: String
    var cover: String?
    var episode_count: Int?
    var id: String { series_id }
    var series: HGSeries {
        HGSeries(series_id: series_id, series_title: series_title,
                 cover: cover, episode_count: episode_count)
    }
}

struct HGSeasons: Decodable {
    let results: [HGSeason]
    var album: String?
}

/// 剧评（整部剧，HG.reviews，红果），带评分。
struct HGSeriesReview: Decodable, Hashable, Identifiable {
    let id: String
    let author: String
    var avatar: String?
    let content: String
    var created_at: Double?
    var likes: Int?
    var score: Int?
}

struct HGSeriesReviews: Decodable {
    let items: [HGSeriesReview]
    let total: Int
    let next: Int
    let hasMore: Bool
}

/// 发现页频道（JS 核心 HG.browse 的 category 取值）。红果频道
/// 核实自 GuoDuo core/upstream/hongguo-app-catalog.js：
/// CATEGORIES = real/comic/ai-drama，RANKS = hot-drama/
/// hot-real-drama/hot-comic-drama/hot-ai-drama；西饭/河马直接传
/// 平台名，JS 核心内部分发到各自目录接口（entry.js browse）。
enum HGBrowseCategory: String, CaseIterable, Identifiable {
    case hot = "hot-drama"
    case real = "real-drama"
    case comic = "comic-drama"
    case ai = "ai-drama"
    case hotReal = "hot-real-drama"
    case hotComic = "hot-comic-drama"
    case hotAI = "hot-ai-drama"
    case xifan = "xifan"
    case hema = "hema"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .hot: return "热播"
        case .real: return "真人剧"
        case .comic: return "漫剧"
        case .ai: return "AI剧"
        case .hotReal: return "真人热播"
        case .hotComic: return "漫剧热播"
        case .hotAI: return "AI热播"
        case .xifan: return "西饭"
        case .hema: return "河马"
        }
    }
    /// 频道所属平台（西饭/河马频道条目即该平台剧集）。
    var source: HGSourceKind {
        switch self {
        case .xifan: return .xifan
        case .hema: return .hema
        default: return .hongguo
        }
    }
}
