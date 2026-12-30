import Foundation
import JavaScriptCore

// 在 JavaScriptCore 里运行 hgcore.js（GuoDuo 的取源 JS 核心，GPL-3.0，
// 构建时放入 framework，见 README）。本文件只实现 JS 侧约定的 Native
// 宿主桥（网络 / 加密 / 定时器 / kv），业务调用走 HG.*，结果经
// Native.done(callId, json) 回到 Swift。不连作者服务器：没有热更新、
// 没有更新检查、没有反馈上报，JS 核心只连红果/西饭/河马各平台接口。
final class HongGuoCore: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = HongGuoCore()

    /// hgcore.js 是否已随 framework 打包且成功加载。UI 用它给明确报错，
    /// 而不是让每个请求都失败得不明不白。
    private(set) var loadError: String?

    private let queue = DispatchQueue(label: "hongguo.addon.js")
    private var context: JSContext?
    private var callSeq = 0
    private var pending: [Int: CheckedContinuation<Any, Error>] = [:]
    private var requestTasks: [Int: URLSessionTask] = [:]

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    private override init() {
        super.init()
        queue.sync { boot() }
    }

    // MARK: - 启动

    private func boot() {
        guard let scriptURL = Self.scriptURL() else {
            loadError = "未找到 hgcore.js：构建时需把 GuoDuo 的 HongGuo/Resources/hgcore.js 放进插件 Resources/ 再打包（见 README）。"
            NSLog("[HongGuoAddOn] %@", loadError ?? "")
            return
        }
        guard let script = try? String(contentsOf: scriptURL, encoding: .utf8) else {
            loadError = "hgcore.js 读取失败。"
            return
        }
        guard let ctx = JSContext() else {
            loadError = "JavaScriptCore 初始化失败。"
            return
        }
        ctx.exceptionHandler = { _, value in
            NSLog("[HongGuoAddOn] JS 异常: %@", value?.toString() ?? "?")
        }
        installNativeBridge(into: ctx)
        context = ctx
        ctx.evaluateScript(script, withSourceURL: scriptURL)
        if let hg = ctx.objectForKeyedSubscript("HG"), !hg.isUndefined {
            loadError = nil
            NSLog("[HongGuoAddOn] JS 核心就绪")
        } else {
            loadError = "hgcore.js 已加载但没有导出 HG 接口，文件可能不完整或版本不匹配。"
            context = nil
        }
    }

    /// framework 自己的 bundle（不是宿主 Bundle.main）。
    private static func scriptURL() -> URL? {
        let bundle = Bundle(for: HongGuoCore.self)
        if let url = bundle.url(forResource: "hgcore", withExtension: "js") {
            return url
        }
        // 兜底：按可执行文件位置找同目录 hgcore.js（手工组装 framework 时
        // 资源就放在 bundle 根目录，上面一条本应命中）。
        if let exe = bundle.executableURL {
            let candidate = exe.deletingLastPathComponent().appendingPathComponent("hgcore.js")
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    // MARK: - Native 桥

    private func installNativeBridge(into ctx: JSContext) {
        guard let native = JSValue(newObjectIn: ctx) else { return }
        func define(_ name: String, _ block: Any) {
            native.setObject(block, forKeyedSubscript: name as NSString)
        }
        func decode64(_ text: String) -> Data {
            Data(base64Encoded: text) ?? Data()
        }
        // Native 原语出错时把异常抛回 JS，JS 侧 try/catch 能接住。
        func guarded(_ body: () throws -> String) -> String? {
            do {
                return try body()
            } catch {
                context?.exception = JSValue(newErrorFromMessage: error.localizedDescription,
                                             in: context)
                return nil
            }
        }

        define("log", { (text: String) in
            NSLog("[HongGuoAddOn][JS] %@", text)
        } as @convention(block) (String) -> Void)

        define("timer", { [weak self] (id: Int, ms: Double) in
            guard let self else { return }
            let delay = max(0, min(ms, 60_000)) / 1000
            self.queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.context?.objectForKeyedSubscript("__timerFire")?.call(withArguments: [id])
            }
        } as @convention(block) (Int, Double) -> Void)

        define("random", { (count: Int) in
            NativeCrypto.random(count).base64EncodedString()
        } as @convention(block) (Int) -> String)

        define("digest", { (algorithm: String, data: String) -> String? in
            guarded {
                try NativeCrypto.digest(algorithm: algorithm, data: decode64(data))
                    .base64EncodedString()
            }
        } as @convention(block) (String, String) -> String?)

        define("crypt", { (decrypt: Bool, algorithm: String, key: String, iv: String,
                           padding: Bool, data: String) -> String? in
            guarded {
                try NativeCrypto.crypt(decrypt: decrypt, algorithm: algorithm,
                                       key: decode64(key), iv: decode64(iv),
                                       padding: padding, data: decode64(data))
                    .base64EncodedString()
            }
        } as @convention(block) (Bool, String, String, String, Bool, String) -> String?)

        define("gzip", { (data: String) -> String? in
            guarded { try NativeCrypto.gzip(decode64(data)).base64EncodedString() }
        } as @convention(block) (String) -> String?)

        define("gunzip", { (data: String, limit: Int) -> String? in
            guarded {
                try NativeCrypto.gunzip(decode64(data), limit: min(max(limit, 0), 8 * 1024 * 1024))
                    .base64EncodedString()
            }
        } as @convention(block) (String, Int) -> String?)

        define("request", { [weak self] (id: Int, raw: String) in
            self?.performRequest(id: id, raw: raw)
        } as @convention(block) (Int, String) -> Void)

        define("cancel", { [weak self] (id: Int) in
            guard let self else { return }
            self.queue.async {
                self.requestTasks.removeValue(forKey: id)?.cancel()
            }
        } as @convention(block) (Int) -> Void)

        define("kvGet", { (key: String) -> String? in
            HongGuoStore.kvGet(key)
        } as @convention(block) (String) -> String?)

        define("kvSet", { (key: String, value: String) in
            HongGuoStore.kvSet(key, value)
        } as @convention(block) (String, String) -> Void)

        define("kvDel", { (key: String) in
            HongGuoStore.kvDelete(key)
        } as @convention(block) (String) -> Void)

        define("done", { [weak self] (callId: Int, json: String) in
            self?.finish(callId: callId, json: json)
        } as @convention(block) (Int, String) -> Void)

        ctx.setObject(native, forKeyedSubscript: "Native" as NSString)
    }

    // MARK: - 网络（JS transport 约定：Native.request(id, json)，
    // 结果经 __nativeResponse(id, json) 回 JS；不自动跟随跳转）

    private func performRequest(id: Int, raw: String) {
        // 本函数在 JS 队列上被调用（JSContext 所在队列）。
        guard let object = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
              let urlText = object["url"] as? String,
              let url = URL(string: urlText),
              url.scheme == "https" else {
            reply(id: id, payload: ["error": "请求地址无效", "code": "ERR_NETWORK"])
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = (object["method"] as? String) ?? "GET"
        let timeoutMs = (object["timeout"] as? Double) ?? 15_000
        request.timeoutInterval = max(0.5, min(30, timeoutMs / 1000))
        let skippedHeaders: Set<String> = ["host", "connection", "accept-encoding", "content-length"]
        for (name, value) in (object["headers"] as? [String: Any]) ?? [:] {
            if skippedHeaders.contains(name.lowercased()) { continue }
            request.setValue("\(value)", forHTTPHeaderField: name)
        }
        if let body = object["body"] as? String, !body.isEmpty {
            request.httpBody = Data(base64Encoded: body)
        }
        let binary = (object["binary"] as? Bool) == true
        let task = session.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }
            self.queue.async {
                guard self.requestTasks.removeValue(forKey: id) != nil else { return } // 已取消
                if let error = error as NSError? {
                    let timedOut = error.code == NSURLErrorTimedOut
                    self.reply(id: id, payload: [
                        "error": timedOut ? "网络超时，请重试" : "网络请求失败，请检查网络后重试",
                        "code": timedOut ? "ETIMEDOUT" : "ERR_NETWORK",
                    ])
                    return
                }
                let http = response as? HTTPURLResponse
                var headers: [String: Any] = [:]
                if let location = http?.value(forHTTPHeaderField: "Location") {
                    headers["location"] = location
                }
                if let http,
                   let fields = http.allHeaderFields as? [String: String],
                   fields.keys.contains(where: { $0.caseInsensitiveCompare("Set-Cookie") == .orderedSame }) {
                    headers["set-cookie"] = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
                        .map { "\($0.name)=\($0.value)" }
                }
                let status = http?.statusCode ?? 0
                // 与上游桥语义一致：非 2xx 不回正文（跳转靠 Location 头，
                // 错误靠状态码），避免把错误页当数据喂给 JS 解析。
                let payload = (200..<300).contains(status) ? (data ?? Data()) : Data()
                let body = binary ? payload.base64EncodedString()
                                  : String(decoding: payload, as: UTF8.self)
                self.reply(id: id, payload: ["status": status, "headers": headers, "data": body])
            }
        }
        requestTasks[id] = task
        task.resume()
    }

    /// 签名绑定最终 URL：一律不自动跟随跳转，交给 JS 判断。
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    private func reply(id: Int, payload: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return }
        context?.objectForKeyedSubscript("__nativeResponse")?
            .call(withArguments: [id, String(decoding: data, as: UTF8.self)])
    }

    // MARK: - 调用 HG.*

    private func finish(callId: Int, json: String) {
        // Native.done 在 JS 队列上回调。
        guard let continuation = pending.removeValue(forKey: callId) else { return }
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
            continuation.resume(throwing: HongGuoError.message("核心返回无效数据"))
            return
        }
        if (object["ok"] as? Bool) == true {
            continuation.resume(returning: object["value"] ?? NSNull())
        } else {
            let error = object["error"] as? [String: Any]
            continuation.resume(throwing: HongGuoError.js(
                (error?["message"] as? String) ?? "未知错误",
                code: (error?["code"] as? String) ?? ""))
        }
    }

    /// 调用 JS 导出的 HG.<method>(callId, args...)，等 Native.done 回结果。
    func call(_ method: String, _ args: [Any]) async throws -> Any {
        if let loadError {
            throw HongGuoError.message(loadError)
        }
        let callId: Int = queue.sync {
            callSeq += 1
            return callSeq
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    guard let hg = self.context?.objectForKeyedSubscript("HG"), !hg.isUndefined else {
                        continuation.resume(throwing: HongGuoError.message(
                            self.loadError ?? "JS 核心未加载"))
                        return
                    }
                    self.pending[callId] = continuation
                    hg.invokeMethod(method, withArguments: [callId] + args)
                    // 兜底超时：JS 侧卡死也不能让 UI 永远转圈。
                    self.queue.asyncAfter(deadline: .now() + 60) {
                        if let stuck = self.pending.removeValue(forKey: callId) {
                            stuck.resume(throwing: HongGuoError.message("请求超时，请重试"))
                        }
                    }
                }
            }
        } onCancel: {
            queue.async {
                self.context?.objectForKeyedSubscript("HG")?
                    .invokeMethod("cancel", withArguments: [callId])
            }
        }
    }

    func decode<T: Decodable>(_ type: T.Type, _ value: Any) throws -> T {
        let data = try JSONSerialization.data(withJSONObject: value)
        return try JSONDecoder().decode(T.self, from: data)
    }
}

/// HG.* 的类型化封装（多平台发现/搜索/榜单/找剧/联想/分享链接/
/// 剧集/取源/弹幕/评论/统计/详情补充/选季/剧评，全部匿名，
/// 不调任何 account* 登录接口）。参数形状对照 GuoDuo
/// core/entry.js 的 HG 方法签名与果多 HGAPI 调用处。
enum HongGuoAPI {
    private static var core: HongGuoCore { HongGuoCore.shared }

    static var coreLoadError: String? { core.loadError }

    /// 频道浏览。category 传红果频道或 "xifan"/"hema"，
    /// genre 是上一页返回的题材 slug（红果分类/西饭/河马目录），
    /// 空串 = 默认题材。返回页带 genres 供 UI 渲染题材筛选。
    static func browse(category: HGBrowseCategory, page: Int,
                       genre: String = "") async throws -> HGPage {
        try core.decode(HGPage.self,
                        try await core.call("browse", [category.rawValue, page, genre]))
    }

    /// 三片源搜索。红果走 App 签名搜索（cursor 续页），
    /// 西饭/河马按页码翻（cursor 忽略、返回无 cursor）。
    static func search(keyword: String, source: HGSourceKind = .hongguo,
                       page: Int, cursor: HGSearchCursor?) async throws -> HGPage {
        let cursorText = cursor.flatMap {
            try? String(decoding: JSONEncoder().encode($0), as: UTF8.self)
        } ?? ""
        return try core.decode(HGPage.self,
                               try await core.call("search",
                                                   [keyword, page, cursorText, source.rawValue]))
    }

    /// 粘贴红果分享链接/口令 → 剧集编号（只认 URL 参数与
    /// /player/ 路径，JS 侧跟随有限跳跳转解析）。
    static func resolveShare(text: String) async throws -> String {
        struct R: Decodable { let series_id: String }
        return try core.decode(R.self,
                               try await core.call("resolveShare", [text])).series_id
    }

    /// 官方榜单（红果）：zone 分区、board 榜，offset/session 续页；
    /// 第 1 页带回榜单目录 zones。
    static func rank(zone: String, board: String,
                     offset: Int, session: String) async throws -> HGRankPage {
        try core.decode(HGRankPage.self,
                        try await core.call("rank", [zone, board, offset, session]))
    }

    /// 找剧（红果）：select 单选字典（genre/sort/online_time/
    /// category_dim_theme 等，键名见 catalog-more.cjs FIND_KEYS），
    /// offset/session 续页；第 1 页带回筛选项 filters。
    static func find(select: [String: String],
                     offset: Int, session: String) async throws -> HGFindPage {
        let json = (try? String(decoding: JSONEncoder().encode(select),
                                as: UTF8.self)) ?? "{}"
        return try core.decode(HGFindPage.self,
                               try await core.call("find", [json, offset, session]))
    }

    /// 搜索联想词（红果）。
    static func suggest(query: String) async throws -> [String] {
        struct R: Decodable { let results: [String] }
        return try core.decode(R.self,
                               try await core.call("suggest", [query])).results
    }

    /// 搜索联想条目（红果，带类型/封面/小字）。
    static func suggestItems(query: String) async throws -> [HGSuggestItem] {
        struct R: Decodable { var items: [HGSuggestItem]? }
        return try core.decode(R.self,
                               try await core.call("suggest", [query])).items ?? []
    }

    /// 全集列表。西饭/河马靠编号前缀在 JS 内路由，锁定集带
    /// locked 标记；红果走 App 详情接口拿全集。
    static func episodes(seriesID: String) async throws -> HGDetail {
        try core.decode(HGDetail.self, try await core.call("episodes", [seriesID]))
    }

    /// 取源。西饭/河马免费集单档直链，锁定集 JS 抛 LOCKED；
    /// 红果多档 variants 供选清晰度。
    static func source(vid: String) async throws -> HGSource {
        try core.decode(HGSource.self, try await core.call("source", [vid, "auto"]))
    }

    /// 整剧统计（红果）：追剧数/播放量 + 每集评论数/点赞数。
    static func stats(seriesID: String) async throws -> HGSeriesStats {
        try core.decode(HGSeriesStats.self,
                        try await core.call("stats", [seriesID]))
    }

    /// 详情补充（红果）：播放/在追/热度/演员/第几季/系列编号等。
    static func seriesInfo(seriesID: String) async throws -> HGSeriesInfo {
        try core.decode(HGSeriesInfo.self,
                        try await core.call("seriesInfo", [seriesID]))
    }

    /// 系列剧选季（红果）；album 可传 seriesInfo 的 album，
    /// 空串时 JS 自己查。不是系列剧返回空 results。
    static func seasons(seriesID: String, album: String? = nil) async throws -> HGSeasons {
        try core.decode(HGSeasons.self,
                        try await core.call("seasons", [seriesID, album ?? ""]))
    }

    /// 剧评（整部剧，红果），offset 续页。
    static func reviews(seriesID: String, offset: Int) async throws -> HGSeriesReviews {
        try core.decode(HGSeriesReviews.self,
                        try await core.call("reviews", [seriesID, offset]))
    }

    /// 弹幕（只有红果有）。非红果直接回空，不发请求。
    static func danmaku(seriesID: String, vid: String, durationMs: Int) async throws -> [HGDanmakuItem] {
        guard HGSourceKind(id: seriesID).supportsDanmakuAndComments else { return [] }
        let page = try core.decode(
            HGDanmakuPage.self,
            try await core.call("danmaku", [seriesID, vid, 0, max(durationMs, 30_000)]))
        return page.items.sorted { $0.time < $1.time }
    }

    /// 分集评论（只有红果有）。非红果直接回空页，不发请求。
    static func comments(seriesID: String, vid: String,
                         offset: Int, cursor: String?) async throws -> HGCommentsPage {
        guard HGSourceKind(id: seriesID).supportsDanmakuAndComments else {
            return HGCommentsPage(total: 0, items: [], hasMore: false, cursor: nil)
        }
        return try core.decode(HGCommentsPage.self,
                               try await core.call("comments",
                                                   [seriesID, vid, offset, cursor ?? ""]))
    }
}
