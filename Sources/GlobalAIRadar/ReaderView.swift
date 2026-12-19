import SwiftUI
import RadarCore

enum ReaderMode: String, CaseIterable, Identifiable {
    case bilingual, english, chinese
    var id: String { rawValue }
    var title: String { self == .bilingual ? "双语" : self == .english ? "英文" : "中文" }
}

struct ReaderView: View {
    @EnvironmentObject var model: AppModel
    let articleID: Int64
    @Binding var focus: Bool

    @ViewState private var article: Article?
    @ViewState private var translation: RadarCore.Translation?
    @ViewState private var others: [Article] = []
    @ViewState private var busy: String?
    @ViewState private var error: String?
    @ViewState private var confirmTranslate = false
    @AppStorage("readerMode") private var modeRaw = ReaderMode.bilingual.rawValue
    @AppStorage("syncScroll") private var syncScroll = true
    @AppStorage("readerFontSize") private var fontSize = 15.0

    var mode: ReaderMode { ReaderMode(rawValue: modeRaw) ?? .bilingual }

    var body: some View {
        Group {
            if let a = article {
                content(a)
            } else {
                ProgressView()
            }
        }
        .task(id: model.dataVersion) { load() }
        .toolbar { toolbar }
        .alert("翻译全文", isPresented: $confirmTranslate) {
            Button("开始翻译") { Task { await translate() } }
            Button("取消", role: .cancel) {}
        } message: {
            if let a = article {
                let e = TranslateTask(gateway: model.engine.gateway, store: model.store).estimate(a)
                Text("预计约 \(e.tokens) tokens" + (e.costUSD > 0 ? String(format: "，约 $%.4f", e.costUSD) : "") +
                     "。模型：\(model.engine.gateway.activeModelLabel)。受每日预算与单任务上限约束，中途停止时会保留已翻译部分。")
            }
        }
    }

    func load() {
        article = try? model.store.article(articleID)
        translation = model.store.translation(articleID)
        others = article.flatMap { try? model.store.clusterMembers(of: $0) } ?? []
        model.markRead(articleID)
    }

    // MARK: Layout

    @ViewBuilder func content(_ a: Article) -> some View {
        VStack(spacing: 0) {
            if let busy { banner(busy, icon: nil, color: .accentColor) }
            if let error { banner(error, icon: "exclamationmark.triangle", color: .orange) }
            if mode == .bilingual && !syncScroll {
                HStack(spacing: 0) {
                    ScrollView { VStack(alignment: .leading, spacing: 14) { englishHeader(a); ForEach(Array(rows(a).enumerated()), id: \.offset) { _, r in enText(r.en) } } .padding(24) }
                    Divider()
                    ScrollView { VStack(alignment: .leading, spacing: 14) { chineseHeader(a); ForEach(Array(rows(a).enumerated()), id: \.offset) { _, r in zhText(r.zh) }; analysis(a) } .padding(24) }
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        switch mode {
                        case .bilingual:
                            HStack(alignment: .top, spacing: 24) {
                                englishHeader(a).frame(maxWidth: .infinity, alignment: .leading)
                                chineseHeader(a).frame(maxWidth: .infinity, alignment: .leading)
                            }
                            ForEach(Array(rows(a).enumerated()), id: \.offset) { _, r in
                                HStack(alignment: .top, spacing: 24) {
                                    enText(r.en).frame(maxWidth: .infinity, alignment: .leading)
                                    zhText(r.zh).frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            analysis(a)
                        case .english:
                            englishHeader(a)
                            ForEach(Array(a.paragraphs.enumerated()), id: \.offset) { _, p in enText(p) }
                        case .chinese:
                            chineseHeader(a)
                            if let t = translation {
                                ForEach(Array(t.paragraphs.enumerated()), id: \.offset) { _, p in zhText(p.zh) }
                            }
                            analysis(a)
                        }
                        relatedSources()
                    }
                    .padding(24)
                    .frame(maxWidth: mode == .bilingual ? 1400 : 820, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    struct Row { var en: String; var zh: String? }

    /// Paragraph rows. Translated paragraphs carry their own English text, so alignment never depends on re-splitting.
    func rows(_ a: Article) -> [Row] {
        let paras = a.paragraphs
        guard let t = translation, !t.paragraphs.isEmpty else { return paras.map { Row(en: $0, zh: nil) } }
        var r = t.paragraphs.map { Row(en: $0.en, zh: $0.zh.isEmpty ? nil : $0.zh) }
        if paras.count > r.count { r += paras.dropFirst(r.count).map { Row(en: $0, zh: nil) } }
        return r
    }

    func englishHeader(_ a: Article) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(a.title).font(.system(size: fontSize + 9, weight: .bold)).textSelection(.enabled)
            HStack(spacing: 6) {
                Text(a.sourceName).fontWeight(.medium)
                if let au = a.author, !au.isEmpty { Text("· \(au)") }
                Text("· " + (a.publishedAt.map { $0.formatted(date: .long, time: .shortened) } ?? "发布日期未提供（采集于 \(a.fetchedAt.formatted(date: .abbreviated, time: .shortened))）"))
            }
            .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                originBadge(a)
                if a.contentOrigin == .feedExcerpt || a.contentOrigin == .metadata {
                    Button("提取正文") { Task { await extract() } }.controlSize(.small).disabled(busy != nil)
                        .help("以阅读模式读取该文章的公开网页正文（与在浏览器中打开相同的公开访问）")
                }
                Link(destination: URL(string: a.url) ?? URL(string: "about:blank")!) {
                    Label("原文链接", systemImage: "arrow.up.right.square")
                }.font(.caption)
                if let d = a.extra["discussion"], let u = URL(string: d) {
                    Link(destination: u) { Label("HN 讨论", systemImage: "bubble.left.and.bubble.right") }.font(.caption)
                }
                if a.injectionFlag {
                    Label("检测到疑似提示词注入文本，已按数据处理", systemImage: "shield.lefthalf.filled")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            if a.paragraphs.isEmpty {
                Text("此来源只提供了标题与元数据。点击“提取正文”尝试以阅读模式读取公开页面，或在浏览器中打开原文。")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    func originBadge(_ a: Article) -> some View {
        let warn = a.contentOrigin == .feedExcerpt || a.contentOrigin == .metadata || a.contentOrigin == .abstract
        return Text(a.contentOrigin.label)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background((warn ? Color.orange : Color.green).opacity(0.15), in: Capsule())
            .foregroundStyle(warn ? Color.orange : Color.green)
            .help(warn ? "非全文：仅显示来源公开提供的部分内容" : "正文来自来源公开内容")
    }

    func chineseHeader(_ a: Article) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(translation?.zhTitle.nilIfEmpty ?? a.zhTitle ?? "（中文标题待生成）")
                .font(.system(size: fontSize + 7, weight: .bold))
                .foregroundStyle(translation == nil && a.zhTitle == nil ? .secondary : .primary)
                .textSelection(.enabled)
            if let t = translation {
                // Judge completeness against the CURRENT text: extracting the full page after
                // translating the excerpt adds paragraphs the stored translation does not cover.
                let done = t.paragraphs.count >= a.paragraphs.count && !t.paragraphs.contains { $0.zh.isEmpty }
                HStack {
                    Text("中文译文 · \(t.model) · \(done ? "已完成" : "部分翻译（\(t.paragraphs.filter { !$0.zh.isEmpty }.count)/\(a.paragraphs.count) 段）")")
                        .font(.caption).foregroundStyle(.secondary)
                    if !done { Button("继续翻译…") { confirmTranslate = true }.controlSize(.small).disabled(busy != nil) }
                }
            } else if !a.paragraphs.isEmpty {
                HStack {
                    Text("尚未翻译。").font(.caption).foregroundStyle(.secondary)
                    Button("翻译全文…") { confirmTranslate = true }.controlSize(.small).disabled(busy != nil)
                }
            }
        }
    }

    func enText(_ s: String) -> some View {
        Text(s).font(.system(size: fontSize)).lineSpacing(4).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder func zhText(_ s: String?) -> some View {
        if let s {
            Text(s).font(.system(size: fontSize)).lineSpacing(5).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        } else {
            Text(translation == nil ? "" : "（本段未翻译）").font(.caption).foregroundStyle(.tertiary)
        }
    }

    /// AI analysis: visually separated from the translation and always labeled.
    @ViewBuilder func analysis(_ a: Article) -> some View {
        let hasAny = a.zhSummary != nil || !a.keyPoints.isEmpty || !(translation?.insights.isEmpty ?? true) || !(translation?.concepts.isEmpty ?? true)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("AI 解读（不是原文翻译）", systemImage: "sparkles").font(.headline).foregroundStyle(.purple)
                Spacer()
                if let m = a.analysisModel ?? translation?.model { Text(m).font(.caption2).foregroundStyle(.secondary) }
            }
            if !hasAny {
                HStack {
                    Text("尚未进行 AI 分析。").foregroundStyle(.secondary)
                    Button("AI 分析") { Task { await analyze() } }.controlSize(.small).disabled(busy != nil)
                }
            }
            if let s = a.zhSummary, !s.isEmpty { labeled("摘要", s) }
            if !a.keyPoints.isEmpty { bullets("技术要点", a.keyPoints) }
            if let t = translation, !t.insights.isEmpty { bullets("核心观点", t.insights) }
            if let t = translation, !t.concepts.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("概念解释").font(.subheadline.weight(.semibold))
                    ForEach(t.concepts, id: \.term) { c in
                        (Text(c.term).font(.system(size: fontSize - 1, weight: .semibold, design: .monospaced)) + Text("：" + c.explain).font(.system(size: fontSize - 1)))
                            .textSelection(.enabled)
                    }
                }
            }
            if !a.tags.isEmpty {
                HStack { ForEach(a.tags, id: \.self) { Text($0).font(.caption2).padding(.horizontal, 6).padding(.vertical, 2).background(.quaternary, in: Capsule()) } }
            }
        }
        .padding(14)
        .background(Color.purple.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.purple.opacity(0.25)))
        .padding(.top, 10)
    }

    func labeled(_ title: String, _ s: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.subheadline.weight(.semibold))
            Text(s).font(.system(size: fontSize - 1)).textSelection(.enabled)
        }
    }

    func bullets(_ title: String, _ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.subheadline.weight(.semibold))
            ForEach(items, id: \.self) { Text("• " + $0).font(.system(size: fontSize - 1)).textSelection(.enabled) }
        }
    }

    @ViewBuilder func relatedSources() -> some View {
        if !others.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("其他来源的相同事件").font(.subheadline.weight(.semibold))
                ForEach(others) { o in
                    Link(destination: URL(string: o.url) ?? URL(string: "about:blank")!) {
                        Text("\(o.sourceName)：\(o.title)").font(.caption).lineLimit(1)
                    }
                }
            }
            .padding(.top, 8)
        }
    }

    func banner(_ text: String, icon: String?, color: Color) -> some View {
        HStack(spacing: 8) {
            if let icon { Image(systemName: icon) } else { ProgressView().controlSize(.small) }
            Text(text).font(.callout).textSelection(.enabled)
            Spacer()
            if icon != nil { Button { error = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless) }
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
        .background(color.opacity(0.12))
    }

    // MARK: Toolbar & actions

    @ToolbarContentBuilder var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Picker("阅读模式", selection: $modeRaw) {
                ForEach(ReaderMode.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented).frame(width: 150)
            if mode == .bilingual {
                Toggle(isOn: $syncScroll) { Label("同步滚动", systemImage: "arrow.up.and.down.text.horizontal") }
                    .help("开：段落左右对齐、同步滚动；关：左右独立滚动")
            }
            Menu {
                Button("提取正文（阅读模式）") { Task { await extract() } }
                Button(translation == nil ? "翻译全文…" : "继续 / 重新翻译…") { confirmTranslate = true }
                Button("重新 AI 分析") { Task { await analyze() } }
                Divider()
                Button("复制原文链接") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(article?.url ?? "", forType: .string) }
            } label: { Label("AI 与正文", systemImage: "sparkles") }
            .disabled(busy != nil)
            Button { model.toggleBookmark(articleID) } label: {
                Label("收藏", systemImage: article?.isBookmarked == true ? "star.fill" : "star")
            }
            Button { if let u = URL(string: article?.url ?? "") { NSWorkspace.shared.open(u) } } label: {
                Label("在浏览器中打开", systemImage: "safari")
            }
            Button { focus.toggle() } label: {
                Label("专注阅读", systemImage: focus ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
            }
            .help("隐藏导航与列表，进入独立双语阅读")
        }
    }

    func perform(_ label: String, _ op: @escaping () async throws -> Void) async {
        busy = label; error = nil
        do { try await op() } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        busy = nil
        load()
        model.reloadArticles()
    }

    func translate() async {
        await perform("正在翻译（按段落分块，保留已完成部分）…") {
            _ = try await model.engine.translate(articleID)
        }
    }

    func analyze() async {
        await perform("AI 分析中…") {
            try model.store.setStatus(articleID, .pending)
            try await model.engine.analyze(articleID)
        }
    }

    func extract() async {
        await perform("正在读取公开页面正文…") { _ = try await model.engine.extractFullText(articleID) }
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
