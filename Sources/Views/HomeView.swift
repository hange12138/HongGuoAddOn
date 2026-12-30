import SwiftUI

/// 插件根页面：红果式首页（频道标签 + 海报网格）+ 搜索 + 继续观看 + 刷剧。
/// 背景与文字全部用系统语义色；深浅色由插件设置的外观决定
/// （默认自动跟随系统），@AppStorage 绑设置页同一键，改完已打开
/// 的页面即时变，只作用于本插件视图树，不影响宿主其他页面。
struct HongGuoRootView: View {
    @AppStorage(HongGuoStore.appearanceKey)
    private var appearance: HongGuoAppearance = .auto

    var body: some View {
        NavigationStack {
            HomeView()
                .navigationDestination(for: HGSeries.self) { series in
                    DetailView(series: series)
                }
                .navigationDestination(for: PlayerRequest.self) { request in
                    PlayerView(request: request)
                }
                .navigationDestination(for: FeedRequest.self) { request in
                    FeedView(request: request)
                }
        }
        .preferredColorScheme(appearance.colorScheme)
    }
}

@MainActor
final class HomeViewModel: ObservableObject {
    @Published var category: HGBrowseCategory = .hot
    @Published var series: [HGSeries] = []
    @Published var history: [WatchRecord] = []
    @Published var loading = false
    @Published var errorText: String?
    @Published var hasMore = false

    @Published var searchKeyword = ""
    @Published var searching = false
    @Published var searchResults: [HGSeries] = []
    @Published var searchHasMore = false

    private var page = 0
    private var searchPage = 0
    private var searchCursor: HGSearchCursor?
    private var loadTask: Task<Void, Never>?

    var coreError: String? { HongGuoAPI.coreLoadError }

    func onAppear() {
        history = HistoryStore.all()
        if series.isEmpty, !loading {
            reload()
        }
    }

    /// 下拉刷新：当前频道重新分页，继续观看一并更新。
    func refresh() {
        history = HistoryStore.all()
        reload()
    }

    func selectCategory(_ newCategory: HGBrowseCategory) {
        guard newCategory != category else { return }
        category = newCategory
        reload()
    }

    func reload() {
        loadTask?.cancel()
        loading = false
        page = 0
        series = []
        hasMore = false
        loadMore()
    }

    func loadMore() {
        guard !loading else { return }
        loading = true
        errorText = nil
        let category = self.category
        let nextPage = page + 1
        loadTask = Task {
            do {
                let result = try await HongGuoAPI.browse(category: category, page: nextPage)
                guard !Task.isCancelled, category == self.category else { return }
                page = nextPage
                let known = Set(series.map { $0.series_id })
                series.append(contentsOf: result.results.filter { !known.contains($0.series_id) })
                hasMore = result.hasMore ?? false
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, category == self.category else { return }
                if series.isEmpty {
                    errorText = error.localizedDescription
                }
            }
            loading = false
        }
    }

    func submitSearch() {
        let keyword = searchKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return }
        loadTask?.cancel()
        loading = false
        searching = true
        searchResults = []
        searchPage = 0
        searchCursor = nil
        searchHasMore = false
        loadMoreSearch(keyword: keyword)
    }

    func exitSearch() {
        loadTask?.cancel()
        loading = false
        searching = false
        searchKeyword = ""
        searchResults = []
        if series.isEmpty {
            reload()
        }
    }

    func loadMoreSearch(keyword: String? = nil) {
        let keyword = keyword ?? searchKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty, !loading else { return }
        loading = true
        errorText = nil
        let nextPage = searchPage + 1
        let cursor = searchCursor
        loadTask = Task {
            do {
                let result = try await HongGuoAPI.search(keyword: keyword, page: nextPage,
                                                         cursor: cursor)
                guard !Task.isCancelled, searching else { return }
                searchPage = nextPage
                searchCursor = result.cursor
                let known = Set(searchResults.map { $0.series_id })
                searchResults.append(contentsOf: result.results.filter { !known.contains($0.series_id) })
                searchHasMore = result.hasMore ?? false
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, searching else { return }
                if searchResults.isEmpty {
                    errorText = error.localizedDescription
                }
            }
            loading = false
        }
    }
}

struct HomeView: View {
    @StateObject private var model = HomeViewModel()

    private let columns = [GridItem(.flexible(), spacing: 12),
                           GridItem(.flexible(), spacing: 12),
                           GridItem(.flexible(), spacing: 12)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let coreError = model.coreError {
                    errorBanner(coreError)
                }
                if model.searching {
                    searchSection
                } else {
                    channelBar
                    if !model.history.isEmpty {
                        historySection
                    }
                    posterGrid
                    browseFooter
                }
                if let errorText = model.errorText {
                    errorBanner(errorText)
                }
                if model.loading {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                    .padding(.vertical, 4)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(.systemBackground).ignoresSafeArea())
        .navigationTitle("红果")
        .searchable(text: $model.searchKeyword, prompt: "搜索短剧")
        .onSubmit(of: .search) { model.submitSearch() }
        .toolbar {
            if model.searching {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("取消搜索") { model.exitSearch() }
                }
            }
        }
        .refreshable {
            if model.searching {
                model.submitSearch()
            } else {
                model.refresh()
            }
        }
        .onAppear { model.onAppear() }
    }

    // MARK: - 频道条 + 刷剧入口

    /// 横向可滚频道胶囊（选中红果红底白字，未选系统二级背景）；
    /// 右端固定「刷剧」入口，当前频道无数据时禁用。
    private var channelBar: some View {
        HStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(HGBrowseCategory.allCases) { category in
                        let selected = category == model.category
                        Button {
                            model.selectCategory(category)
                        } label: {
                            Text(category.title)
                                .font(.subheadline.weight(selected ? .semibold : .regular))
                                .foregroundColor(selected ? .white : .primary)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(selected ? Color.red
                                                     : Color(.secondarySystemBackground),
                                            in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }
            NavigationLink(value: FeedRequest(series: model.series)) {
                HStack(spacing: 4) {
                    Image(systemName: "play.fill")
                        .font(.caption.weight(.bold))
                    Text("刷剧")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Color.red, in: Capsule())
                .opacity(model.series.isEmpty ? 0.4 : 1)
            }
            .buttonStyle(.plain)
            .disabled(model.series.isEmpty)
        }
        .animation(.easeInOut(duration: 0.2), value: model.category)
    }

    // MARK: - 海报网格

    private var posterGrid: some View {
        LazyVGrid(columns: columns, spacing: 16) {
            ForEach(model.series) { item in
                NavigationLink(value: item) {
                    SeriesCard(series: item)
                }
                .buttonStyle(.plain)
                .onAppear {
                    if item.id == model.series.last?.id, model.hasMore {
                        model.loadMore()
                    }
                }
            }
        }
    }

    /// 网格尾：空态提示或手动加载更多（末项自动分页之外的兜底）。
    @ViewBuilder
    private var browseFooter: some View {
        if model.series.isEmpty, !model.loading, model.errorText == nil,
           model.coreError == nil {
            Text("暂无内容，下拉刷新试试")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
        } else if model.hasMore, !model.loading {
            Button {
                model.loadMore()
            } label: {
                HStack(spacing: 6) {
                    Text("加载更多")
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                }
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.primary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Color(.secondarySystemBackground),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - 继续观看

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("继续观看")
                .font(.headline)
                .foregroundColor(.primary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(model.history) { record in
                        NavigationLink(value: HGSeries(series_id: record.seriesID,
                                                       series_title: record.title,
                                                       cover: record.cover)) {
                            VStack(alignment: .leading, spacing: 6) {
                                ZStack(alignment: .bottomLeading) {
                                    CoverImage(url: record.coverURL, cornerRadius: 12)
                                        .frame(width: 100, height: 133)
                                    Image(systemName: "play.fill")
                                        .font(.footnote)
                                        .foregroundColor(.white)
                                        .frame(width: 32, height: 32)
                                        .background(Color.black.opacity(0.5), in: Circle())
                                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    // 观看进度条
                                    ZStack(alignment: .leading) {
                                        Capsule()
                                            .fill(Color.white.opacity(0.35))
                                        Capsule()
                                            .fill(Color.red)
                                            .frame(width: 100 * progressFraction(record))
                                    }
                                    .frame(width: 100, height: 3)
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 12,
                                                            style: .continuous))
                                Text(record.title)
                                    .font(.subheadline)
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                                    .frame(width: 100, alignment: .leading)
                                Text(record.progressText)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                    .frame(width: 100, alignment: .leading)
                            }
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) {
                                HistoryStore.remove(seriesID: record.seriesID)
                                model.history = HistoryStore.all()
                            } label: {
                                Label("删除记录", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
    }

    private func progressFraction(_ record: WatchRecord) -> CGFloat {
        guard record.duration > 0 else { return 0 }
        return CGFloat(min(max(record.position / record.duration, 0), 1))
    }

    // MARK: - 搜索

    private var searchSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("搜索结果")
                .font(.headline)
                .foregroundColor(.primary)
            if model.searchResults.isEmpty, !model.loading {
                Text("没有找到相关短剧")
                    .foregroundColor(.secondary)
                    .font(.subheadline)
            }
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(model.searchResults) { item in
                    NavigationLink(value: item) {
                        SeriesCard(series: item)
                    }
                    .buttonStyle(.plain)
                    .onAppear {
                        if item.id == model.searchResults.last?.id, model.searchHasMore {
                            model.loadMoreSearch()
                        }
                    }
                }
            }
        }
    }

    private func errorBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
            Text(text)
                .font(.footnote)
                .foregroundColor(.primary)
            Spacer()
        }
        .padding(12)
        .background(Color.orange.opacity(0.15),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.35), lineWidth: 1)
        )
    }
}

/// 海报卡：圆角海报 + 左上 badge 角标 + 标题 + 集数/热度。
/// 角标盖在海报上，用半透明深色胶囊，不加模糊（滚动省电）。
struct SeriesCard: View {
    let series: HGSeries

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CoverImage(url: series.coverURL, cornerRadius: 12)
                .aspectRatio(3.0 / 4.0, contentMode: .fit)
                .overlay(alignment: .topLeading) {
                    if let badge = series.badge, !badge.isEmpty {
                        Text(badge)
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.white)
                            .lineLimit(1)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.55), in: Capsule())
                            .padding(6)
                    }
                }
            Text(series.series_title)
                .font(.subheadline)
                .foregroundColor(.primary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let meta = series.metaText {
                Text(meta)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

private extension HGSeries {
    /// 标题下副信息：「全X集 · 热度」；两者都缺时退到标签。
    var metaText: String? {
        var parts: [String] = []
        if let count = episode_count, count > 0 {
            parts.append("全\(count)集")
        }
        if let heat, !heat.isEmpty {
            parts.append(heat)
        }
        if parts.isEmpty, let tags, !tags.isEmpty {
            parts = Array(tags.prefix(2))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

struct CoverImage: View {
    let url: URL?
    var cornerRadius: CGFloat = 8

    var body: some View {
        AsyncImage(url: url) { phase in
            switch phase {
            case .success(let image):
                image.resizable().scaledToFill()
            default:
                ZStack {
                    Color.secondary.opacity(0.15)
                    Image(systemName: "film")
                        .foregroundColor(.secondary)
                }
            }
        }
        .clipped()
        .cornerRadius(cornerRadius)
    }
}
