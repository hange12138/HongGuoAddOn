import SwiftUI

/// 打开播放页所需的全部信息（Hashable 供 NavigationStack 路由）。
struct PlayerRequest: Hashable {
    let seriesID: String
    let title: String
    var cover: String?
    let episodes: [HGEpisode]
    let startIndex: Int
    let startAt: Double
}

@MainActor
final class DetailViewModel: ObservableObject {
    @Published var detail: HGDetail?
    @Published var loading = false
    @Published var errorText: String?
    @Published var record: WatchRecord?

    func load(seriesID: String) async {
        record = HistoryStore.record(for: seriesID)
        guard detail == nil, !loading else { return }
        loading = true
        errorText = nil
        do {
            detail = try await HongGuoAPI.episodes(seriesID: seriesID)
        } catch is CancellationError {
        } catch {
            errorText = error.localizedDescription
        }
        loading = false
    }

    func retry(seriesID: String) {
        detail = nil
        Task { await load(seriesID: seriesID) }
    }
}

struct DetailView: View {
    let series: HGSeries
    @StateObject private var model = DetailViewModel()

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 5)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if model.loading {
                    HStack {
                        Spacer()
                        ProgressView("加载剧集…")
                        Spacer()
                    }
                    .padding(.vertical, 24)
                } else if let errorText = model.errorText {
                    VStack(spacing: 12) {
                        Text(errorText)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                        Button("重试") { model.retry(seriesID: series.series_id) }
                            .buttonStyle(.bordered)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                } else if let detail = model.detail {
                    if let record = model.record,
                       let index = detail.episodes.firstIndex(where: { $0.vid == record.episodeVID }) {
                        NavigationLink(value: request(detail: detail, index: index,
                                                      startAt: record.position)) {
                            Label("继续观看 · \(record.progressText)", systemImage: "play.fill")
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    Text("选集（共\(detail.episodes.count)集）")
                        .font(.headline)
                    LazyVGrid(columns: columns, spacing: 10) {
                        ForEach(Array(detail.episodes.enumerated()), id: \.element.vid) { index, episode in
                            NavigationLink(value: request(detail: detail, index: index,
                                                          startAt: startPosition(for: episode))) {
                                Text("\(episode.number)")
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(isCurrent(episode)
                                                ? Color.accentColor.opacity(0.2)
                                                : Color.secondary.opacity(0.12))
                                    .cornerRadius(8)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(16)
        }
        .navigationTitle(model.detail?.series_title ?? series.series_title)
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.load(seriesID: series.series_id) }
        .onAppear {
            model.record = HistoryStore.record(for: series.series_id)
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            CoverImage(url: coverURL)
                .frame(width: 96, height: 128)
            VStack(alignment: .leading, spacing: 8) {
                Text(model.detail?.series_title ?? series.series_title)
                    .font(.title3.bold())
                if let count = model.detail?.episodes.count ?? series.episode_count, count > 0 {
                    Text("全\(count)集")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                if let tags = series.tags, !tags.isEmpty {
                    Text(tags.joined(separator: " · "))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
                if let description = model.detail?.description ?? series.description,
                   !description.isEmpty {
                    Text(description)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .lineLimit(5)
                }
            }
            Spacer()
        }
    }

    private var coverURL: URL? {
        if let cover = model.detail?.cover, !cover.isEmpty {
            return URL(string: cover)
        }
        return series.coverURL
    }

    private func isCurrent(_ episode: HGEpisode) -> Bool {
        model.record?.episodeVID == episode.vid
    }

    private func startPosition(for episode: HGEpisode) -> Double {
        guard let record = model.record, record.episodeVID == episode.vid else { return 0 }
        return record.position
    }

    private func request(detail: HGDetail, index: Int, startAt: Double) -> PlayerRequest {
        PlayerRequest(seriesID: detail.series_id,
                      title: detail.series_title,
                      cover: detail.cover ?? series.cover,
                      episodes: detail.episodes,
                      startIndex: index,
                      startAt: startAt)
    }
}
