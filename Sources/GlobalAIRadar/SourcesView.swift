import SwiftUI
import RadarCore

/// Source status list (main window) — read-mostly, with quick enable/disable and single-source fetch.
struct SourcesView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        List {
            ForEach(SourceGroup.allCases, id: \.self) { g in
                let items = model.sources.filter { $0.group == g }
                if !items.isEmpty {
                    Section(g.displayName) {
                        ForEach(items) { s in SourceRow(source: s) }
                    }
                }
            }
        }
        .navigationTitle("信息源")
        .navigationSubtitle("\(model.sources.filter(\.enabled).count) / \(model.sources.count) 个已启用")
        .toolbar {
            SettingsLink { Label("管理信息源", systemImage: "slider.horizontal.3") }
        }
    }
}

struct SourceRow: View {
    @EnvironmentObject var model: AppModel
    let source: SourceConfig
    var body: some View {
        HStack(alignment: .top) {
            Toggle("", isOn: Binding(get: { source.enabled }, set: { var s = source; s.enabled = $0; model.save(source: s) }))
                .labelsHidden().toggleStyle(.switch).controlSize(.mini)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(source.name).fontWeight(.medium)
                    Text(source.kind.displayName).font(.caption2).foregroundStyle(.secondary)
                }
                HStack(spacing: 4) {
                    Circle().fill(color).frame(width: 6, height: 6)
                    Text(statusText).font(.caption).foregroundStyle(.secondary)
                }
                if let e = source.lastError, source.lastStatus == "error" {
                    Text(e).font(.caption2).foregroundStyle(.red).lineLimit(2).textSelection(.enabled)
                }
                if !source.note.isEmpty { Text(source.note).font(.caption2).foregroundStyle(.tertiary).lineLimit(2) }
            }
            Spacer()
            Button { Task { await model.collect(sourceID: source.id) } } label: { Image(systemName: "arrow.down.circle") }
                .buttonStyle(.borderless).help("立即采集此源").disabled(model.running != nil)
        }
    }
    var color: Color { source.lastStatus == "ok" ? .green : source.lastStatus == "error" ? .red : .gray }
    var statusText: String {
        guard let t = source.lastFetchAt else { return "尚未采集" }
        let base = source.lastStatus == "ok" ? "正常 · 上次 \(source.lastItemCount) 条" : "失败 · 连续 \(source.consecutiveFailures) 次"
        return base + " · " + relativeDate(t)
    }
}

/// Full CRUD for sources (Settings tab).
struct SourcesSettings: View {
    @EnvironmentObject var model: AppModel
    @ViewState private var selection: String?
    @ViewState private var editing: SourceConfig?
    @ViewState private var confirmDelete = false

    var body: some View {
        VStack(spacing: 0) {
            Table(model.sources, selection: $selection) {
                TableColumn("启用") { s in
                    Toggle("", isOn: Binding(get: { s.enabled }, set: { var c = s; c.enabled = $0; model.save(source: c) })).labelsHidden()
                }.width(40)
                TableColumn("名称", value: \.name)
                TableColumn("分组") { Text($0.group.displayName) }.width(110)
                TableColumn("方式") { Text($0.kind.displayName) }.width(120)
                TableColumn("状态") { s in
                    Text(s.lastStatus == "ok" ? "正常" : s.lastStatus == "error" ? "失败" : "—")
                        .foregroundStyle(s.lastStatus == "error" ? .red : .primary)
                        .help(s.lastError ?? s.note)
                }.width(50)
            }
            HStack {
                Button { editing = SourceConfig(id: "custom-\(UUID().uuidString.prefix(8).lowercased())", name: "", kind: .feed, url: "https://", group: .official) } label: { Image(systemName: "plus") }
                Button { confirmDelete = true } label: { Image(systemName: "minus") }.disabled(selection == nil)
                Button("编辑…") { editing = model.sources.first { $0.id == selection } }.disabled(selection == nil)
                Spacer()
                Text("内置源在首次启动时写入，之后可自由修改或删除。").font(.caption).foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless).padding(8)
        }
        .sheet(item: $editing) { s in SourceEditor(source: s) { model.save(source: $0); editing = nil } cancel: { editing = nil } }
        .confirmationDialog("删除该信息源？已采集的资讯会保留。", isPresented: $confirmDelete) {
            Button("删除", role: .destructive) { if let id = selection { model.delete(source: id); selection = nil } }
        }
    }
}

struct SourceEditor: View {
    @ViewState var source: SourceConfig
    var save: (SourceConfig) -> Void
    var cancel: () -> Void
    @ViewState private var optionsText = ""

    var body: some View {
        VStack(alignment: .leading) {
            Form {
                TextField("名称", text: $source.name)
                TextField("URL", text: $source.url)
                Picker("采集方式", selection: $source.kind) { ForEach(SourceKind.allCases, id: \.self) { Text($0.displayName).tag($0) } }
                Picker("分组", selection: $source.group) { ForEach(SourceGroup.allCases, id: \.self) { Text($0.displayName).tag($0) } }
                Stepper("优先级加权：\(source.priority)", value: $source.priority, in: -1...2)
                Toggle("启用", isOn: $source.enabled)
                VStack(alignment: .leading) {
                    Text("选项（每行 key=value）").font(.caption)
                    TextEditor(text: $optionsText).font(.system(.caption, design: .monospaced)).frame(height: 90)
                    Text("常用：maxItems、maxAgeDays、keywords（逗号分隔）、pathPrefix / exclude（Sitemap）、linkPattern（网页链接）、minPoints（HN）、queries（GitHub，| 分隔）").font(.caption2).foregroundStyle(.secondary)
                }
                TextField("备注", text: $source.note)
            }
            HStack {
                Spacer()
                Button("取消", action: cancel)
                Button("保存") {
                    var s = source
                    s.options = Dictionary(optionsText.split(separator: "\n").compactMap { line -> (String, String)? in
                        let p = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                        return p.count == 2 && !p[0].isEmpty ? (p[0], p[1]) : nil
                    }, uniquingKeysWith: { _, b in b })
                    save(s)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(source.name.isEmpty || URL(string: source.url)?.host == nil)
            }
        }
        .padding()
        .frame(width: 560)
        .onAppear { optionsText = source.options.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "\n") }
    }
}
