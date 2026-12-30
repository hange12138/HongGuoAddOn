import SwiftUI
import UIKit

/// 刷剧页入参（首页按此导航）：一列剧，一屏一部。
struct FeedRequest: Hashable {
    let series: [HGSeries]
}

/// 抖音/红果式上滑刷剧：全屏竖滑分页，一屏一部剧，滑到哪播
/// 到哪（第 1 集或继续观看进度集，集内自动连播/选集同播放页）。
///
/// 分页实现：自定义 DragGesture 分页（不用 TabView 旋转法，
/// 安全区/导航栏不别扭），跟手位移 + 松手按位移/甩动速度吸附
/// 到相邻屏，一次只翻一屏，首尾橡皮筋。
///
/// 省电：只渲染当前屏 ±1；只有当前屏建播放器并播放，下一屏
/// 只预加载当前集（PlayerController.preloadCurrentEpisode，
/// utility 优先级，切过去命中缓存），上一屏/更远不建播放器、
/// 不拉数据；切屏即 stop 上一屏（停播、存进度、取消预加载、
/// 释放音频会话）。每屏的视频/弹幕/进度是独立观察 controller
/// 的小视图，整屏不随播放进度重绘。
struct FeedView: View {
    let request: FeedRequest

    @State private var currentIndex = 0
    @State private var dragOffset: CGFloat = 0

    var body: some View {
        Group {
            if request.series.isEmpty {
                emptyState
            } else {
                GeometryReader { geometry in
                    ZStack {
                        Color.black
                        ForEach(Array(request.series.enumerated()),
                                id: \.offset) { index, series in
                            if abs(index - currentIndex) <= 1 {
                                FeedPageView(series: series,
                                             isActive: index == currentIndex,
                                             isNext: index == currentIndex + 1)
                                    .frame(width: geometry.size.width,
                                           height: geometry.size.height)
                                    .offset(y: CGFloat(index - currentIndex)
                                            * geometry.size.height + dragOffset)
                            }
                        }
                    }
                    .frame(width: geometry.size.width,
                           height: geometry.size.height)
                    .clipped()
                    .contentShape(Rectangle())
                    .simultaneousGesture(pagingGesture(height: geometry.size.height))
                }
                .background(Color.black.ignoresSafeArea())
            }
        }
        .navigationTitle("刷剧")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "film")
                .font(.largeTitle)
                .foregroundColor(.secondary)
            Text("暂无可刷的剧")
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground).ignoresSafeArea())
    }

    // MARK: - 竖滑分页

    /// 与屏内点按/按钮共存：simultaneousGesture 不抢按钮点按，
    /// 位移过 16 才开始跟手；松手位移过 60 或快速甩动翻一屏，
    /// 否则回弹。横向为主的滑动不翻屏。
    private func pagingGesture(height: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 16)
            .onChanged { value in
                var offset = value.translation.height
                let atFirst = currentIndex == 0 && offset > 0
                let atLast = currentIndex == request.series.count - 1 && offset < 0
                if atFirst || atLast {
                    offset *= 0.35
                }
                dragOffset = max(-height, min(height, offset))
            }
            .onEnded { value in
                let translation = value.translation.height
                let predicted = value.predictedEndTranslation.height
                let vertical = abs(translation) >= abs(value.translation.width) * 0.7
                var target = currentIndex
                if vertical, translation < -60 || (translation < -24 && predicted < -220) {
                    target = min(currentIndex + 1, request.series.count - 1)
                } else if vertical, translation > 60 || (translation > 24 && predicted > 220) {
                    target = max(currentIndex - 1, 0)
                }
                withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                    currentIndex = target
                    dragOffset = 0
                }
            }
    }
}

/// 刷剧一屏：一部剧的海报/视频 + 左下信息（剧名点进详情）+
/// 右侧点赞/收藏/评论/选集 + 底部细进度条。
/// 播放全走 PlayerController（与播放页同一套：预加载下一集、
/// 弹幕、续播、自动连播），本屏只管生命周期：
/// 当前屏 start，下一屏只预加载，其余 stop 释放。
private struct FeedPageView: View {
    let series: HGSeries
    let isActive: Bool
    let isNext: Bool

    @State private var detail: HGDetail?
    @State private var loadingDetail = false
    @State private var errorText: String?
    @State private var controller: PlayerController?
    @State private var controllerStarted = false
    @State private var isOnScreen = false
    @State private var liked: Bool
    @State private var favorited: Bool
    @State private var sheet: FeedSheet?
    @State private var heartScale: CGFloat = 0.6
    @State private var heartOpacity: Double = 0
    @State private var lastTapAt: Date?
    @State private var pendingTapWork: DispatchWorkItem?
    @Environment(\.scenePhase) private var scenePhase

    init(series: HGSeries, isActive: Bool, isNext: Bool) {
        self.series = series
        self.isActive = isActive
        self.isNext = isNext
        _liked = State(initialValue: ReactionStore.isLiked(seriesID: series.series_id))
        _favorited = State(initialValue: ReactionStore.isFavorited(seriesID: series.series_id))
    }

    var body: some View {
        ZStack {
            Color.black
            // 海报垫底：取集数/取源期间先看海报，视频就绪后盖上。
            CoverImage(url: series.coverURL, cornerRadius: 0)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            if let controller {
                PlayerStage(controller: controller)
            }
            tapLayer
            if let controller {
                PlayerStatusLayer(controller: controller)
            } else if detail == nil {
                detailStatus
            }
            Image(systemName: "heart.fill")
                .font(.system(size: 88))
                .foregroundColor(.red)
                .shadow(color: Color.black.opacity(0.4), radius: 12, y: 4)
                .scaleEffect(heartScale)
                .opacity(heartOpacity)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .bottom) { bottomOverlay }
        .sheet(item: $sheet) { item in
            switch item {
            case .comments(let vid, let number):
                CommentsView(seriesID: series.series_id, vid: vid,
                             episodeNumber: number)
            case .episodes:
                if let detail {
                    EpisodePickerSheet(title: detail.series_title,
                                       episodes: detail.episodes,
                                       currentIndex: controller?.index ?? 0) { index in
                        controller?.load(index: index, startAt: 0)
                    }
                }
            }
        }
        .task(id: series.series_id) { await loadDetail() }
        .onAppear {
            isOnScreen = true
            syncPlayback()
        }
        .onDisappear {
            // 翻出窗口 / 进详情页 / 退出刷剧：停播释放，回来再续。
            isOnScreen = false
            pendingTapWork?.cancel()
            controller?.stop()
            controllerStarted = false
        }
        .onChange(of: isActive) { _ in syncPlayback() }
        .onChange(of: isNext) { _ in syncPlayback() }
        .onChange(of: scenePhase) { phase in
            if phase == .background, isActive {
                controller?.pauseForBackground()
            }
        }
    }

    // MARK: - 底部信息区 + 右侧按钮 + 细进度

    private var bottomOverlay: some View {
        ZStack(alignment: .bottom) {
            PlayerBottomScrim(height: 300)
            VStack(spacing: 8) {
                HStack(alignment: .bottom, spacing: 12) {
                    infoBlock
                    PlayerActionRail(
                        seriesID: series.series_id,
                        liked: $liked,
                        favorited: $favorited,
                        commentEnabled: controller?.episode != nil,
                        showComment: series.source.supportsDanmakuAndComments,
                        episodesEnabled: detail != nil,
                        onComment: {
                            if let episode = controller?.episode {
                                sheet = .comments(vid: episode.vid,
                                                  number: episode.number)
                            }
                        },
                        onEpisodes: { sheet = .episodes })
                }
                if let controller {
                    FeedThinProgress(controller: controller)
                } else {
                    Color.clear.frame(height: 3)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
        }
        // 非当前屏（拖动中露出的邻屏）不响应点按，免得误触。
        .allowsHitTesting(isActive)
    }

    @ViewBuilder
    private var infoBlock: some View {
        if let controller, let detail {
            FeedInfoBlock(controller: controller, series: series,
                          totalCount: detail.episodes.count)
        } else {
            PlayerInfoBlock(episodeText: placeholderEpisodeText,
                            subtitle: subtitleText) {
                titleLink
            }
        }
    }

    private var titleLink: some View {
        NavigationLink(value: series) {
            HStack(spacing: 4) {
                Text(series.series_title)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Image(systemName: "chevron.right")
                    .font(.caption.bold())
            }
        }
        .buttonStyle(.plain)
    }

    private var placeholderEpisodeText: String {
        if let detail {
            return "共\(detail.episodes.count)集"
        }
        if let count = series.episode_count, count > 0 {
            return "全\(count)集"
        }
        return "加载中…"
    }

    private var subtitleText: String? {
        if let tags = series.tags, !tags.isEmpty {
            return tags.joined(separator: " · ")
        }
        return series.description
    }

    /// 集数拉取中 / 失败重试（失败只影响本屏，不崩整页）。
    @ViewBuilder
    private var detailStatus: some View {
        if let errorText {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(.orange)
                    .font(.title2)
                Text(errorText)
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
                Button("重试") {
                    Task { await loadDetail(force: true) }
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 18)
            .darkCapsule(cornerRadius: 18)
            .padding(.horizontal, 40)
        } else {
            VStack(spacing: 12) {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(.white)
                Text("加载剧集…")
                    .font(.footnote)
                    .foregroundColor(.white)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
            .darkCapsule(cornerRadius: 18)
            .allowsHitTesting(false)
        }
    }

    // MARK: - 点按（单击暂停/播放，双击点赞）

    /// 在视频之上、信息/按钮之下：按钮区触摸不落到这里，
    /// 其余区域单击切换播放、双击点赞。分页拖动由外层
    /// simultaneousGesture 处理，这里位移大了直接忽略。
    private var tapLayer: some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onEnded { value in
                        guard isActive,
                              abs(value.translation.width) < 12,
                              abs(value.translation.height) < 12 else { return }
                        handleTap()
                    }
            )
    }

    private func handleTap() {
        let now = Date()
        if let last = lastTapAt, now.timeIntervalSince(last) < 0.32 {
            pendingTapWork?.cancel()
            lastTapAt = nil
            if !liked {
                liked = true
                ReactionStore.setLiked(true, seriesID: series.series_id)
            }
            burstHeart()
            return
        }
        lastTapAt = now
        let work = DispatchWorkItem {
            lastTapAt = nil
            guard let controller, case .ready = controller.phase else { return }
            controller.togglePlay()
        }
        pendingTapWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32, execute: work)
    }

    private func burstHeart() {
        heartScale = 0.6
        heartOpacity = 1
        withAnimation(.spring(response: 0.32, dampingFraction: 0.55)) {
            heartScale = 1.15
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            withAnimation(.easeOut(duration: 0.3)) {
                heartOpacity = 0
                heartScale = 1.3
            }
        }
    }

    // MARK: - 数据与播放生命周期

    @MainActor
    private func loadDetail(force: Bool = false) async {
        if force { errorText = nil }
        guard detail == nil, !loadingDetail else { return }
        loadingDetail = true
        do {
            let fetched = try await HongGuoAPI.episodes(seriesID: series.series_id)
            if fetched.episodes.isEmpty {
                throw HongGuoError.message("暂无可播剧集")
            }
            if fetched.firstPlayableIndex == nil {
                throw HongGuoError.message("本剧暂无可播的免费集（付费集锁定）")
            }
            detail = fetched
            errorText = nil
        } catch is CancellationError {
            // 翻出窗口被取消：不记错误，回来重新拉。
        } catch {
            errorText = error.localizedDescription
        }
        loadingDetail = false
        syncPlayback()
    }

    /// 按位置同步播放状态：当前屏播放、下一屏只预加载、
    /// 其余停播释放。集数未拉到时什么都不建。
    private func syncPlayback() {
        guard let detail else { return }
        if controller == nil {
            guard isOnScreen, isActive || isNext else { return }
            controller = makeController(detail: detail)
        }
        guard let controller else { return }
        if isActive, isOnScreen {
            if !controllerStarted {
                controllerStarted = true
                controller.start()
            }
        } else if isNext, isOnScreen {
            if controllerStarted {
                controllerStarted = false
                controller.stop()
            }
            controller.preloadCurrentEpisode()
        } else {
            controllerStarted = false
            controller.stop()
        }
    }

    /// 起播集：有继续观看记录且那集可播就续到那集那秒，
    /// 否则第一集可播集（跳过西饭/河马锁定集）。
    private func makeController(detail: HGDetail) -> PlayerController {
        var startIndex = detail.firstPlayableIndex ?? 0
        var startAt: Double = 0
        if let record = HistoryStore.record(for: series.series_id),
           let index = detail.episodes.firstIndex(where: { $0.vid == record.episodeVID }),
           !detail.episodes[index].isLocked {
            startIndex = index
            startAt = record.position
        }
        return PlayerController(request: PlayerRequest(
            seriesID: detail.series_id,
            title: detail.series_title,
            cover: detail.cover ?? series.cover,
            episodes: detail.episodes,
            startIndex: startIndex,
            startAt: startAt))
    }
}

private enum FeedSheet: Identifiable, Equatable {
    case comments(vid: String, number: Int)
    case episodes

    var id: String {
        switch self {
        case .comments(let vid, _): return "comments-\(vid)"
        case .episodes: return "episodes"
        }
    }
}

/// 当前集数随 controller 变，单独观察它，整屏不重绘。
private struct FeedInfoBlock: View {
    @ObservedObject var controller: PlayerController
    let series: HGSeries
    let totalCount: Int

    var body: some View {
        PlayerInfoBlock(
            episodeText: "第\(controller.episode?.number ?? 1)集 · 共\(totalCount)集",
            subtitle: subtitleText) {
                NavigationLink(value: series) {
                    HStack(spacing: 4) {
                        Text(series.series_title)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Image(systemName: "chevron.right")
                            .font(.caption.bold())
                    }
                }
                .buttonStyle(.plain)
            }
    }

    private var subtitleText: String? {
        if let tags = series.tags, !tags.isEmpty {
            return tags.joined(separator: " · ")
        }
        return series.description
    }
}

/// 底部细进度条（只显示不拖动，拖动去播放页/选集）。
private struct FeedThinProgress: View {
    @ObservedObject var controller: PlayerController

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.25))
                Capsule().fill(Color.white)
                    .frame(width: geometry.size.width * fraction)
            }
        }
        .frame(height: 3)
    }

    private var fraction: CGFloat {
        guard controller.duration > 0 else { return 0 }
        return CGFloat(min(max(controller.currentTime / controller.duration, 0), 1))
    }
}
