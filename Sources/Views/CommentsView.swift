import SwiftUI

/// 本集评论（只看，不发；无登录）。分页用 JS 核心返回的 cursor。
@MainActor
final class CommentsViewModel: ObservableObject {
    @Published var comments: [HGComment] = []
    @Published var total: Int?
    @Published var loading = false
    @Published var errorText: String?
    @Published var hasMore = false

    private var cursor: String?
    private var offset = 0

    func load(seriesID: String, vid: String, reset: Bool) async {
        guard !loading else { return }
        if reset {
            comments = []
            cursor = nil
            offset = 0
            hasMore = false
            errorText = nil
        }
        loading = true
        do {
            let page = try await HongGuoAPI.comments(seriesID: seriesID, vid: vid,
                                                     offset: offset, cursor: cursor)
            let known = Set(comments.map { $0.id })
            comments.append(contentsOf: page.items.filter { !known.contains($0.id) })
            total = page.total ?? total
            cursor = page.cursor
            offset = comments.count
            hasMore = (page.hasMore ?? false) && page.cursor != nil
            if page.items.isEmpty { hasMore = false }
        } catch is CancellationError {
        } catch {
            if comments.isEmpty {
                errorText = error.localizedDescription
            }
            hasMore = false
        }
        loading = false
    }
}

struct CommentsView: View {
    let seriesID: String
    let vid: String
    let episodeNumber: Int

    @StateObject private var model = CommentsViewModel()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if model.loading, model.comments.isEmpty {
                    ProgressView("加载评论…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorText = model.errorText, model.comments.isEmpty {
                    VStack(spacing: 12) {
                        Text(errorText)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                        Button("重试") {
                            Task { await model.load(seriesID: seriesID, vid: vid, reset: true) }
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.comments.isEmpty {
                    Text("本集暂无评论")
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(model.comments) { comment in
                            commentRow(comment)
                                .onAppear {
                                    if comment.id == model.comments.last?.id, model.hasMore {
                                        Task {
                                            await model.load(seriesID: seriesID, vid: vid,
                                                             reset: false)
                                        }
                                    }
                                }
                        }
                        if model.loading {
                            HStack {
                                Spacer()
                                ProgressView()
                                Spacer()
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .task { await model.load(seriesID: seriesID, vid: vid, reset: true) }
        }
    }

    private var title: String {
        if let total = model.total, total > 0 {
            return "第\(episodeNumber)集评论（\(total)）"
        }
        return "第\(episodeNumber)集评论"
    }

    private func commentRow(_ comment: HGComment) -> some View {
        HStack(alignment: .top, spacing: 10) {
            AsyncImage(url: comment.avatarURL) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                default:
                    ZStack {
                        Color.secondary.opacity(0.15)
                        Image(systemName: "person.fill")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }
            .frame(width: 36, height: 36)
            .clipShape(Circle())

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(comment.author)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    if !comment.dateText.isEmpty {
                        Text(comment.dateText)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
                Text(comment.content)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 16) {
                    if let likes = comment.likes, likes > 0 {
                        Label("\(likes)", systemImage: "heart")
                    }
                    if let replies = comment.replies, replies > 0 {
                        Label("\(replies)", systemImage: "bubble.right")
                    }
                }
                .font(.caption)
                .foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}
