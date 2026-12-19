import SwiftUI
import RadarCore

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @ViewState private var columns: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 260)
        } content: {
            Group {
                switch model.section {
                case .today: BriefingView(kind: .daily)
                case .weekly: BriefingView(kind: .weekly)
                case .sources: SourcesView()
                default: ArticleListView()
                }
            }
            .navigationSplitViewColumnWidth(min: 320, ideal: 400, max: 560)
        } detail: {
            if let id = model.selectedID {
                ReaderView(articleID: id, focus: Binding(get: { columns == .detailOnly },
                                                         set: { columns = $0 ? .detailOnly : .all }))
                    .id(id)
            } else {
                ContentUnavailableView("选择一篇资讯", systemImage: "doc.text",
                                       description: Text("左侧选择分类，中间选择文章，在此双语阅读。"))
            }
        }
        .toolbar {
            ToolbarItemGroup {
                if let r = model.running {
                    ProgressView().controlSize(.small)
                    Text(r).font(.caption).foregroundStyle(.secondary)
                }
                ModelMenu()
                Button { Task { await model.refreshNow() } } label: { Label("立即刷新", systemImage: "arrow.clockwise") }
                    .disabled(model.running != nil)
                    .help("采集全部启用的信息源，并在预算内做 AI 分析")
            }
        }
        .onChange(of: model.section) { _, _ in model.reloadArticles() }
    }
}

struct SidebarView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List(selection: Binding(get: { model.section }, set: { if let s = $0 { model.section = s } })) {
            Section("简报") {
                row(.today); row(.weekly)
            }
            Section("资讯") {
                row(.feed); row(.engineering); row(.models); row(.opensource); row(.research); row(.industry)
            }
            Section("我的") {
                row(.bookmarks); row(.sources)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) { StatusFooter() }
    }

    func row(_ s: NavSection) -> some View {
        Label(s.title, systemImage: s.icon).tag(s)
    }
}

/// One-click provider + model switch in the main toolbar.
struct ModelMenu: View {
    @EnvironmentObject var model: AppModel
    @ViewState private var refreshing = false

    var body: some View {
        Menu {
            ForEach(model.settings.providers) { p in
                Section(p.name) {
                    let choices = model.modelChoices(p)
                    if choices.isEmpty { Text("未设置 Model ID") }
                    ForEach(choices, id: \.self) { m in
                        Button { model.selectModel(provider: p.id, model: m) } label: {
                            if p.id == model.settings.activeProviderID && p.model == m {
                                Label(m, systemImage: "checkmark")
                            } else { Text(m) }
                        }
                    }
                }
            }
            Divider()
            Button(refreshing ? "正在获取模型列表…" : "刷新模型列表") {
                Task { refreshing = true; await model.refreshAllModels(); refreshing = false }
            }.disabled(refreshing)
            SettingsLink { Text("管理模型服务…") }
        } label: {
            Label(model.settings.activeProvider.map { "\($0.name) · \($0.model.isEmpty ? "未设置" : $0.model)" } ?? "选择模型",
                  systemImage: "brain")
                .labelStyle(.titleAndIcon)
        }
        .help("切换当前使用的 Provider 和模型")
    }
}

struct StatusFooter: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Divider()
            HStack(spacing: 6) {
                Circle().fill(model.settings.schedule.paused ? Color.orange : Color.green).frame(width: 7, height: 7)
                Text(model.settings.schedule.paused ? "计划任务已暂停" : "计划任务运行中").font(.caption)
                Spacer()
                Button(model.settings.schedule.paused ? "恢复" : "暂停") { model.setPaused(!model.settings.schedule.paused) }
                    .buttonStyle(.link).font(.caption)
            }
            Text("上次：\(model.lastRunText)").font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            if let d = model.nextDaily {
                Text("下次简报：\(d.formatted(date: .abbreviated, time: .shortened))").font(.caption2).foregroundStyle(.secondary)
            }
            let pending = model.store.pendingCount()
            if pending > 0 {
                Button("待 AI 分析 \(pending) 条 · 立即分析") { Task { await model.analyzePending() } }
                    .buttonStyle(.link).font(.caption2).disabled(model.running != nil)
            }
            if !model.lastMessage.isEmpty {
                Text(model.lastMessage).font(.caption2).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled)
            }
        }
        .padding(.horizontal, 12).padding(.bottom, 10)
        .id(model.dataVersion)
    }
}

// MARK: - Shared bits

struct ScoreBadge: View {
    let score: Double
    let ai: Bool
    var color: Color { score >= 85 ? .red : score >= 65 ? .orange : score >= 45 ? .blue : .gray }
    var body: some View {
        Text("\(Int(score))")
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .frame(minWidth: 26)
            .padding(.vertical, 2)
            .background(color.opacity(ai ? 0.18 : 0.08), in: RoundedRectangle(cornerRadius: 5))
            .foregroundStyle(color)
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(color.opacity(ai ? 0 : 0.4), style: StrokeStyle(lineWidth: 1, dash: [2])))
            .help(ai ? "AI 评分" : "本地预评分（尚未 AI 分析）")
    }
}

func relativeDate(_ d: Date) -> String {
    let f = RelativeDateTimeFormatter()
    f.locale = Locale(identifier: "zh_CN")
    f.unitsStyle = .short
    return f.localizedString(for: d, relativeTo: Date())
}

/// The macOS 27 SDK declares `@State` as a macro whose compiler plugin ships only with full Xcode.
/// This alias names the same `State` property wrapper, so the app builds with Command Line Tools alone.
typealias ViewState<Value> = SwiftUI.State<Value>
