import SwiftUI

extension HongGuoAppearance {
    /// auto = nil（跟随系统），其余强制对应深浅色。
    var colorScheme: ColorScheme? {
        switch self {
        case .auto: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// 插件独立设置页：插件管理里点红果行进入（见 HostRegistration
/// 的 registerSettingsPage）。全部设置经 @AppStorage 绑
/// HongGuoStore 的键，改完即时生效——整页/tab/设置页是不同 VC
/// 实例，@AppStorage 监听同一 UserDefaults，已打开的页面也会变。
struct SettingsView: View {
    @AppStorage(HongGuoStore.appearanceKey)
    private var appearance: HongGuoAppearance = .auto
    @AppStorage(HongGuoStore.danmakuEnabledKey)
    private var danmakuEnabled = true
    @AppStorage(HongGuoStore.danmakuOpacityKey)
    private var danmakuOpacity = 1.0
    @AppStorage(HongGuoStore.danmakuFontSizeKey)
    private var danmakuFontSize = 15.0
    @AppStorage(HongGuoStore.danmakuSpeedKey)
    private var danmakuSpeed = 1.0
    @AppStorage(HongGuoStore.danmakuDensityKey)
    private var danmakuDensity = 1.0
    @AppStorage(HongGuoStore.autoNextEnabledKey)
    private var autoNextEnabled = true
    @AppStorage(HongGuoStore.preloadEnabledKey)
    private var preloadEnabled = true
    @AppStorage(HongGuoStore.qualityKey)
    private var quality: HongGuoQuality = .auto
    @AppStorage(HongGuoStore.rateKey)
    private var rate = 1.0
    @AppStorage(HongGuoStore.nowPlayingKey)
    private var nowPlaying = true
    @AppStorage(HongGuoStore.fillWidthKey)
    private var fillWidth = false
    @AppStorage(HongGuoStore.autoImmersiveKey)
    private var autoImmersive = true
    @AppStorage(HongGuoStore.backgroundPlayKey)
    private var backgroundPlay = false
    @AppStorage(HongGuoStore.danmakuPlacementKey)
    private var danmakuPlacement = "top"

    @State private var historyCount = 0
    @State private var cacheSizeText = "—"
    @State private var showClearHistory = false
    @State private var showClearCache = false

    var body: some View {
        Form {
            appearanceSection
            danmakuSection
            playerSection
            dataSection
            aboutSection
        }
        .navigationTitle("红果设置")
        .navigationBarTitleDisplayMode(.inline)
        .preferredColorScheme(appearance.colorScheme)
        .onAppear {
            historyCount = HistoryStore.all().count
            refreshCacheSize()
        }
        .alert("清除观看历史？", isPresented: $showClearHistory) {
            Button("清除", role: .destructive) {
                HistoryStore.clear()
                historyCount = 0
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("继续观看记录将全部删除，无法恢复。")
        }
        .alert("清除缓存？", isPresented: $showClearCache) {
            Button("清除", role: .destructive) { clearCache() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("已缓存的剧集文件将被删除，下次播放需重新加载。")
        }
    }

    // MARK: - 外观

    private var appearanceSection: some View {
        Section {
            Picker("外观", selection: $appearance) {
                ForEach(HongGuoAppearance.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
        } header: {
            Text("外观")
        } footer: {
            Text("只作用于红果插件页面，不影响宿主其他页面。")
        }
    }

    // MARK: - 弹幕

    private var danmakuSection: some View {
        Section {
            Toggle("弹幕", isOn: $danmakuEnabled)
            sliderRow(title: "透明度",
                      value: $danmakuOpacity, range: 0.2...1, step: 0.05,
                      text: "\(Int((danmakuOpacity * 100).rounded()))%")
                .disabled(!danmakuEnabled)
            sliderRow(title: "字号",
                      value: $danmakuFontSize, range: 12...20, step: 1,
                      text: "\(Int(danmakuFontSize))")
                .disabled(!danmakuEnabled)
            sliderRow(title: "速度",
                      value: $danmakuSpeed, range: 0.5...2, step: 0.25,
                      text: String(format: "%.2gx", danmakuSpeed))
                .disabled(!danmakuEnabled)
            HStack {
                Text("密度")
                Spacer()
                Picker("密度", selection: $danmakuDensity) {
                    Text("少").tag(0.5)
                    Text("适中").tag(1.0)
                    Text("多").tag(1.5)
                }
                .pickerStyle(.segmented)
                .frame(width: 180)
                .labelsHidden()
            }
            .disabled(!danmakuEnabled)
            HStack {
                Text("显示位置")
                Spacer()
                Picker("显示位置", selection: $danmakuPlacement) {
                    Text("顶部").tag("top")
                    Text("底部").tag("bottom")
                }
                .pickerStyle(.segmented)
                .frame(width: 150)
                .labelsHidden()
            }
            .disabled(!danmakuEnabled)
        } header: {
            Text("弹幕")
        } footer: {
            Text("播放页里开关弹幕与这里是同一个设置。")
        }
    }

    private func sliderRow(title: String, value: Binding<Double>,
                           range: ClosedRange<Double>, step: Double,
                           text: String) -> some View {
        HStack {
            Text(title)
            Slider(value: value, in: range, step: step)
            Text(text)
                .foregroundColor(.secondary)
                .frame(width: 44, alignment: .trailing)
                .monospacedDigit()
        }
    }

    // MARK: - 播放

    private var playerSection: some View {
        Section {
            Picker("默认清晰度", selection: $quality) {
                ForEach(HongGuoQuality.allCases) { value in
                    Text(value.title).tag(value)
                }
            }
            Picker("默认倍速", selection: $rate) {
                ForEach(HongGuoRate.all, id: \.self) { value in
                    Text(HongGuoRate.title(value)).tag(value)
                }
            }
            Toggle("自动连播下一集", isOn: $autoNextEnabled)
            Toggle("预加载下一集", isOn: $preloadEnabled)
            Toggle("铺满全屏", isOn: $fillWidth)
            Toggle("自动沉浸", isOn: $autoImmersive)
            Toggle("听书模式", isOn: $backgroundPlay)
            Toggle("锁屏/灵动岛播放卡片", isOn: $nowPlaying)
        } header: {
            Text("播放")
        } footer: {
            Text("清晰度没有这一档时自动换最近的一档；加密片源要整集下载解密，"
                 + "清晰度越高等待越久、缓存越大。播放页可临时切清晰度与倍速，"
                 + "倍速改动会记为默认。铺满全屏会裁切画面边缘。自动沉浸为"
                 + "播放时自动隐藏控件。听书模式切后台继续出声，依赖宿主的"
                 + "后台音频模式。播放卡片在锁屏/灵动岛显示进度并可控制"
                 + "播放暂停与上下集，关掉后不再显示。预加载会多用流量。")
        }
    }

    // MARK: - 数据

    private var dataSection: some View {
        Section("数据") {
            Button(role: .destructive) {
                showClearHistory = true
            } label: {
                HStack {
                    Text("清除观看历史")
                    Spacer()
                    Text("\(historyCount) 部")
                        .foregroundColor(.secondary)
                }
            }
            .disabled(historyCount == 0)
            Button(role: .destructive) {
                showClearCache = true
            } label: {
                HStack {
                    Text("清除缓存")
                    Spacer()
                    Text(cacheSizeText)
                        .foregroundColor(.secondary)
                }
            }
        }
    }

    // MARK: - 关于

    private var aboutSection: some View {
        Section("关于") {
            HStack {
                Text("版本")
                Spacer()
                Text(versionText).foregroundColor(.secondary)
            }
            HStack {
                Text("作者")
                Spacer()
                Text("N").foregroundColor(.secondary)
            }
            Text("内容来自红果，版权归原权利方所有；取源核心 "
                 + "hgcore.js 源自 GuoDuo 项目（GPL-3.0）。"
                 + "本插件仅供个人学习使用，请勿用于商业用途或公开分发。")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
    }

    /// framework Info.plist 的 CFBundleShortVersionString，读不到显示 —。
    private var versionText: String {
        let bundle = Bundle(for: HongGuoHostingController.self)
        return bundle.infoDictionary?["CFBundleShortVersionString"] as? String
            ?? "—"
    }

    // MARK: - 缓存大小 / 清除

    private func refreshCacheSize() {
        let dir = HongGuoStore.episodeCacheDirectory
        DispatchQueue.global(qos: .utility).async {
            let bytes = Self.directorySize(dir)
            let text = ByteCountFormatter.string(fromByteCount: bytes,
                                                 countStyle: .file)
            DispatchQueue.main.async { cacheSizeText = text }
        }
    }

    private func clearCache() {
        let dir = HongGuoStore.episodeCacheDirectory
        DispatchQueue.global(qos: .utility).async {
            let fm = FileManager.default
            for url in (try? fm.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: nil)) ?? [] {
                try? fm.removeItem(at: url)
            }
            DispatchQueue.main.async { refreshCacheSize() }
        }
    }

    private static func directorySize(_ dir: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: dir, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            total += Int64((try? url.resourceValues(
                forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return total
    }
}
