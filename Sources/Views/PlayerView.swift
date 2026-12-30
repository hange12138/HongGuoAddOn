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
        prepareTask?.cancel()
        danmakuTask?.cancel()

        let episode = request.episodes[newIndex]
        prepareTask = Task { [weak self] in
            guard let self else { return }
            do {
                let prepared = try await EpisodePreparer.prepare(vid: episode.vid) { value in
                    Task { @MainActor [weak self] in
                        guard let self, case .loading = self.phase else { return }
                        self.phase = .loading(progress: value)
                    }
                }
                guard !Task.isCancelled else { return }
                self.beginPlayback(prepared: prepared, startAt: startAt)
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

    private func beginPlayback(prepared: PreparedEpisode, startAt: Double) {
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
                if seconds.isFinite, seconds > 0 {
                    self.duration = seconds
                }
            }
            // 续播点离结尾太近就从头播，避免一打开就跳下一集。
            if startAt > 5, self.duration == 0 || startAt < self.duration - 10 {
                self.seek(to: startAt)
            }
            guard !self.stopped else { return }
            self.player.play()
            self.isPlaying = true
            self.saveProgress(force: true)
        }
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
            if controller.danmakuEnabled {
                DanmakuOverlay(items: controller.danmaku,
                               currentTime: controller.currentTime,
                               isPlaying: controller.isPlaying,
                               resetKey: controller.episode?.vid ?? "")
                    .padding(.top, isFullscreen ? 24 : 8)
            }
            tapAndSwipeLayer
            statusLayer
            if controlsVisible {
                controlsLayer
            }
        }
        .navigationTitle("\(request.title) · 第\(controller.episode?.number ?? 0)集")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(isFullscreen ? .hidden : .visible, for: .navigationBar)
        .statusBarHidden(isFullscreen)
        .onAppear { controller.start() }
        .onDisappear {
            controller.stop()
            setFullscreen(false)
        }
        .onChange(of: scenePhase) { phase in
            if phase == .background {
                controller.pauseForBackground()
            }
        }
        .sheet(isPresented: $showComments) {
            if let episode = controller.episode {
                CommentsView(seriesID: request.seriesID, vid: episode.vid,
                             episodeNumber: episode.number)
            }
        }
    }

    // MARK: - 图层

    private var tapAndSwipeLayer: some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.2)) {
                    controlsVisible.toggle()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 60)
                    .onEnded { value in
                        // 竖滑切集：上滑下一集，下滑上一集。
                        if value.translation.height < -60 {
                            controller.playNext()
                        } else if value.translation.height > 60 {
                            controller.playPrevious()
                        }
                    }
            )
    }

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

    private var controlsLayer: some View {
        VStack {
            Spacer()
            VStack(spacing: 10) {
                HStack(spacing: 14) {
                    Button {
                        controller.playPrevious()
                    } label: {
                        Image(systemName: "backward.end.fill")
                    }
                    .disabled(!controller.hasPrevious)

                    Button {
                        controller.togglePlay()
                    } label: {
                        Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title3)
                    }

                    Button {
                        controller.playNext()
                    } label: {
                        Image(systemName: "forward.end.fill")
                    }
                    .disabled(!controller.hasNext)

                    Text("\(HongGuoFormat.time(displayTime)) / \(HongGuoFormat.time(controller.duration))")
                        .font(.caption.monospacedDigit())

                    Spacer()

                    Button {
                        controller.danmakuEnabled.toggle()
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
                           if !editing {
                               controller.seek(to: scrubValue)
                           }
                       })
                    .tint(.white)
                    .disabled(controller.duration <= 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(
                LinearGradient(colors: [.clear, .black.opacity(0.65)],
                               startPoint: .top, endPoint: .bottom)
            )
        }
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
