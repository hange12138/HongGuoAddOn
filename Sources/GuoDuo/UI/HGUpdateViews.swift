import SwiftUI

/// 关于详情：剧多版本、作者 N、开源仓库、开源致谢、协议。
/// 插件版无更新检查/热更新（不连作者服务器），新版在 GitHub 仓库构建。
struct HGAboutScreen: View {
    @Environment(\.openURL) private var openURL

    private struct Credit: Identifiable { let name: String; let repo: String; let license: String; let use: String; var id: String { repo } }
    private let credits: [Credit] = [
        Credit(name: "GuoDuo 果多", repo: "81199000/GuoDuo", license: "GPL-3.0",
               use: "界面与功能整套移植来源：主页、播放页、选集、我的、设置、TV 联动"),
        Credit(name: "hongguo-drama", repo: HGUpdateChecker.upstreamRepo, license: "GPL-3.0",
               use: "取源核心：签名、取片源、解密、搜索、分类、弹幕"),
        Credit(name: "绿果TV", repo: "Amor5207/lvguo-tv", license: "GPL-3.0",
               use: "参考实现：账号推荐流、云端历史 / 收藏、手机号登录、分集评论"),
        Credit(name: "DouDuo", repo: "81199000/DouDuo", license: "MIT",
               use: "播放器、手势、弹幕引擎、右侧栏、缓存管理界面"),
    ]

    var body: some View {
        List {
            Section {
                VStack(spacing: 8) {
                    HGAssetImage(name: "FamilyGuoDuo").scaledToFill()
                        .frame(width: 72, height: 72)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    Text("剧多").font(.title2.weight(.bold)).foregroundStyle(HGTheme.textPrimary)
                    Text("作者 N · 版本 \(HGUpdateChecker.currentVersion)（\(HGUpdateChecker.currentBuild)）")
                        .font(.footnote.monospacedDigit()).foregroundStyle(HGTheme.textSecondary)
                        .accessibilityIdentifier("hg.about.version")
                    Text("仅供个人学习使用")
                        .font(.footnote).foregroundStyle(HGTheme.textSecondary)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 8)
                .listRowBackground(Color.clear)
            }

            Section {
                Button { openURL(HGUpdateChecker.repoURL) } label: {
                    HGSettingRow(icon: "chevron.left.forwardslash.chevron.right", tint: HGTheme.settingGray, title: "剧多开源仓库",
                                 subtitle: HGUpdateChecker.repo) { link }
                }
                .accessibilityIdentifier("hg.about.repo")
            } header: { Text("版本") }
            .listRowBackground(HGTheme.groupedRow)

            Section {
                ForEach(credits) { c in
                    Button { if let u = URL(string: "https://github.com/\(c.repo)") { openURL(u) } } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(c.name).font(.body.weight(.semibold)).foregroundStyle(HGTheme.textPrimary)
                                Text(c.license).font(.caption2.weight(.semibold)).foregroundStyle(HGTheme.textSecondary)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(HGTheme.surfaceHigh, in: Capsule())
                                Spacer(minLength: 4)
                                link
                            }
                            Text(c.repo).font(.caption.monospaced()).foregroundStyle(HGTheme.textTertiary)
                            Text(c.use).font(.footnote).foregroundStyle(HGTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 4)
                    }
                    .accessibilityIdentifier("hg.about.credit.\(c.name)")
                }
            } header: { Text("开源致谢") } footer: {
                Text("感谢以上项目的原作者，以及他们致谢的上游贡献者。")
            }
            .listRowBackground(HGTheme.groupedRow)

            Section {
                Text("剧多以 GPL-3.0 协议开源，仅供个人学习使用。本插件只做第三方播放，内容版权归红果短剧及原作者所有，与红果短剧 / 字节跳动、西饭、河马及任何内容方没有任何隶属、合作或授权关系。")
                    .font(.footnote).foregroundStyle(HGTheme.textSecondary)
            } header: { Text("协议") }
            .listRowBackground(HGTheme.groupedRow)
        }
        .scrollContentBackground(.hidden)
        .background(HGTheme.groupedBackground)
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var link: some View {
        Image(systemName: "arrow.up.right").font(.caption.weight(.semibold)).foregroundStyle(HGTheme.textTertiary)
    }
}
