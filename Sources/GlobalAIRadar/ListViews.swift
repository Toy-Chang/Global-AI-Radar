import SwiftUI
import RadarCore

struct ArticleListView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List(selection: $model.selectedID) {
            ForEach(model.articles) { a in
                ArticleRow(article: a).tag(a.id)
                    .contextMenu {
                        Button(a.isBookmarked ? "取消收藏" : "收藏") { model.toggleBookmark(a.id) }
                        Button("在浏览器中打开原文") { if let u = URL(string: a.url) { NSWorkspace.shared.open(u) } }
                        Button("复制链接") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(a.url, forType: .string) }
                    }
            }
        }
        .listStyle(.inset)
        .overlay {
            if model.articles.isEmpty {
                ContentUnavailableView(model.search.isEmpty ? "暂无资讯" : "没有匹配结果",
                                       systemImage: model.search.isEmpty ? "tray" : "magnifyingglass",
                                       description: Text(model.search.isEmpty ? "点击工具栏的刷新按钮开始采集。" : "搜索标题、中文标题、摘要、标签、来源和正文。"))
            }
        }
        .searchable(text: $model.search, placement: .toolbar, prompt: "搜索资讯")
        .onChange(of: model.search) { _, _ in model.reloadArticles() }
        .navigationTitle(model.section.title)
        .navigationSubtitle("\(model.articles.count) 条")
        .toolbar {
            ToolbarItem {
                Toggle(isOn: $model.showAll) { Label("显示已过滤", systemImage: "line.3.horizontal.decrease.circle") }
                    .help("同时显示被本地预过滤或判定为重复的资讯")
                    .onChange(of: model.showAll) { _, _ in model.reloadArticles() }
            }
        }
    }
}

struct ArticleRow: View {
    let article: Article
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            ScoreBadge(score: article.rankScore, ai: article.aiScore != nil)
            VStack(alignment: .leading, spacing: 3) {
                Text(article.zhTitle ?? article.title)
                    .font(.system(size: 13, weight: article.isRead ? .regular : .semibold))
                    .lineLimit(2)
                if article.zhTitle != nil {
                    Text(article.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                HStack(spacing: 6) {
                    Text(article.sourceName)
                    Text("·")
                    Text(article.publishedAt.map(relativeDate) ?? "采集于 " + relativeDate(article.fetchedAt))
                    if article.clusterSize > 1 { Label("\(article.clusterSize) 个来源", systemImage: "square.stack").labelStyle(.titleAndIcon) }
                    if article.status == .filtered { Text("已过滤").foregroundStyle(.orange) }
                    if article.status == .duplicate { Text("重复").foregroundStyle(.orange) }
                    if article.isBookmarked { Image(systemName: "star.fill").foregroundStyle(.yellow) }
                }
                .font(.caption2).foregroundStyle(.secondary)
                let s = article.zhSummary ?? article.summary
                if !s.isEmpty {
                    Text(s).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
        .padding(.vertical, 3)
    }
}

struct BriefingView: View {
    @EnvironmentObject var model: AppModel
    let kind: BriefingKind
    @ViewState private var selectedKey: String?

    var list: [Briefing] { kind == .daily ? model.dailyBriefings : model.weeklyBriefings }
    var current: Briefing? { list.first { $0.periodKey == selectedKey } ?? list.first }

    var body: some View {
        Group {
            if let b = current {
                let map = model.articles(ids: b.sections.flatMap { $0.items.map(\.articleID) })
                List(selection: $model.selectedID) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(b.headline).font(.title3.weight(.semibold))
                        if !b.overview.isEmpty { Text(b.overview).foregroundStyle(.secondary) }
                        Text("\(b.periodKey) · \(b.generatedBy == "local" ? "本地排序生成" : "AI 生成：\(b.generatedBy)") · \(b.createdAt.formatted(date: .omitted, time: .shortened))")
                            .font(.caption2).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 6)
                    .selectionDisabled()
                    ForEach(Array(b.sections.enumerated()), id: \.offset) { _, s in
                        Section(s.title) {
                            ForEach(s.items, id: \.articleID) { it in
                                if let a = map[it.articleID] {
                                    VStack(alignment: .leading, spacing: 3) {
                                        ArticleRow(article: a)
                                        if !it.comment.isEmpty && b.generatedBy != "local" {
                                            Label(it.comment, systemImage: "sparkles")
                                                .font(.caption).foregroundStyle(.purple).padding(.leading, 34)
                                                .help("AI 点评（非原文）")
                                        }
                                    }
                                    .tag(a.id)
                                }
                            }
                        }
                    }
                    if !b.trends.isEmpty {
                        Section("趋势观察（AI 分析）") {
                            ForEach(b.trends, id: \.self) { Text("• " + $0).font(.callout) }
                        }
                    }
                }
                .listStyle(.inset)
            } else {
                ContentUnavailableView {
                    Label(kind == .daily ? "还没有今日简报" : "还没有每周总结", systemImage: "newspaper")
                } description: {
                    Text("计划任务会按设置时间自动生成；也可以立即生成。")
                } actions: {
                    Button("立即生成") { Task { await model.generateBriefing(kind) } }.disabled(model.running != nil)
                }
            }
        }
        .navigationTitle(kind == .daily ? "今日简报" : "每周总结")
        .toolbar {
            ToolbarItemGroup {
                if list.count > 1 {
                    Picker("历史", selection: Binding(get: { current?.periodKey ?? "" }, set: { selectedKey = $0 })) {
                        ForEach(list) { Text($0.periodKey).tag($0.periodKey) }
                    }
                    .frame(width: 140)
                    .help("查看历史简报")
                }
                Button { Task { await model.generateBriefing(kind) } } label: { Label("重新生成", systemImage: "wand.and.stars") }
                    .disabled(model.running != nil)
                    .help("采集最新资讯并重新生成本期简报")
            }
        }
    }
}
