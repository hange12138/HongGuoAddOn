import SwiftUI

/// 插件根页面：Netflix 式发现页（大图推荐 + 横向海报行）+ 搜索 + 继续观看。
/// 深色背景衬托海报，分类条与大图信息条走 GlassStyle 的玻璃材质。
struct HongGuoRootView: View {
    var body: some View {
        NavigationStack {
            HomeView()
                .navigationDestination(for: HGSeries.self) { series in
                    DetailView(series: series)
                }
                .navigationDestination(for: PlayerRequest.self) { request in
                    PlayerView(request: request)
                }
        }
    }
}

@MainActor
final class HomeViewModel: ObservableObject {
    @Published var category: HGBrowseCategory = .hot
    @Published var series: [HGSeries] = []
    /// 其余分类各取第 1 页组成的横向行，缓存后不重复请求；
    /// 某分类请求失败只是该行不显示，不整页报错。
    @Published var otherRows: [HGBrowseCategory: [HGSeries]] = [:]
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
    private var rowsTask: Task<Void, Never>?

    var coreError: String? { HongGuoAPI.coreLoadError }

    func onAppear() {
        history = HistoryStore.all()
        if series.isEmpty, !loading {
            reload()
        }
        fetchOtherRows()
    }

    /// 下拉刷新：当前分类重新分页，其余分类行一并强制刷新。
    func refresh() {
        reload()
        fetchOtherRows(force: true)
    }

    func selectCategory(_ newCategory: HGBrowseCategory) {
        guard newCategory != category else { return }
        // 当前分类已加载的数据先存进行缓存，切走后它作为「其余分类行」
        // 直接显示，不用再发一次请求。
        if !series.isEmpty {
            otherRows[category] = Array(series.prefix(24))
        }
        category = newCategory
        reload()
        fetchOtherRows()
    }

    func reload() {
        loadTask?.cancel()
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
                // 切换分类时取消，不报错
            } catch {
                if series.isEmpty {
                    errorText = error.localizedDescription
                }
            }
            loading = false
        }
    }

    /// 并行取其余分类第 1 页组行：每分类一次请求，已缓存的不再请求
    /// （force 时全部重取）。失败的分类不进缓存、该行不显示，
    /// 下次进页面或下拉刷新时再补。
    func fetchOtherRows(force: Bool = false) {
        let targets = HGBrowseCategory.allCases.filter {
            $0 != category && (force || otherRows[$0] == nil)
        }
        guard !targets.isEmpty else { return }
        rowsTask?.cancel()
        rowsTask = Task {
            let fetched = await withTaskGroup(
                of: (HGBrowseCategory, [HGSeries]?).self,
                returning: [HGBrowseCategory: [HGSeries]].self
            ) { group in
                for target in targets {
                    group.addTask {
                        do {
                            let result = try await HongGuoAPI.browse(category: target, page: 1)
                            return (target, result.results)
                        } catch {
                            return (target, nil)
                        }
                    }
                }
                var collected: [HGBrowseCategory: [HGSeries]] = [:]
                for await (target, results) in group {
                    if let results, !results.isEmpty {
                        collected[target] = results
                    }
                }
                return collected
            }
            guard !Task.isCancelled else { return }
            for (target, results) in fetched {
                otherRows[target] = results
            }
        }
    }

    func submitSearch() {
        let keyword = searchKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return }
        searching = true
        searchResults = []
        searchPage = 0
        searchCursor = nil
        searchHasMore = false
        loadMoreSearch(keyword: keyword)
    }

    func exitSearch() {
        searching = false
        searchKeyword = ""
        searchResults = []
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
                guard !Task.isCancelled else { return }
                searchPage = nextPage
                searchCursor = result.cursor
                let known = Set(searchResults.map { $0.series_id })
                searchResults.append(contentsOf: result.results.filter { !known.contains($0.series_id) })
                searchHasMore = result.hasMore ?? false
            } catch is CancellationError {
            } catch {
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

    /// Netflix 式近黑背景（#141414）。
    private let pageBackground = Color(red: 0.08, green: 0.08, blue: 0.08)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if let coreError = model.coreError {
                    errorBanner(coreError)
                        .padding(.horizontal, 16)
                }
                if model.searching {
                    searchSection
                        .padding(.horizontal, 16)
                } else {
                    categoryBar
                        .padding(.horizontal, 16)
                    if let hero = model.series.first {
                        heroSection(hero)
                            .padding(.horizontal, 16)
                    }
                    if !model.history.isEmpty {
                        historySection
                    }
                    if model.series.count > 1 {
                        posterRow(title: model.category.title,
                                  items: Array(model.series.dropFirst()),
                                  isCurrentCategory: true)
                    }
                    ForEach(HGBrowseCategory.allCases.filter { $0 != model.category }) { category in
                        if let items = model.otherRows[category], !items.isEmpty {
                            posterRow(title: category.title,
                                      items: items,
                                      isCurrentCategory: false)
                        }
                    }
                    browseFooter
                        .padding(.horizontal, 16)
                }
                if let errorText = model.errorText {
                    errorBanner(errorText)
                        .padding(.horizontal, 16)
                }
                if model.loading {
                    HStack {
                        Spacer()
                        ProgressView()
                            .tint(.white)
                        Spacer()
                    }
                    .padding(.vertical, 4)
                }
            }
            .padding(.vertical, 16)
        }
        .background(pageBackground.ignoresSafeArea())
        .navigationTitle("红果")
        .toolbarBackground(pageBackground.opacity(0.92), for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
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

    // MARK: - 分类玻璃条

    private var categoryBar: some View {
        HStack(spacing: 4) {
            ForEach(HGBrowseCategory.allCases) { category in
                let selected = category == model.category
                Button {
                    model.selectCategory(category)
                } label: {
                    Text(category.title)
                        .font(.subheadline.weight(selected ? .semibold : .regular))
                        .foregroundColor(selected ? .black : .white.opacity(0.85))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(selected ? Color.white : Color.clear, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(5)
        .glassBar(cornerRadius: 22)
        .animation(.easeInOut(duration: 0.2), value: model.category)
    }

    // MARK: - 顶部大图推荐（当前分类第一部）

    private func heroSection(_ hero: HGSeries) -> some View {
        NavigationLink(value: hero) {
            ZStack(alignment: .bottomLeading) {
                CoverImage(url: hero.coverURL, cornerRadius: 20)
                    .aspectRatio(4.0 / 3.0, contentMode: .fit)
                LinearGradient(colors: [.clear, .clear, Color.black.opacity(0.88)],
                               startPoint: .top, endPoint: .bottom)
                    .cornerRadius(20)
                VStack(alignment: .leading, spacing: 10) {
                    Text(hero.series_title)
                        .font(.title2.bold())
                        .foregroundColor(.white)
                        .lineLimit(2)
                        .shadow(color: .black.opacity(0.6), radius: 6, x: 0, y: 2)
                    if let meta = heroMetaText(hero) {
                        Text(meta)
                            .font(.subheadline)
                            .foregroundColor(.white.opacity(0.85))
                            .lineLimit(1)
                    }
                    // 信息 / 入口条：玻璃材质，整块大图点进详情
                    HStack(spacing: 12) {
                        HStack(spacing: 6) {
                            Image(systemName: "play.fill")
                            Text("播放")
                                .fontWeight(.semibold)
                        }
                        .foregroundColor(.black)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(Color.white, in: Capsule())
                        HStack(spacing: 4) {
                            Text("详情")
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundColor(.white)
                        Spacer()
                        if let heat = hero.heat, !heat.isEmpty {
                            Text(heat)
                                .font(.footnote)
                                .foregroundColor(.white.opacity(0.75))
                                .lineLimit(1)
                        }
                    }
                    .padding(10)
                    .glassBar(cornerRadius: 18)
                }
                .padding(14)
            }
            .overlay(alignment: .topLeading) {
                if let badge = hero.badge, !badge.isEmpty {
                    Text(badge)
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .glassBar(cornerRadius: 14)
                        .padding(12)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.45), radius: 16, x: 0, y: 8)
        }
        .buttonStyle(.plain)
    }

    private func heroMetaText(_ series: HGSeries) -> String? {
        var parts: [String] = []
        if let count = series.episode_count, count > 0 {
            parts.append("全\(count)集")
        }
        if let tags = series.tags, !tags.isEmpty {
            parts.append(tags.prefix(3).joined(separator: " · "))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: - 横向海报行

    private func rowTitle(_ title: String) -> some View {
        Text(title)
            .font(.title3.bold())
            .foregroundColor(.white)
            .padding(.horizontal, 16)
    }

    private func posterRow(title: String, items: [HGSeries],
                           isCurrentCategory: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            rowTitle(title)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(items) { item in
                        NavigationLink(value: item) {
                            PosterCard(series: item)
                                .frame(width: 118)
                        }
                        .buttonStyle(.plain)
                    }
                    if isCurrentCategory, model.hasMore {
                        // 行尾出现即触发下一页，分页不丢
                        VStack(spacing: 8) {
                            ProgressView()
                                .tint(.white)
                            Text("加载中")
                                .font(.caption)
                                .foregroundColor(.white.opacity(0.6))
                        }
                        .frame(width: 64, height: 157)
                        .onAppear { model.loadMore() }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    /// 当前分类分页的兜底入口（行尾自动加载之外，也能手动点）。
    @ViewBuilder
    private var browseFooter: some View {
        if model.series.isEmpty, !model.loading, model.errorText == nil,
           model.coreError == nil {
            Text("暂无内容，下拉刷新试试")
                .font(.subheadline)
                .foregroundColor(.white.opacity(0.6))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
        } else if model.hasMore, !model.loading {
            Button {
                model.loadMore()
            } label: {
                HStack(spacing: 6) {
                    Text("加载更多\(model.category.title)")
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                }
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .glassBar(cornerRadius: 16)
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - 继续观看

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            rowTitle("继续观看")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(model.history) { record in
                        NavigationLink(value: HGSeries(series_id: record.seriesID,
                                                       series_title: record.title,
                                                       cover: record.cover)) {
                            VStack(alignment: .leading, spacing: 6) {
                                ZStack(alignment: .bottomLeading) {
                                    CoverImage(url: record.coverURL, cornerRadius: 12)
                                        .frame(width: 118, height: 157)
                                    Image(systemName: "play.fill")
                                        .font(.footnote)
                                        .foregroundColor(.white)
                                        .frame(width: 34, height: 34)
                                        .background(Color.black.opacity(0.5), in: Circle())
                                        .overlay(Circle().strokeBorder(
                                            Color.white.opacity(0.35), lineWidth: 1))
                                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    // Netflix 式观看进度条
                                    ZStack(alignment: .leading) {
                                        Capsule()
                                            .fill(Color.white.opacity(0.3))
                                        Capsule()
                                            .fill(Color.red)
                                            .frame(width: 118 * progressFraction(record))
                                    }
                                    .frame(width: 118, height: 3)
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 12,
                                                            style: .continuous))
                                Text(record.title)
                                    .font(.subheadline)
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                    .frame(width: 118, alignment: .leading)
                                Text(record.progressText)
                                    .font(.caption)
                                    .foregroundColor(.white.opacity(0.6))
                                    .lineLimit(1)
                                    .frame(width: 118, alignment: .leading)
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
                .padding(.horizontal, 16)
            }
        }
    }

    private func progressFraction(_ record: WatchRecord) -> CGFloat {
        guard record.duration > 0 else { return 0 }
        return CGFloat(min(max(record.position / record.duration, 0), 1))
    }

    // MARK: - 搜索（保持网格）

    private var searchSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("搜索结果")
                .font(.title3.bold())
                .foregroundColor(.white)
            if model.searchResults.isEmpty, !model.loading {
                Text("没有找到相关短剧")
                    .foregroundColor(.white.opacity(0.6))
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
                .foregroundColor(.white)
            Spacer()
        }
        .padding(12)
        .background(Color.orange.opacity(0.18),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.35), lineWidth: 1)
        )
    }
}

/// 横向行里的海报卡：圆角海报 + 标题 + 集数/热度。
struct PosterCard: View {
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
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.55), in: Capsule())
                            .padding(6)
                    }
                }
            Text(series.series_title)
                .font(.subheadline)
                .foregroundColor(.white)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let meta = series.metaText {
                Text(meta)
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.6))
                    .lineLimit(1)
            }
        }
    }
}

/// 搜索网格卡（深色版）。
struct SeriesCard: View {
    let series: HGSeries

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CoverImage(url: series.coverURL, cornerRadius: 12)
                .aspectRatio(3.0 / 4.0, contentMode: .fit)
            Text(series.series_title)
                .font(.subheadline)
                .foregroundColor(.white)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let meta = series.metaText {
                Text(meta)
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.6))
                    .lineLimit(1)
            }
        }
    }
}

private extension HGSeries {
    /// 「全X集 · 热度」，两者都缺时为 nil。
    var metaText: String? {
        var parts: [String] = []
        if let count = episode_count, count > 0 {
            parts.append("全\(count)集")
        }
        if let heat, !heat.isEmpty {
            parts.append(heat)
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
