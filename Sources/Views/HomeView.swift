import SwiftUI

/// 插件根页面：发现列表 + 搜索 + 继续观看。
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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let coreError = model.coreError {
                    errorBanner(coreError)
                }
                if model.searching {
                    searchSection
                } else {
                    if !model.history.isEmpty {
                        historySection
                    }
                    categoryPicker
                    browseSection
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
                    .padding(.vertical, 12)
                }
            }
            .padding(16)
        }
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
                model.reload()
            }
        }
        .onAppear { model.onAppear() }
    }

    private func errorBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
            Text(text)
                .font(.footnote)
            Spacer()
        }
        .padding(12)
        .background(Color.orange.opacity(0.12))
        .cornerRadius(10)
    }

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("继续观看")
                .font(.headline)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(model.history) { record in
                        NavigationLink(value: HGSeries(series_id: record.seriesID,
                                                       series_title: record.title,
                                                       cover: record.cover)) {
                            VStack(alignment: .leading, spacing: 4) {
                                CoverImage(url: record.coverURL)
                                    .frame(width: 84, height: 112)
                                Text(record.title)
                                    .font(.caption)
                                    .lineLimit(1)
                                    .frame(width: 84, alignment: .leading)
                                Text(record.progressText)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                    .frame(width: 84, alignment: .leading)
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

    private var categoryPicker: some View {
        Picker("分类", selection: $model.category) {
            ForEach(HGBrowseCategory.allCases) { category in
                Text(category.title).tag(category)
            }
        }
        .pickerStyle(.segmented)
        .onChange(of: model.category) { _ in
            model.reload()
        }
    }

    private var browseSection: some View {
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

    private var searchSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("搜索结果")
                .font(.headline)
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
}

struct SeriesCard: View {
    let series: HGSeries

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CoverImage(url: series.coverURL)
                .aspectRatio(3.0 / 4.0, contentMode: .fit)
            Text(series.series_title)
                .font(.subheadline)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let count = series.episode_count, count > 0 {
                Text("全\(count)集")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else if let heat = series.heat, !heat.isEmpty {
                Text(heat)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

struct CoverImage: View {
    let url: URL?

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
        .cornerRadius(8)
    }
}
