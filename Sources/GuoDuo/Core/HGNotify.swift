import Foundation
import UserNotifications

/// 系统本地通知（插件版新增）：插件跑在 LiveContainer 主进程里，
/// 通知以 LC 身份发出。两类：离线下载完成、追剧/预约新集更新。
/// 权限首次真正要发通知时才申请，用户拒绝就静默不发；
/// 不抢 LC 的通知代理（前台时系统不弹横幅是 iOS 常规行为）。
@MainActor
enum HGNotify {
    static let downloadKey = "hg.notify.download"
    static let newEpisodeKey = "hg.notify.newEpisode"

    static var downloadEnabled: Bool {
        UserDefaults.standard.object(forKey: downloadKey) as? Bool ?? true
    }
    static var newEpisodeEnabled: Bool {
        UserDefaults.standard.object(forKey: newEpisodeKey) as? Bool ?? true
    }

    // MARK: 下载完成（批量合并成一条）

    private static var pendingDownloads: [(title: String, number: Int)] = []
    private static var flushTask: Task<Void, Never>?

    /// 一集离线下载完成时调用；队列里还有没下完的就先攒着，
    /// 全部下完（或 20 秒没新完成）合并发一条，避免批量下载刷屏。
    static func downloadFinished(title: String, number: Int, hasPending: Bool) {
        guard downloadEnabled else { return }
        pendingDownloads.append((title, number))
        flushTask?.cancel()
        if !hasPending {
            flushDownloads()
        } else {
            flushTask = Task {
                try? await Task.sleep(for: .seconds(20))
                guard !Task.isCancelled else { return }
                flushDownloads()
            }
        }
    }

    private static func flushDownloads() {
        let done = pendingDownloads
        pendingDownloads = []
        flushTask = nil
        guard !done.isEmpty else { return }
        let body: String
        if done.count == 1, let one = done.first {
            body = "《\(one.title)》第\(one.number)集下载完成"
        } else {
            let titles = Array(Set(done.map(\.title)))
            body = titles.count == 1
                ? "《\(titles[0])》\(done.count) 集下载完成"
                : "\(done.count) 集下载完成（\(titles.prefix(3).joined(separator: "、"))等）"
        }
        Task { await post(title: "剧多 · 下载完成", body: body, id: "hg.notify.download.\(Int(Date().timeIntervalSince1970))") }
    }

    // MARK: 追剧 / 预约新集

    private static let countsKey = "hg.notify.episodeCounts"
    private static let lastCheckKey = "hg.notify.lastEpisodeCheck"
    private static var checking = false

    /// 打开插件 / 回前台时检查（2 小时节流，不做后台轮询）：
    /// 收藏 + 云端收藏 + 预约的剧逐个查详情集数，跟本地记录对比，
    /// 有新增集发一条通知；第一次见到的剧只记基数不通知。
    static func checkNewEpisodes() async {
        guard newEpisodeEnabled, !checking else { return }
        let last = UserDefaults.standard.double(forKey: lastCheckKey)
        guard Date().timeIntervalSince1970 - last > 2 * 3600 else { return }
        checking = true
        defer { checking = false }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastCheckKey)

        var candidates: [HGSeries] = HGLibrary.shared.favorites
        if (try? await HGAPI.accountStatus())?.signedIn == true {
            if let cloud = try? await HGAPI.cloudFavorites() { candidates += cloud.map(\.series) }
            if let reserved = try? await HGAPI.reservations() { candidates += reserved }
        }
        var seen = Set<String>()
        candidates = candidates.filter { seen.insert($0.id).inserted }
        guard !candidates.isEmpty else { return }

        var counts = (UserDefaults.standard.dictionary(forKey: countsKey) as? [String: Int]) ?? [:]
        var updated: [(title: String, count: Int)] = []
        for series in candidates.prefix(24) {
            guard let detail = try? await HGAPI.detail(series.id) else { continue }
            let count = detail.episodes.count
            guard count > 0 else { continue }
            if let known = counts[series.id], count > known {
                updated.append((detail.series_title, count))
            }
            counts[series.id] = max(counts[series.id] ?? 0, count)
        }
        UserDefaults.standard.set(counts, forKey: countsKey)
        guard !updated.isEmpty else { return }
        let body = updated.count == 1
            ? "《\(updated[0].title)》更新到第\(updated[0].count)集"
            : updated.prefix(3).map { "《\($0.title)》更新到第\($0.count)集" }.joined(separator: "；")
                + (updated.count > 3 ? "，共 \(updated.count) 部有更新" : "")
        await post(title: "剧多 · 新剧更新", body: body,
                   id: "hg.notify.episode.\(Int(Date().timeIntervalSince1970))")
    }

    // MARK: 发送

    private static func post(title: String, body: String, id: String) async {
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        switch status {
        case .notDetermined:
            // 首次需要发通知时才申请权限
            guard (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) == true else { return }
        case .authorized, .provisional, .ephemeral:
            break
        default:
            return   // 用户拒绝过：静默不发
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        try? await center.add(request)
    }
}
