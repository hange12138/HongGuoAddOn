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

    init(request: PlayerRequest) {
        self.request = request
        self.index = min(max(request.startIndex, 0), max(request.episodes.count - 1, 0))
        self.danmakuEnabled = HongGuoStore.danmakuEnabled
        player.automaticallyWaitsToMinimizeStalling = true
    }

    var episode: HGEpisode? {
        guard request.episodes.indices.contains(index) else { return nil }
        return request.episodes[index]
    }

    var hasPrevious: Bool { index > 0 }
    var hasNext: Bool { index < request.episodes.count - 1 }

    // MARK: - 生命周期

    func start() {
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
        guard !stopped else { return }
        stopped = true
        saveProgress(force: true)
        prepareTask?.cancel()
        // 预加载一并取消；登记保留到任务真正收尾（解密写缓存阶段
        // 取消不掉），重开同集时 load 会先等它，避免同 vid 并发。
        for task in preloadTasks.values { task.cancel() }
        danmakuTask?.cancel()
        player.pause()
        isPlaying = false
        player.replaceCurrentItem(with: nil)
        removeObservers()
        deactivateAudioSession()
    }

    /// 切后台：暂停并存进度，回来由用户手动继续（不自动出声）。
    func pauseForBackground() {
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
                let prepared = try await EpisodePreparer.prepare(vid: episode.vid) { value in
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
        guard hasPrevious else { return }
        load(index: index - 1, startAt: 0)
    }

    func playNext() {
        guard hasNext else { return }
        load(index: index + 1, startAt: 0)
    }

    func togglePlay() {
        if isPlaying {
            player.pause()
            isPlaying = false
            saveProgress(force: true)
        } else {
            activateAudioSession()
            player.play()
            isPlaying = true
        }
    }

    func seek(to seconds: Double) {
        guard duration > 0 else { return }
        let target = min(max(seconds, 0), duration)
        currentTime = target
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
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
            self.isPlaying = true
            self.saveProgress(force: true)
            // 本集已开播，后台预加载下一集：加密集提前下载解密进
            // 缓存，切集秒开；未加密流播只多一次取源，不落缓存。
            self.preloadNextEpisode()
        }
    }

    /// 预加载下一集。失败静默（真切过去时 prepare 会再试并报错）；
    /// 已有同 vid 任务在跑/收尾就不重复发起。
    private func preloadNextEpisode() {
        guard hasNext, !stopped else { return }
        let next = request.episodes[index + 1]
        guard preloadTasks[next.vid] == nil else { return }
        let vid = next.vid
        preloadTasks[vid] = Task(priority: .utility) { [weak self] in
            _ = try? await EpisodePreparer.prepare(vid: vid) { _ in }
            self?.clearPreload(vid: vid)
        }
    }

    private func clearPreload(vid: String) {
        preloadTasks[vid] = nil
    }

    private func loadDanmaku(episode: HGEpisode) {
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
        if duration > 0, currentTime > duration - 10, hasNext {
            recordEpisode = request.episodes[index + 1]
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

struct PlayerView: View {
    let request: PlayerRequest

    @StateObject private var controller: PlayerController
    @State private var controlsVisible = true
    @State private var showComments = false
    @State private var isFullscreen = false
    @State private var scrubbing = false
    @State private var scrubValue: Double = 0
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
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PlayerSurface(player: controller.player)
                .ignoresSafeArea(edges: isFullscreen ? .all : [])
                .offset(y: dragOffset)
            if controller.danmakuEnabled {
                DanmakuOverlay(items: controller.danmaku,
                               currentTime: controller.currentTime,
                               isPlaying: controller.isPlaying,
                               resetKey: controller.episode?.vid ?? "")
                    .padding(.top, isFullscreen ? 24 : 8)
                    .offset(y: dragOffset)
            }
            // 手势层在视频/弹幕之上、控件之下。控件条是 overlay
            // 底部条，只占自身区域：条外触摸全落到手势层，条内
            // 按钮/进度条优先，不再有全屏层拦截竖滑。
            gestureLayer
            statusLayer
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
                controlsBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .navigationTitle("\(request.title) · 第\(controller.episode?.number ?? 0)集")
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
            // 上滑/下滑/按钮/自动下一集统一走这里提示集数。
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
        .onChange(of: showComments) { open in
            if open {
                hideControlsWork?.cancel()
            } else {
                scheduleControlsAutoHide()
            }
        }
        .sheet(isPresented: $showComments) {
            if let episode = controller.episode {
                CommentsView(seriesID: request.seriesID, vid: episode.vid,
                             episodeNumber: episode.number)
            }
        }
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

    /// 显示后 3.5s 无操作自动隐藏。暂停/拖进度/评论打开时不隐
    /// （调用时与触发时双重检查）；恢复播放、拖完、关评论、
    /// 点按显示、操作控件都会重新计时。
    private func scheduleControlsAutoHide() {
        hideControlsWork?.cancel()
        guard controlsVisible, controller.isPlaying, !scrubbing, !showComments else {
            return
        }
        let work = DispatchWorkItem {
            guard controlsVisible, controller.isPlaying, !scrubbing, !showComments else {
                return
            }
            withAnimation(.easeInOut(duration: 0.25)) {
                controlsVisible = false
            }
        }
        hideControlsWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5, execute: work)
    }

    // MARK: - 图层

    @ViewBuilder
    private var statusLayer: some View {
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
            .allowsHitTesting(false)
        case .failed(let message):
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(.orange)
                    .font(.title2)
                Text(message)
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
                Button("重试") { controller.retry() }
                    .buttonStyle(.borderedProminent)
            }
        case .ready:
            if !controller.isPlaying {
                Button {
                    controller.togglePlay()
                } label: {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 64))
                        .foregroundColor(.white.opacity(0.9))
                }
            }
        }
    }

    /// 底部玻璃控件条：overlay 定位，只占自身区域，不拦截条外触摸。
    private var controlsBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 14) {
                Button {
                    controller.playPrevious()
                    scheduleControlsAutoHide()
                } label: {
                    Image(systemName: "backward.end.fill")
                }
                .disabled(!controller.hasPrevious)
                .opacity(controller.hasPrevious ? 1 : 0.35)

                Button {
                    controller.togglePlay()
                    scheduleControlsAutoHide()
                } label: {
                    Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                }

                Button {
                    controller.playNext()
                    scheduleControlsAutoHide()
                } label: {
                    Image(systemName: "forward.end.fill")
                }
                .disabled(!controller.hasNext)
                .opacity(controller.hasNext ? 1 : 0.35)

                Text("\(HongGuoFormat.time(displayTime)) / \(HongGuoFormat.time(controller.duration))")
                    .font(.caption.monospacedDigit())

                Spacer()

                Button {
                    controller.danmakuEnabled.toggle()
                    scheduleControlsAutoHide()
                } label: {
                    Text("弹")
                        .font(.caption.bold())
                        .padding(4)
                        .background(controller.danmakuEnabled
                                    ? Color.accentColor : Color.white.opacity(0.25))
                        .cornerRadius(4)
                }

                Button {
                    showComments = true
                } label: {
                    Image(systemName: "text.bubble")
                }

                Button {
                    setFullscreen(!isFullscreen)
                    scheduleControlsAutoHide()
                } label: {
                    Image(systemName: isFullscreen
                          ? "arrow.down.right.and.arrow.up.left"
                          : "arrow.up.left.and.arrow.down.right")
                }
            }
            .foregroundColor(.white)

            Slider(value: Binding(
                get: { scrubbing ? scrubValue : controller.currentTime },
                set: { scrubValue = $0 }),
                   in: 0...max(controller.duration, 1),
                   onEditingChanged: { editing in
                       scrubbing = editing
                       if editing {
                           hideControlsWork?.cancel()
                       } else {
                           controller.seek(to: scrubValue)
                           scheduleControlsAutoHide()
                       }
                   })
                .tint(.white)
                .disabled(controller.duration <= 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        // GuoDuo 式半透明深色渐变：盖在视频上不做实时模糊，省电。
        .background(
            LinearGradient(colors: [.black.opacity(0.25), .black.opacity(0.72)],
                           startPoint: .top, endPoint: .bottom),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
        .padding(.horizontal, 12)
        .padding(.bottom, isFullscreen ? 16 : 10)
    }

    private var displayTime: Double {
        scrubbing ? scrubValue : controller.currentTime
    }

    private func setFullscreen(_ fullscreen: Bool) {
        isFullscreen = fullscreen
        OrientationGate.shared.landscapeOnly = fullscreen
    }
}

/// AVPlayerLayer 承载视图（视频按宽高比填充黑底）。
struct PlayerSurface: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerSurfaceView {
        let view = PlayerSurfaceView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        view.backgroundColor = .black
        return view
    }

    func updateUIView(_ uiView: PlayerSurfaceView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
    }
}

final class PlayerSurfaceView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer {
        // layerClass 已保证类型
        layer as! AVPlayerLayer
    }
}
