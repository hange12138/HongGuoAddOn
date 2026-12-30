import Foundation

// 数据模型：字段名与 JS 核心 HG.* 返回的 JSON 对齐（只取薄版用到的子集，
// 多余字段 Decodable 自动忽略；可选字段缺失不报错）。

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

struct HGSeries: Decodable, Identifiable, Hashable {
    let series_id: String
    let series_title: String
    var cover: String?
    var episode_count: Int?
    var description: String?
    var tags: [String]?
    var heat: String?
    var badge: String?

    var id: String { series_id }
    var coverURL: URL? {
        guard let cover, !cover.isEmpty else { return nil }
        return URL(string: cover)
    }
}

struct HGPage: Decodable {
    let results: [HGSeries]
    var hasMore: Bool?
    var page: Int?
    var cursor: HGSearchCursor?
}

struct HGSearchCursor: Codable, Hashable {
    var search_id: String?
    var passback: String?
    var next_offset: Int?
}

struct HGEpisode: Decodable, Hashable, Identifiable {
    let vid: String
    let number: Int
    var locked: Bool?
    var id: String { vid }
}

struct HGDetail: Decodable, Hashable {
    let series_id: String
    let series_title: String
    var cover: String?
    var description: String?
    let episodes: [HGEpisode]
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

/// 发现页频道（JS 核心 HG.browse 的 category 取值，红果源 only，
/// 不含西饭/河马）。核实自 GuoDuo core/entry.js → upstream/
/// hongguo-app-catalog.js：CATEGORIES = real/comic/ai-drama，
/// RANKS = hot-drama/hot-real-drama/hot-comic-drama/hot-ai-drama，
/// 两类都经 HG.browse 暴露；「即将上线」ranklist_subscribe 是
/// GuoDuo App 层 board 接口，browse 不接受，故不设频道，
/// 靠条目的 badge 角标呈现。
enum HGBrowseCategory: String, CaseIterable, Identifiable {
    case hot = "hot-drama"
    case real = "real-drama"
    case comic = "comic-drama"
    case ai = "ai-drama"
    case hotReal = "hot-real-drama"
    case hotComic = "hot-comic-drama"
    case hotAI = "hot-ai-drama"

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
        }
    }
}
