import SwiftUI
import AVFoundation
import UIKit

@MainActor
final class PlayerController: ObservableObject {
    enum Phase: Equatable {
        case loading(progress: Double?)
        case ready
        case failed(String)
    }

    let request: PlayerRequest
    let player = AVPlayer()

    @Published var phase: Phase = .loading(progress: nil)
    @Published var index: Int
    @Published var isPlaying = false
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var danmaku: [HGDanmakuItem] = []
    @Published var danmakuEnabled: Bool {
        didSet { HongGuoStore.danmakuEnabled = danmakuEnabled }
    }
    /// 当前倍速（默认读设置，播放页改了写回设置，切集保持）。
    @Published var rate: Double
    /// 当前清晰度（默认读设置，播放页临时切只影响本次播放，
    /// 不写回默认；预加载与切集沿用当前档）。
    @Published var quality: HongGuoQuality

    private var prepareTask: Task<Void, Never>?
    private var prepareVID: String?
    /// 下一集预加载任务，按 vid 登记。任务结束（含被取消后收尾写缓存）
    /// 前登记不清除：切到该集时先等它收尾再 prepare，保证同一 vid
    /// 永远只有一个 prepare 在跑，不会抢同一份 .part 缓存文件。
    private var preloadTasks: [String: Task<Void, Never>] = [:]
    private var danmakuTask: Task<Void, Never>?
    private var timeObserver: Any?
    private var finishObserver: NSObjectProtocol?
    private var audioSessionActive = false
    private var lastSavedAt = Date.distantPast
    private var stopped = false
    /// 是否 start 过。刷剧页下一屏只预加载不 start，靠它区分
    /// 「预备中」和「播放中」，避免预加载与本集 prepare 抢同一 vid。
    private var hasStarted = false

    init(request: PlayerRequest) {
        self.request = request
        self.index = min(max(request.startIndex, 0), max(request.episodes.count - 1, 0))
        self.danmakuEnabled = HongGuoStore.danmakuEnabled
        self.rate = HongGuoStore.rate
        self.quality = HongGuoStore.quality
        player.automaticallyWaitsToMinimizeStalling = true
    }

    var episode: HGEpisode? {
        guard request.episodes.indices.contains(index) else { return nil }
        return request.episodes[index]
    }

    /// 所属平台（编号前缀推导）：西饭/河马无弹幕评论、付费集锁定。
    var source: HGSourceKind { HGSourceKind(id: request.seriesID) }
    var supportsDanmakuAndComments: Bool { source.supportsDanmakuAndComments }

    /// 上/下一可播集下标（跳过西饭/河马锁定集，红果无锁定集时
    /// 与相邻集一致）。
    var previousPlayableIndex: Int? {
        request.episodes[..<index].lastIndex { !$0.isLocked }
    }
    var nextPlayableIndex: Int? {
        guard index + 1 < request.episodes.count else { return nil }
        return request.episodes[(index + 1)...].firstIndex { !$0.isLocked }
    }
    var hasPrevious: Bool { previousPlayableIndex != nil }
    var hasNext: Bool { nextPlayableIndex != nil }

    // MARK: - 生命周期

    func start() {
        hasStarted = true
        installObservers()
        if stopped {
            // 宿主保留页面 VC：边缘回桌面后从卡片/图标重开，同一个
            // 播放页会再次出现。stop() 已释放播放器，这里在原集原
            // 进度重新加载（缓存命中则秒开），而不是留一个死播放器。
            stopped = false
            load(index: index, startAt: currentTime)
        } else if case .loading = phase, player.currentItem == nil {
            load(index: index, startAt: request.startAt)
        }
    }

    /// 页面消失 / 划卡关闭时调用：停播放、存进度、释放音频会话。
    func stop() {
        guard !stopped else {
            // stop 之后登记的预加载（刷剧页下一屏预备）也要能取消。
            for task in preloadTasks.values { task.cancel() }
            return
        }
        stopped = true
        saveProgress(force: true)
        prepareTask?.cancel()
        // 预加载一并取消；登记保留到任务真正收尾（解密写缓存阶段
        // 取消不掉），重开同集时 load 会先等它，避免同 vid 并发。
        for task in preloadTasks.values { task.cancel() }
        danmakuTask?.cancel()
        player.pause()
        isPlaying = false
        NowPlayingCenter.clear(ifOwner: self)
        player.replaceCurrentItem(with: nil)
        removeObservers()
        deactivateAudioSession()
    }

    /// 切后台：默认暂停并存进度；听书模式开着则继续出声
    /// （依赖宿主后台音频模式），只存进度。
    func pauseForBackground() {
        if HongGuoStore.backgroundPlayEnabled {
            saveProgress(force: true)
            return
        }
        guard isPlaying else { return }
        player.pause()
        isPlaying = false
        saveProgress(force: true)
    }

    // MARK: - 选集 / 播放控制

    func load(index newIndex: Int, startAt: Double) {
        guard request.episodes.indices.contains(newIndex) else { return }
        saveProgress(force: true)
        index = newIndex
        stopped = false
        phase = .loading(progress: nil)
        currentTime = 0
        duration = 0
        danmaku = []
        player.pause()
        isPlaying = false
        player.replaceCurrentItem(with: nil)
        danmakuTask?.cancel()

        let episode = request.episodes[newIndex]
        if episode.isLocked {
            // 锁定集（西饭/河马付费集）不取源，直接明示。
            prepareTask?.cancel()
            phase = .failed("第\(episode.number)集为\(source.title)付费集，当前锁定，暂无法解锁")
            return
        }
        // 同一 vid 上若还有未收尾的任务（上一轮 prepare 被取消但
        // 正在解密写缓存、或本集正是预加载的那集），先等它结束
        // 再 prepare：命中缓存秒开，且绝不并发抢同一 vid。
        var settling: [Task<Void, Never>] = []
        if prepareVID == episode.vid, let previous = prepareTask {
            settling.append(previous)
        }
        if let preload = preloadTasks[episode.vid] {
            settling.append(preload)
        }
        prepareTask?.cancel()
        // 预加载只保留「本集（等它收尾）」和「本集的下一集
        // （重试同集时仍然有用）」，其余取消，省流量省电。
        var keepVIDs: Set<String> = [episode.vid]
        if newIndex + 1 < request.episodes.count {
            keepVIDs.insert(request.episodes[newIndex + 1].vid)
        }
        for (vid, task) in preloadTasks where !keepVIDs.contains(vid) {
            task.cancel()
        }

        prepareVID = episode.vid
        prepareTask = Task { [weak self] in
            for task in settling { await task.value }
            guard let self, !Task.isCancelled else { return }
            do {
                let prepared = try await EpisodePreparer.prepare(vid: episode.vid, quality: quality) { value in
                    Task { @MainActor [weak self] in
                        guard let self, case .loading = self.phase else { return }
                        self.phase = .loading(progress: value)
                    }
                }
                guard !Task.isCancelled else { return }
                self.beginPlayback(prepared: prepared, startAt: startAt,
                                   episodeVID: episode.vid)
                self.loadDanmaku(episode: episode)
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                self.phase = .failed(error.localizedDescription)
            }
        }
    }

    func retry() {
        let startAt = currentTime > 5 ? currentTime : 0
        load(index: index, startAt: startAt)
    }

    func playPrevious() {
        guard let target = previousPlayableIndex else { return }
        load(index: target, startAt: 0)
    }

    func playNext() {
        guard let target = nextPlayableIndex else { return }
        load(index: target, startAt: 0)
    }

    func togglePlay() {
        if isPlaying {
            player.pause()
            isPlaying = false
            saveProgress(force: true)
        } else {
            activateAudioSession()
            player.play()
            player.rate = Float(rate)
            isPlaying = true
        }
        NowPlayingCenter.publish(controller: self)
    }

    /// 改倍速：立即生效并写回默认（对齐 GuoDuo）。
    func setRate(_ newRate: Double) {
        rate = newRate
        HongGuoStore.rate = newRate
        if isPlaying {
            player.rate = Float(newRate)
        }
        NowPlayingCenter.publish(controller: self)
    }

    /// 临时切清晰度：原集原进度重新取源（加密档要整集下载，
    /// 会等一会儿；已缓存过该档则秒开）。
    func setQuality(_ newQuality: HongGuoQuality) {
        guard newQuality != quality else { return }
        quality = newQuality
        load(index: index, startAt: currentTime)
    }

    func seek(to seconds: Double) {
        guard duration > 0 else { return }
        let target = min(max(seconds, 0), duration)
        currentTime = target
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
        NowPlayingCenter.publish(controller: self)
    }

    // MARK: - 内部

    private func beginPlayback(prepared: PreparedEpisode, startAt: Double,
                               episodeVID: String) {
        let asset: AVURLAsset
        switch prepared {
        case .stream(let url, let headers):
            asset = AVURLAsset(url: url,
                               options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        case .file(let url):
            asset = AVURLAsset(url: url)
        }
        let item = AVPlayerItem(asset: asset)
        player.replaceCurrentItem(with: item)
        phase = .ready
        activateAudioSession()
        Task { [weak self] in
            guard let self else { return }
            if let loaded = try? await asset.load(.duration) {
                let seconds = CMTimeGetSeconds(loaded)
                if seconds.isFinite, seconds > 0, self.episode?.vid == episodeVID {
                    self.duration = seconds
                }
            }
            // 等时长期间用户可能已切集/退出，别把旧集播出声。
            guard !self.stopped, self.episode?.vid == episodeVID else { return }
            // 续播点离结尾太近就从头播，避免一打开就跳下一集。
            if startAt > 5, self.duration == 0 || startAt < self.duration - 10 {
                self.seek(to: startAt)
            }
            self.player.play()
            self.player.rate = Float(self.rate)
            self.isPlaying = true
            NowPlayingCenter.publish(controller: self)
            self.saveProgress(force: true)
            // 本集已开播，后台预加载下一集：加密集提前下载解密进
            // 缓存，切集秒开；未加密流播只多一次取源，不落缓存。
            self.preloadNextEpisode()
        }
    }

    /// 预加载下一集。失败静默（真切过去时 prepare 会再试并报错）；
    /// 已有同 vid 任务在跑/收尾就不重复发起。
    private func preloadNextEpisode() {
        guard HongGuoStore.preloadEnabled, !stopped,
              let next = nextPlayableIndex else { return }
        preload(vid: request.episodes[next].vid)
    }

    /// 只预备当前集、不播放：刷剧页给下一屏用。走同一份
    /// preloadTasks 登记，之后 start → load 会先等它收尾再
    /// prepare（命中缓存秒开），绝不与它并发抢同一 vid。
    /// 播放中/加载中调用直接忽略，防止和本集 prepare 竞态。
    func preloadCurrentEpisode() {
        guard HongGuoStore.preloadEnabled, !hasStarted || stopped,
              let episode, !episode.isLocked else { return }
        preload(vid: episode.vid)
    }

    private func preload(vid: String) {
        guard preloadTasks[vid] == nil else { return }
        preloadTasks[vid] = Task(priority: .utility) { [weak self] in
            _ = try? await EpisodePreparer.prepare(vid: vid, quality: quality) { _ in }
            self?.clearPreload(vid: vid)
        }
    }

    private func clearPreload(vid: String) {
        preloadTasks[vid] = nil
    }

    private func loadDanmaku(episode: HGEpisode) {
        // 弹幕只有红果有，西饭/河马不发请求。
        guard supportsDanmakuAndComments else { return }
        danmakuTask = Task { [weak self] in
            guard let self else { return }
            // 时长未知时先按 3 分钟拉，JS 核心内部会按真实时长收窗。
            let durationMs = Int(max(self.duration, 180) * 1000)
            if let items = try? await HongGuoAPI.danmaku(
                seriesID: self.request.seriesID, vid: episode.vid,
                durationMs: durationMs), !Task.isCancelled {
                self.danmaku = items
            }
            // 弹幕失败不打扰看剧，静默无弹幕。
        }
    }

    private func installObservers() {
        guard timeObserver == nil else { return }
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) {
            [weak self] time in
            guard let self else { return }
            let seconds = CMTimeGetSeconds(time)
            if seconds.isFinite {
                self.currentTime = seconds
            }
            if let itemDuration = self.player.currentItem?.duration {
                let total = CMTimeGetSeconds(itemDuration)
                if total.isFinite, total > 0 {
                    self.duration = total
                }
            }
            if self.isPlaying {
                self.saveProgress(force: false)
            }
        }
        finishObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] note in
            guard let self,
                  let item = note.object as? AVPlayerItem,
                  item === self.player.currentItem else { return }
            self.isPlaying = false
            self.saveProgress(force: true)
            if HongGuoStore.autoNextEnabled, self.hasNext {
                self.playNext()
            }
        }
    }

    private func removeObservers() {
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        if let finishObserver {
            NotificationCenter.default.removeObserver(finishObserver)
            self.finishObserver = nil
        }
    }

    private func saveProgress(force: Bool) {
        guard let episode, currentTime > 1 else { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastSavedAt) > 5 else { return }
        lastSavedAt = now
        // 播完（或接近播完）记到下一集开头，继续观看不回放结尾。
        var recordEpisode = episode
        var position = currentTime
        if duration > 0, currentTime > duration - 10,
           let next = nextPlayableIndex {
            recordEpisode = request.episodes[next]
            position = 0
        }
        HistoryStore.save(WatchRecord(
            seriesID: request.seriesID,
            title: request.title,
            cover: request.cover,
            episodeVID: recordEpisode.vid,
            episodeNumber: recordEpisode.number,
            position: position,
            duration: duration,
            updatedAt: now.timeIntervalSince1970))
    }

    private func activateAudioSession() {
        guard !audioSessionActive else { return }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try AVAudioSession.sharedInstance().setActive(true)
            audioSessionActive = true
        } catch {
            NSLog("[HongGuoAddOn] 音频会话激活失败: %@", error.localizedDescription)
        }
    }

    private func deactivateAudioSession() {
        guard audioSessionActive else { return }
        audioSessionActive = false
        try? AVAudioSession.sharedInstance()
            .setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// 播放页（GuoDuo / 抖音式布局）：全屏黑底视频，底部深色渐变
/// scrim 上左下信息区（剧名 + 集数）、右侧竖排按钮（点赞/收藏/
/// 评论/选集）、最底进度行（播放/进度/时间/弹幕/全屏）。
/// 视频上不做实时模糊，控件全是半透明深色，省电；选集/评论
/// sheet 是系统 chrome，跟随深浅色。
/// 手势（竖滑切集跟手、双击暂停、单击显隐、自动隐藏）与原版
/// 一致：手势层在视频之上、控件之下，控件 overlay 只占自身
/// 区域，scrim 与信息区不拦截触摸。
struct PlayerView: View {
    let request: PlayerRequest

    @StateObject private var controller: PlayerController
    @State private var controlsVisible = true
    @State private var sheet: PlayerSheet?
    @State private var isFullscreen = false
    @State private var scrubbing = false
    @State private var liked: Bool
    @State private var favorited: Bool
    /// 竖滑跟手位移（已阻尼），只作用于视频/弹幕层。
    @State private var dragOffset: CGFloat = 0
    /// 切集滑出动画进行中，忽略新手势，避免连滑串集。
    @State private var isSwitching = false
    @State private var isOnScreen = false
    @State private var toastText: String?
    @State private var lastTapAt: Date?
    @State private var pendingTapWork: DispatchWorkItem?
    @State private var hideControlsWork: DispatchWorkItem?
    @State private var toastWork: DispatchWorkItem?
    @Environment(\.scenePhase) private var scenePhase

    init(request: PlayerRequest) {
        self.request = request
        _controller = StateObject(wrappedValue: PlayerController(request: request))
        _liked = State(initialValue: ReactionStore.isLiked(seriesID: request.seriesID))
        _favorited = State(initialValue: ReactionStore.isFavorited(seriesID: request.seriesID))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PlayerStage(controller: controller, fullscreen: isFullscreen)
                .offset(y: dragOffset)
            // 手势层在视频/弹幕之上、控件之下。控件是 overlay
            // 底部区，只占自身区域：区外触摸全落到手势层，区内
            // 按钮/进度条优先，不再有全屏层拦截竖滑。
            gestureLayer
            PlayerStatusLayer(controller: controller)
            if let toastText {
                Text(toastText)
                    .font(.headline)
                    .foregroundColor(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .darkCapsule(cornerRadius: 22)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }
        }
        .overlay(alignment: .top) { dragHint }
        .overlay(alignment: .bottom) {
            if controlsVisible {
                bottomControls
                    .transition(.opacity)
            }
        }
        .navigationTitle(request.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(isFullscreen ? .hidden : .visible, for: .navigationBar)
        .statusBarHidden(isFullscreen)
        .onAppear {
            isOnScreen = true
            controller.start()
            showEpisodeToast()
            scheduleControlsAutoHide()
        }
        .onDisappear {
            isOnScreen = false
            pendingTapWork?.cancel()
            hideControlsWork?.cancel()
            toastWork?.cancel()
            controller.stop()
            setFullscreen(false)
        }
        .onChange(of: scenePhase) { phase in
            if phase == .background {
                controller.pauseForBackground()
            }
        }
        .onChange(of: controller.index) { _ in
            // 上滑/下滑/选集/自动下一集统一走这里提示集数。
            showEpisodeToast()
        }
        .onChange(of: controller.isPlaying) { playing in
            if playing {
                scheduleControlsAutoHide()
            } else {
                // 暂停时控件常驻，方便继续操作。
                hideControlsWork?.cancel()
            }
        }
        .onChange(of: sheet) { open in
            if open != nil {
                hideControlsWork?.cancel()
            } else {
                scheduleControlsAutoHide()
            }
        }
        .sheet(item: $sheet) { item in
            switch item {
            case .comments(let vid, let number):
                CommentsView(seriesID: request.seriesID, vid: vid,
                             episodeNumber: number)
            case .episodes:
                EpisodePickerSheet(title: request.title,
                                   episodes: request.episodes,
                                   currentIndex: controller.index) { index in
                    controller.load(index: index, startAt: 0)
                }
            }
        }
    }

    // MARK: - 底部控件区（信息区 + 右侧按钮 + 进度行）

    private var bottomControls: some View {
        ZStack(alignment: .bottom) {
            PlayerBottomScrim()
            VStack(spacing: 10) {
                HStack(alignment: .bottom, spacing: 12) {
                    PlayerInfoBlock(episodeText: episodeText) {
                        Text(request.title)
                            .lineLimit(2)
                    }
                    .allowsHitTesting(false)
                    PlayerActionRail(
                        seriesID: request.seriesID,
                        liked: $liked,
                        favorited: $favorited,
                        showComment: controller.supportsDanmakuAndComments,
                        onComment: {
                            if let episode = controller.episode {
                                sheet = .comments(vid: episode.vid,
                                                  number: episode.number)
                            }
                        },
                        onEpisodes: { sheet = .episodes })
                }
                progressRow
            }
            .padding(.horizontal, 14)
            .padding(.bottom, isFullscreen ? 18 : 10)
        }
    }

    private var episodeText: String {
        let number = controller.episode?.number ?? 0
        return "第\(number)集 · 共\(request.episodes.count)集"
    }

    private var progressRow: some View {
        HStack(spacing: 10) {
            Button {
                controller.togglePlay()
                scheduleControlsAutoHide()
            } label: {
                Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3)
                    .frame(width: 30, height: 30)
            }

            ScrubBar(controller: controller) { editing in
                scrubbing = editing
                if editing {
                    hideControlsWork?.cancel()
                } else {
                    scheduleControlsAutoHide()
                }
            }

            Menu {
                ForEach(HongGuoRate.all, id: \.self) { value in
                    Button {
                        controller.setRate(value)
                        scheduleControlsAutoHide()
                    } label: {
                        if value == controller.rate {
                            Label(HongGuoRate.title(value),
                                  systemImage: "checkmark")
                        } else {
                            Text(HongGuoRate.title(value))
                        }
                    }
                }
            } label: {
                Text(HongGuoRate.title(controller.rate))
                    .font(.caption.bold())
                    .frame(minWidth: 34, minHeight: 30)
            }

            Menu {
                ForEach(HongGuoQuality.allCases) { value in
                    Button {
                        controller.setQuality(value)
                        scheduleControlsAutoHide()
                    } label: {
                        if value == controller.quality {
                            Label(value.title, systemImage: "checkmark")
                        } else {
                            Text(value.title)
                        }
                    }
                }
            } label: {
                Text(controller.quality.title)
                    .font(.caption.bold())
                    .frame(minWidth: 38, minHeight: 30)
            }

            if controller.supportsDanmakuAndComments {
                Button {
                    controller.danmakuEnabled.toggle()
                    scheduleControlsAutoHide()
                } label: {
                    Text("弹")
                        .font(.caption.bold())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(controller.danmakuEnabled
                                    ? Color.accentColor : Color.white.opacity(0.25))
                        .cornerRadius(5)
                }
            }

            Button {
                setFullscreen(!isFullscreen)
                scheduleControlsAutoHide()
            } label: {
                Image(systemName: isFullscreen
                      ? "arrow.down.right.and.arrow.up.left"
                      : "arrow.up.left.and.arrow.down.right")
                    .frame(width: 30, height: 30)
            }
        }
        .foregroundColor(.white)
    }

    // MARK: - 手势（点按 / 双击 / 竖滑切集，单一手势内区分）

    /// 不用 onTapGesture + DragGesture 组合仲裁（真机互相抢）：
    /// 一个 minimumDistance 0 的 DragGesture 全权处理——位移小
    /// 是点按（再按时间间隔分单击/双击），竖向位移大是切集。
    private var gestureLayer: some View {
        Color.clear
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard !isSwitching else { return }
                        let height = value.translation.height
                        let width = value.translation.width
                        if abs(height) > 12 || abs(width) > 12 {
                            // 已是滑动，作废待判定的单击。
                            pendingTapWork?.cancel()
                            lastTapAt = nil
                        }
                        if abs(height) >= abs(width) {
                            dragOffset = dampedOffset(height)
                        } else {
                            dragOffset = 0
                        }
                    }
                    .onEnded { value in
                        guard !isSwitching else { return }
                        let height = value.translation.height
                        let width = value.translation.width
                        if abs(height) < 12, abs(width) < 12 {
                            dragOffset = 0
                            handleTap()
                            return
                        }
                        handleSwipeEnd(height: height, width: width,
                                       predicted: value.predictedEndTranslation.height)
                    }
            )
    }

    /// 跟手阻尼：正常方向 0.55 倍、上限 150；没有上/下一集的
    /// 方向更硬（0.22 倍、上限 56），橡皮筋感提示滑不动。
    private func dampedOffset(_ height: CGFloat) -> CGFloat {
        let blocked = (height < 0 && !controller.hasNext)
            || (height > 0 && !controller.hasPrevious)
        let factor: CGFloat = blocked ? 0.22 : 0.55
        let cap: CGFloat = blocked ? 56 : 150
        return max(-cap, min(cap, height * factor))
    }

    /// 松手判定：位移过 70 切集；或快速甩动（预测终点过 170
    /// 且实际位移过 24）也切。横向为主的滑动只回弹。
    private func handleSwipeEnd(height: CGFloat, width: CGFloat, predicted: CGFloat) {
        scheduleControlsAutoHide()
        let vertical = abs(height) >= abs(width) * 0.7
        let toNext = vertical && (height < -70 || (height < -24 && predicted < -170))
        let toPrevious = vertical && (height > 70 || (height > 24 && predicted > 170))
        if toNext {
            if controller.hasNext {
                switchEpisode(next: true)
            } else {
                rebound()
                showToast("已经是最后一集")
            }
        } else if toPrevious {
            if controller.hasPrevious {
                switchEpisode(next: false)
            } else {
                rebound()
                showToast("已经是第一集")
            }
        } else {
            rebound()
        }
    }

    private func rebound() {
        withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
            dragOffset = 0
        }
    }

    /// 切集动画：视频先朝滑动方向滑出，再真正 load 新集并复位
    /// （集数提示由 index 的 onChange 统一弹）。
    private func switchEpisode(next: Bool) {
        isSwitching = true
        withAnimation(.easeOut(duration: 0.18)) {
            dragOffset = next ? -360 : 360
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            isSwitching = false
            guard isOnScreen else {
                dragOffset = 0
                return
            }
            if next {
                controller.playNext()
            } else {
                controller.playPrevious()
            }
            dragOffset = 0
        }
    }

    /// 单击显隐控件、双击暂停/播放。单击延迟 0.32s 等双击
    /// 判定，双击优先；滑动在 onChanged 已作废待判单击。
    private func handleTap() {
        let now = Date()
        if let last = lastTapAt, now.timeIntervalSince(last) < 0.32 {
            pendingTapWork?.cancel()
            lastTapAt = nil
            guard case .ready = controller.phase else { return }
            controller.togglePlay()
            if !controlsVisible {
                withAnimation(.easeInOut(duration: 0.2)) {
                    controlsVisible = true
                }
            }
            scheduleControlsAutoHide()
            return
        }
        lastTapAt = now
        let work = DispatchWorkItem {
            lastTapAt = nil
            withAnimation(.easeInOut(duration: 0.2)) {
                controlsVisible.toggle()
            }
            if controlsVisible {
                scheduleControlsAutoHide()
            } else {
                hideControlsWork?.cancel()
            }
        }
        pendingTapWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32, execute: work)
    }

    /// 竖滑过半时的方向提示（顶部小胶囊，不挡手势）。
    @ViewBuilder
    private var dragHint: some View {
        if abs(dragOffset) > 36, !isSwitching {
            let toNext = dragOffset < 0
            let available = toNext ? controller.hasNext : controller.hasPrevious
            HStack(spacing: 4) {
                Image(systemName: toNext ? "chevron.up" : "chevron.down")
                Text(available ? (toNext ? "下一集" : "上一集")
                     : (toNext ? "已经是最后一集" : "已经是第一集"))
            }
            .font(.caption.bold())
            .foregroundColor(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .darkCapsule(cornerRadius: 16)
            .padding(.top, isFullscreen ? 16 : 8)
            .allowsHitTesting(false)
        }
    }

    // MARK: - 提示与控件自动隐藏

    private func showEpisodeToast() {
        guard let episode = controller.episode else { return }
        showToast("第 \(episode.number) 集")
    }

    private func showToast(_ text: String) {
        toastWork?.cancel()
        withAnimation(.easeInOut(duration: 0.18)) {
            toastText = text
        }
        let work = DispatchWorkItem {
            withAnimation(.easeInOut(duration: 0.25)) {
                toastText = nil
            }
        }
        toastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.95, execute: work)
    }

    /// 显示后 3.5s 无操作自动隐藏。暂停/拖进度/sheet 打开时
    /// 不隐（调用时与触发时双重检查）；恢复播放、拖完、关
    /// sheet、点按显示、操作控件都会重新计时。
    private func scheduleControlsAutoHide() {
        hideControlsWork?.cancel()
        guard HongGuoStore.autoImmersiveEnabled,
              controlsVisible, controller.isPlaying, !scrubbing, sheet == nil else {
            return
        }
        let work = DispatchWorkItem {
            guard controlsVisible, controller.isPlaying, !scrubbing, sheet == nil else {
                return
            }
            withAnimation(.easeInOut(duration: 0.25)) {
                controlsVisible = false
            }
        }
        hideControlsWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5, execute: work)
    }

    private func setFullscreen(_ fullscreen: Bool) {
        isFullscreen = fullscreen
        OrientationGate.shared.landscapeOnly = fullscreen
    }
}

private enum PlayerSheet: Identifiable, Equatable {
    case comments(vid: String, number: Int)
    case episodes

    var id: String {
        switch self {
        case .comments(let vid, _): return "comments-\(vid)"
        case .episodes: return "episodes"
        }
    }
}

// MARK: - 播放页 / 刷剧页共用组件

/// 视频 + 弹幕舞台。就绪前不挂 PlayerSurface：播放页露出黑底，
/// 刷剧页露出海报 + 加载提示；就绪后视频盖上。弹幕层只在
/// 开关打开时存在，省电。
struct PlayerStage: View {
    @ObservedObject var controller: PlayerController
    var fullscreen = false

    var body: some View {
        ZStack {
            if case .ready = controller.phase {
                PlayerSurface(player: controller.player)
                    .ignoresSafeArea(edges: fullscreen ? .all : [])
            }
            if controller.danmakuEnabled, controller.supportsDanmakuAndComments {
                DanmakuOverlay(items: controller.danmaku,
                               currentTime: controller.currentTime,
                               isPlaying: controller.isPlaying,
                               resetKey: controller.episode?.vid ?? "")
                    .padding(.top, fullscreen ? 24 : 8)
            }
        }
    }
}

/// 加载 / 失败重试 / 暂停大按钮。半透明深色胶囊衬底，盖在
/// 视频或海报上都可读，不做模糊。
struct PlayerStatusLayer: View {
    @ObservedObject var controller: PlayerController

    var body: some View {
        switch controller.phase {
        case .loading(let progress):
            VStack(spacing: 12) {
                ProgressView(value: progress)
                    .progressViewStyle(.circular)
                    .tint(.white)
                Text(progress.map { "下载本集 \(Int($0 * 100))%" } ?? "取源中…")
                    .font(.footnote)
                    .foregroundColor(.white)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
            .darkCapsule(cornerRadius: 18)
            .allowsHitTesting(false)
        case .failed(let message):
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(.orange)
                    .font(.title2)
                Text(message)
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
                Button("重试") { controller.retry() }
                    .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 18)
            .darkCapsule(cornerRadius: 18)
            .padding(.horizontal, 40)
        case .ready:
            if !controller.isPlaying {
                Button {
                    controller.togglePlay()
                } label: {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 64))
                        .foregroundColor(.white.opacity(0.9))
                        .shadow(color: Color.black.opacity(0.45), radius: 10, y: 2)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// 底部深色渐变 scrim：纯渐变零模糊、不拦截触摸，给信息区/
/// 按钮/进度行衬底，保证亮画面上白字可读。
struct PlayerBottomScrim: View {
    var height: CGFloat = 320

    var body: some View {
        LinearGradient(
            colors: [Color.black.opacity(0), Color.black.opacity(0.45),
                     Color.black.opacity(0.78)],
            startPoint: .top, endPoint: .bottom)
            .frame(height: height)
            .allowsHitTesting(false)
    }
}

/// 左下信息区：剧名（播放页纯文本，刷剧页可传 NavigationLink）
/// + 集数 + 可选副标题（标签/简介）。白字 + 阴影，衬在 scrim 上。
struct PlayerInfoBlock<Title: View>: View {
    let episodeText: String
    var subtitle: String?
    @ViewBuilder let title: () -> Title

    init(episodeText: String, subtitle: String? = nil,
         @ViewBuilder title: @escaping () -> Title) {
        self.episodeText = episodeText
        self.subtitle = subtitle
        self.title = title
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            title()
                .font(.headline)
                .foregroundColor(.white)
            Text(episodeText)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white.opacity(0.92))
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.75))
                    .lineLimit(2)
            }
        }
        .shadow(color: Color.black.opacity(0.55), radius: 4, y: 1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 右侧竖排按钮：点赞 / 收藏 / 评论 / 选集，图标圆钮 + 文字。
/// 点赞收藏走 ReactionStore 本地存，状态高亮（红心/黄星）。
struct PlayerActionRail: View {
    let seriesID: String
    @Binding var liked: Bool
    @Binding var favorited: Bool
    var commentEnabled = true
    /// 非红果（西饭/河马）没有评论，整颗按钮隐藏。
    var showComment = true
    var episodesEnabled = true
    let onComment: () -> Void
    let onEpisodes: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            railButton(icon: liked ? "heart.fill" : "heart",
                       label: liked ? "已赞" : "点赞",
                       tint: liked ? .red : .white,
                       active: liked) {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.55)) {
                    liked.toggle()
                }
                ReactionStore.setLiked(liked, seriesID: seriesID)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            railButton(icon: favorited ? "star.fill" : "star",
                       label: favorited ? "已收藏" : "收藏",
                       tint: favorited ? .yellow : .white,
                       active: favorited) {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.55)) {
                    favorited.toggle()
                }
                ReactionStore.setFavorited(favorited, seriesID: seriesID)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            if showComment {
                railButton(icon: "text.bubble", label: "评论",
                           tint: .white, active: false,
                           enabled: commentEnabled, action: onComment)
            }
            railButton(icon: "list.bullet", label: "选集",
                       tint: .white, active: false,
                       enabled: episodesEnabled, action: onEpisodes)
        }
    }

    private func railButton(icon: String, label: String, tint: Color,
                            active: Bool, enabled: Bool = true,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundColor(tint)
                    .scaleEffect(active ? 1.12 : 1)
                    .frame(width: 48, height: 48)
                    .background(Color.black.opacity(active ? 0.45 : 0.35),
                                in: Circle())
                    .overlay(Circle().strokeBorder(
                        Color.white.opacity(0.18), lineWidth: 0.5))
                Text(label)
                    .font(.caption2)
                    .foregroundColor(.white)
                    .shadow(color: Color.black.opacity(0.6), radius: 3, y: 1)
            }
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
    }
}

/// 进度条 + 两端时间。拖动状态内部管理，开始/结束回调给
/// 播放页暂停/恢复控件自动隐藏。
struct ScrubBar: View {
    @ObservedObject var controller: PlayerController
    var onScrubbingChanged: (Bool) -> Void = { _ in }

    @State private var scrubbing = false
    @State private var scrubValue: Double = 0

    var body: some View {
        HStack(spacing: 8) {
            Text(HongGuoFormat.time(scrubbing ? scrubValue : controller.currentTime))
                .font(.caption.monospacedDigit())
                .foregroundColor(.white)
            Slider(value: Binding(
                get: { scrubbing ? scrubValue : controller.currentTime },
                set: { scrubValue = $0 }),
                   in: 0...max(controller.duration, 1),
                   onEditingChanged: { editing in
                       scrubbing = editing
                       onScrubbingChanged(editing)
                       if !editing {
                           controller.seek(to: scrubValue)
                       }
                   })
                .tint(.white)
                .disabled(controller.duration <= 0)
            Text(HongGuoFormat.time(controller.duration))
                .font(.caption.monospacedDigit())
                .foregroundColor(.white.opacity(0.8))
        }
    }
}

/// 选集面板：底部 sheet + 集数网格，当前集高亮并自动滚到
/// 可见处，点选跳集。系统 chrome，颜色全走语义色跟随深浅色。
struct EpisodePickerSheet: View {
    let title: String
    let episodes: [HGEpisode]
    let currentIndex: Int
    let onSelect: (Int) -> Void

    @Environment(\.dismiss) private var dismiss

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10),
                                count: 5)

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(headerText)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                        LazyVGrid(columns: columns, spacing: 10) {
                            ForEach(Array(episodes.enumerated()),
                                    id: \.element.vid) { index, episode in
                                episodeCell(index: index, episode: episode)
                                    .id(episode.vid)
                            }
                        }
                    }
                    .padding(16)
                }
                .onAppear {
                    if episodes.indices.contains(currentIndex) {
                        proxy.scrollTo(episodes[currentIndex].vid, anchor: .center)
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var headerText: String {
        if episodes.indices.contains(currentIndex) {
            return "共\(episodes.count)集 · 当前第\(episodes[currentIndex].number)集"
        }
        return "共\(episodes.count)集"
    }

    private func episodeCell(index: Int, episode: HGEpisode) -> some View {
        let isCurrent = index == currentIndex
        return Button {
            // 锁定集（西饭/河马付费集）不可选，不取源。
            guard !episode.isLocked else { return }
            dismiss()
            onSelect(index)
        } label: {
            ZStack(alignment: .topTrailing) {
                Text("\(episode.number)")
                    .font(.body.weight(isCurrent ? .bold : .regular))
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                if episode.locked == true {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9))
                        .padding(4)
                }
            }
            .foregroundColor(isCurrent ? .white
                             : episode.isLocked ? .secondary : .primary)
            .background(isCurrent ? Color.accentColor
                        : Color.secondary.opacity(episode.isLocked ? 0.06 : 0.12))
            .cornerRadius(10)
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isCurrent ? Color.accentColor
                                  : Color.secondary.opacity(0.2),
                                  lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .disabled(episode.isLocked)
        .accessibilityLabel(episode.isLocked
                            ? "第\(episode.number)集，付费锁定"
                            : "第\(episode.number)集")
    }
}

/// AVPlayerLayer 承载视图（视频按宽高比填充黑底）。
struct PlayerSurface: UIViewRepresentable {
    let player: AVPlayer
    /// 铺满全屏设置（@AppStorage 读同一键，改完即时生效）。
    @AppStorage(HongGuoStore.fillWidthKey) private var fillWidth = false

    func makeUIView(context: Context) -> PlayerSurfaceView {
        let view = PlayerSurfaceView()
        view.playerLayer.player = player
        view.backgroundColor = .black
        return view
    }

    func updateUIView(_ uiView: PlayerSurfaceView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
        // 铺满 = 裁切填满屏幕；关 = 完整画面留黑边。
        uiView.playerLayer.videoGravity =
            fillWidth ? .resizeAspectFill : .resizeAspect
    }
}

final class PlayerSurfaceView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer {
        // layerClass 已保证类型
        layer as! AVPlayerLayer
    }
}
