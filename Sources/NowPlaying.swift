import Foundation
import MediaPlayer

/// 锁屏 / 灵动岛媒体卡片：插件 framework 没有 widget extension，
/// 做不了真 Live Activity；用系统 Now Playing 发布剧名、集数、
/// 进度与倍速，锁屏、灵动岛、通知中心、耳机按键走系统媒体
/// 通道（与 GuoDuo 的「锁屏播放卡片」同机制；GuoDuo 另有自绘
/// 灵动岛进度圈，那是 app 内绘制，插件不做）。
///
/// 前提：宿主声明后台音频模式且音频会话为 playback。personal
/// 容器已有；官方 LC 是否声明未知，未声明时前台卡片仍可能
/// 显示、切后台会被系统停掉。设置里关掉则不发布、远程命令
/// 也不接管。
@MainActor
enum NowPlayingCenter {
    /// 当前接管的播放控制器（弱引用，页面关掉自动失效）。
    private static weak var owner: PlayerController?
    private static var commandsInstalled = false

    /// 播放状态变化时调用（开播/暂停/切集/倍速/拖进度）。
    /// 进度靠 elapsed + rate 由系统自行推进，不用每秒刷新。
    static func publish(controller: PlayerController) {
        guard HongGuoStore.nowPlayingEnabled else {
            clear(ifOwner: controller)
            return
        }
        owner = controller
        installCommands()
        var info: [String: Any] = [:]
        info[MPMediaItemPropertyTitle] = controller.request.title
        if let episode = controller.episode {
            info[MPMediaItemPropertyArtist] = "第\(episode.number)集"
        }
        if controller.duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = controller.duration
        }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = controller.currentTime
        info[MPNowPlayingInfoPropertyPlaybackRate] =
            controller.isPlaying ? controller.rate : 0
        info[MPNowPlayingInfoPropertyMediaType] =
            MPNowPlayingInfoMediaType.video.rawValue
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState =
            controller.isPlaying ? .playing : .paused
    }

    /// 页面关闭/切走时清掉自己的卡片，不动别人的。
    static func clear(ifOwner controller: PlayerController) {
        guard owner === controller else { return }
        owner = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }

    private static func installCommands() {
        guard !commandsInstalled else { return }
        commandsInstalled = true
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { _ in
            Task { @MainActor in
                guard let owner, !owner.isPlaying else { return }
                owner.togglePlay()
            }
            return .success
        }
        center.pauseCommand.addTarget { _ in
            Task { @MainActor in
                guard let owner, owner.isPlaying else { return }
                owner.togglePlay()
            }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { _ in
            Task { @MainActor in owner?.togglePlay() }
            return .success
        }
        center.nextTrackCommand.addTarget { _ in
            Task { @MainActor in owner?.playNext() }
            return .success
        }
        center.previousTrackCommand.addTarget { _ in
            Task { @MainActor in owner?.playPrevious() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent
            else { return .commandFailed }
            let position = event.positionTime
            Task { @MainActor in owner?.seek(to: position) }
            return .success
        }
    }
}
