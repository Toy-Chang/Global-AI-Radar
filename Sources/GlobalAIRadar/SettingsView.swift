import SwiftUI
import RadarCore

struct SettingsView: View {
    var body: some View {
        TabView {
            ProvidersSettings().tabItem { Label("模型服务", systemImage: "brain") }
            BudgetSettingsView().tabItem { Label("预算与用量", systemImage: "gauge.with.dots.needle.33percent") }
            ScheduleSettingsView().tabItem { Label("计划任务", systemImage: "clock") }
            SourcesSettings().tabItem { Label("信息源", systemImage: "antenna.radiowaves.left.and.right") }
            AppearanceSettings().tabItem { Label("外观与通知", systemImage: "textformat.size") }
        }
        .frame(width: 820, height: 600)
    }
}

// MARK: - Providers

struct ProvidersSettings: View {
    @EnvironmentObject var model: AppModel
    @ViewState private var selected: String?

    var body: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 0) {
                List(selection: $selected) {
                    ForEach(model.settings.providers) { p in
                        HStack {
                            Image(systemName: p.id == model.settings.activeProviderID ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(p.id == model.settings.activeProviderID ? Color.accentColor : .secondary)
                            VStack(alignment: .leading) {
                                Text(p.name)
                                Text(p.model.isEmpty ? "未设置 Model ID" : p.model).font(.caption).foregroundStyle(.secondary)
                            }
                        }.tag(p.id)
                    }
                }
                HStack {
                    Button { add() } label: { Image(systemName: "plus") }
                    Button { remove() } label: { Image(systemName: "minus") }
                        .disabled(selected == nil || selected == model.settings.activeProviderID)
                        .help("当前使用中的 Provider 不能删除")
                    Spacer()
                }.padding(6).buttonStyle(.borderless)
            }
            .frame(minWidth: 200, maxWidth: 240)
            if let id = selected ?? model.settings.providers.first?.id,
               let idx = model.settings.providers.firstIndex(where: { $0.id == id }) {
                ProviderEditor(provider: $model.settings.providers[idx]).id(id)
            } else {
                Text("选择一个 Provider").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { selected = selected ?? model.settings.activeProviderID }
    }

    func add() {
        let p = ProviderConfig(name: "Custom Provider", apiProtocol: .openAICompatible, baseURL: "https://", model: "")
        model.settings.providers.append(p)
        selected = p.id
    }

    func remove() {
        guard let id = selected, id != model.settings.activeProviderID else { return }
        try? model.secrets.delete(id)
        model.settings.providers.removeAll { $0.id == id }
        selected = model.settings.activeProviderID
    }
}

struct ProviderEditor: View {
    @EnvironmentObject var model: AppModel
    @Binding var provider: ProviderConfig
    @ViewState private var keyInput = ""
    @ViewState private var hasKey = false
    @ViewState private var status: String?
    @ViewState private var models: [String] = []
    @ViewState private var testing = false

    var body: some View {
        Form {
            Section {
                TextField("名称", text: $provider.name)
                Picker("API 协议", selection: $provider.apiProtocol) {
                    ForEach(APIProtocol.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                TextField("Base URL", text: $provider.baseURL)
                Text("请求地址：\(provider.completionURL?.absoluteString ?? "无效")").font(.caption).foregroundStyle(.secondary)
                HStack {
                    TextField("Model ID", text: $provider.model)
                    if !models.isEmpty {
                        Menu("选择") { ForEach(models, id: \.self) { m in Button(m) { provider.model = m } } }.frame(width: 70)
                    }
                }
            }
            Section("API Key（保存在 macOS 钥匙串）") {
                HStack {
                    SecureField(hasKey ? "已保存，输入新值可替换" : "输入 API Key", text: $keyInput)
                    Button("保存") { saveKey() }.disabled(keyInput.trimmingCharacters(in: .whitespaces).isEmpty)
                    if hasKey { Button("删除", role: .destructive) { try? model.secrets.delete(provider.id); refreshKey() } }
                }
                Label(hasKey ? "钥匙串中已有密钥" : "未设置密钥", systemImage: hasKey ? "lock.fill" : "lock.open")
                    .font(.caption).foregroundStyle(hasKey ? .green : .orange)
            }
            Section("参数") {
                Toggle("发送 Temperature", isOn: Binding(get: { provider.temperature != nil }, set: { provider.temperature = $0 ? 0.2 : nil }))
                if let t = provider.temperature {
                    Slider(value: Binding(get: { t }, set: { provider.temperature = ($0 * 10).rounded() / 10 }), in: 0...1.5) {
                        Text("Temperature \(t, specifier: "%.1f")")
                    }
                }
                Stepper("Max Tokens：\(provider.maxTokens)", value: $provider.maxTokens, in: 256...64000, step: 256)
                Stepper("Timeout：\(Int(provider.timeout)) 秒", value: $provider.timeout, in: 10...600, step: 10)
                Toggle("请求 JSON 输出（response_format）", isOn: $provider.jsonMode)
                    .disabled(provider.apiProtocol == .anthropicCompatible)
                TextField("附加请求参数（JSON 对象）", text: $provider.extraBodyJSON, axis: .vertical)
                    .font(.system(.body, design: .monospaced)).lineLimit(1...3)
                HStack {
                    TextField("输入价格 $/1M", value: $provider.priceInputPerM, format: .number)
                    TextField("输出价格 $/1M", value: $provider.priceOutputPerM, format: .number)
                }
                Text("价格仅用于费用估算与预算控制，请按服务商当前价格填写。").font(.caption).foregroundStyle(.secondary)
            }
            Section {
                HStack {
                    Button(provider.id == model.settings.activeProviderID ? "当前使用中" : "设为当前 Provider") {
                        model.settings.activeProviderID = provider.id
                    }.disabled(provider.id == model.settings.activeProviderID)
                    Button("测试连接") { Task { await test() } }.disabled(testing)
                    Button("获取模型列表") { Task { await fetchModels() } }.disabled(testing)
                    if testing { ProgressView().controlSize(.small) }
                }
                if let status { Text(status).font(.caption).textSelection(.enabled) }
                Text("不会自动切换到其他 Provider；失败时任务停止并提示。").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            refreshKey()
            models = model.providerModels[provider.id] ?? []
        }
    }

    func refreshKey() { hasKey = model.secrets.get(provider.id)?.isEmpty == false }

    func saveKey() {
        do {
            try model.secrets.set(provider.id, keyInput.trimmingCharacters(in: .whitespacesAndNewlines))
            keyInput = ""; status = "密钥已保存到钥匙串"
        } catch { status = error.localizedDescription }
        refreshKey()
    }

    func client() throws -> LLMClient {
        LLMClient(config: provider, apiKey: model.secrets.get(provider.id) ?? "", http: URLSessionHTTPClient(timeout: provider.timeout), retryDelays: [])
    }

    func test() async {
        testing = true; defer { testing = false }
        do {
            let r = try await client().testConnection()
            status = "✅ 连接成功：模型 \(r.model) 回复「\(TextUtils.truncate(r.text, 40))」，用量 \(r.inputTokens)+\(r.outputTokens) tokens"
            if r.droppedOptionalParams {
                // This model rejects optional params; stop sending temperature so later calls need no retry.
                provider.temperature = nil
                status! += "。该模型拒绝可选参数，已关闭 Temperature。"
            }
        } catch LLMError.badRequest(let m) {
            status = "❌ 请求被拒绝：\(m)。已去掉 Temperature 等可选参数重试，仍失败。该 Model ID 可能未在你的服务商账户或分组中开通。"
        } catch {
            status = "❌ " + ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    func fetchModels() async {
        testing = true; defer { testing = false }
        do {
            models = try await client().listModels()
            model.providerModels[provider.id] = models
            status = "服务商返回 \(models.count) 个模型，可在 Model ID 旁或主窗口工具栏选择"
        } catch {
            status = "该服务商不支持或拒绝模型列表接口：" + ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }
}

// MARK: - Budget

struct BudgetSettingsView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        let today = model.store.usage(day: PeriodKey.day(Date()))
        let week = model.store.usage(since: Date().addingTimeInterval(-7 * 86400))
        Form {
            Section("预算（0 = 不限；设了上限后，超过即停止调用）") {
                Stepper("每日 Token 上限：\(model.settings.budget.dailyTokenLimit == 0 ? "不限" : "\(model.settings.budget.dailyTokenLimit)")", value: $model.settings.budget.dailyTokenLimit, in: 0...10_000_000, step: 50_000)
                HStack {
                    Text("每日费用上限（美元，0 = 不限）")
                    TextField("", value: $model.settings.budget.dailyCostLimitUSD, format: .number).frame(width: 90)
                }
                Stepper("单任务 Token 上限：\(model.settings.budget.maxTokensPerTask == 0 ? "不限" : "\(model.settings.budget.maxTokensPerTask)")", value: $model.settings.budget.maxTokensPerTask, in: 0...200_000, step: 1000)
            }
            Section("自动 AI 处理") {
                Toggle("采集后自动 AI 分类、评分与摘要", isOn: $model.settings.budget.autoAnalyze)
                Stepper("每次最多自动分析：\(model.settings.budget.autoAnalyzeLimit) 条", value: $model.settings.budget.autoAnalyzeLimit, in: 0...300, step: 10)
                Toggle("用 LLM 撰写简报（关闭则使用本地排序简报）", isOn: $model.settings.budget.llmBriefing)
                Text("全文翻译始终由你手动触发。").font(.caption).foregroundStyle(.secondary)
            }
            Section("用量（本地统计）") {
                LabeledContent("今日", value: usageText(today))
                LabeledContent("近 7 天", value: usageText(week))
                ForEach(model.store.usageByTask(since: Date().addingTimeInterval(-7 * 86400)), id: \.0) { t, u in
                    LabeledContent("· \(t)", value: usageText(u))
                }
                Text("Token 数优先使用服务商返回的 usage；未返回时按字符数估算。费用为估算值。").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    func usageText(_ u: UsageSummary) -> String {
        "\(u.calls) 次 · \(u.totalTokens) tokens · $" + String(format: "%.4f", u.costUSD)
    }
}

// MARK: - Schedule

struct ScheduleSettingsView: View {
    @EnvironmentObject var model: AppModel

    func time(_ h: WritableKeyPath<ScheduleSettings, Int>, _ m: WritableKeyPath<ScheduleSettings, Int>) -> Binding<Date> {
        Binding(get: {
            Calendar.current.date(bySettingHour: model.settings.schedule[keyPath: h], minute: model.settings.schedule[keyPath: m], second: 0, of: Date()) ?? Date()
        }, set: {
            let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
            model.settings.schedule[keyPath: h] = c.hour ?? 0
            model.settings.schedule[keyPath: m] = c.minute ?? 0
        })
    }

    var body: some View {
        Form {
            Section {
                Toggle("暂停所有计划任务", isOn: $model.settings.schedule.paused)
                Toggle("开机自启动（登录项）", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                Text("关闭主窗口后应用继续在菜单栏运行。应用不会阻止 Mac 休眠；休眠或关机错过的任务会在唤醒或启动后补跑一次。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("每日 AI 简报") {
                Toggle("启用", isOn: $model.settings.schedule.dailyEnabled)
                DatePicker("时间", selection: time(\.dailyHour, \.dailyMinute), displayedComponents: .hourAndMinute)
            }
            Section("每周 AI 技术总结") {
                Toggle("启用", isOn: $model.settings.schedule.weeklyEnabled)
                Picker("星期", selection: $model.settings.schedule.weeklyWeekday) {
                    ForEach(1...7, id: \.self) { Text(Calendar(identifier: .gregorian).weekdaySymbols(zh: $0)).tag($0) }
                }
                DatePicker("时间", selection: time(\.weeklyHour, \.weeklyMinute), displayedComponents: .hourAndMinute)
            }
            Section("后台刷新与重试") {
                Picker("刷新间隔", selection: $model.settings.schedule.refreshIntervalMinutes) {
                    Text("关闭").tag(0); Text("1 小时").tag(60); Text("3 小时").tag(180); Text("6 小时").tag(360); Text("12 小时").tag(720)
                }
                Toggle("补跑错过的简报", isOn: $model.settings.schedule.catchUpMissed)
                Stepper("失败最多重试 \(model.settings.schedule.maxRetries) 次", value: $model.settings.schedule.maxRetries, in: 1...10)
                Stepper("重试间隔 \(model.settings.schedule.retryDelayMinutes) 分钟", value: $model.settings.schedule.retryDelayMinutes, in: 1...240, step: 5)
            }
            Section("状态") {
                LabeledContent("上次执行", value: model.lastRunText)
                if let d = model.nextDaily { LabeledContent("下次每日简报", value: d.formatted(date: .abbreviated, time: .shortened)) }
                if let d = model.nextWeekly { LabeledContent("下次每周总结", value: d.formatted(date: .abbreviated, time: .shortened)) }
                ForEach(model.store.recentRuns(limit: 8), id: \.id) { r in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(JobKind(rawValue: r.job)?.displayName ?? r.job) · \(r.periodKey) · \(model.statusLabel(r.status)) · \(r.startedAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption)
                        if let m = r.message { Text(m).font(.caption2).foregroundStyle(.secondary).lineLimit(2) }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

extension Calendar {
    func weekdaySymbols(zh weekday: Int) -> String {
        ["星期日", "星期一", "星期二", "星期三", "星期四", "星期五", "星期六"][(weekday - 1) % 7]
    }
}

// MARK: - Appearance & notifications

struct AppearanceSettings: View {
    @EnvironmentObject var model: AppModel
    @AppStorage("readerFontSize") private var fontSize = 15.0
    @AppStorage("appearance") private var appearance = "system"

    var body: some View {
        Form {
            Section("外观") {
                Picker("主题", selection: $appearance) {
                    Text("跟随系统").tag("system"); Text("浅色").tag("light"); Text("深色").tag("dark")
                }.pickerStyle(.segmented)
                Slider(value: $fontSize, in: 12...22, step: 1) { Text("阅读字号 \(Int(fontSize))") }
                Text("The quick brown fox · 中文示例：Claude Code 支持 MCP 工具调用。").font(.system(size: fontSize))
            }
            Section("通知") {
                Toggle("简报生成后通知", isOn: $model.settings.notifications.briefingNotification)
                Toggle("任务失败时通知", isOn: $model.settings.notifications.failureNotification)
                Toggle("重大 AI 事件通知", isOn: $model.settings.notifications.majorEventAlerts)
                Stepper("重大事件阈值：AI 评分 ≥ \(model.settings.notifications.majorEventMinScore)",
                        value: $model.settings.notifications.majorEventMinScore, in: 60...100, step: 5)
                    .disabled(!model.settings.notifications.majorEventAlerts)
                Button("发送测试通知") { model.notify(title: "Global AI Radar", body: "通知已开启。") }
                if !model.notificationsAvailable {
                    Text("以 .app 方式运行时才可使用系统通知。").font(.caption).foregroundStyle(.orange)
                }
            }
            Section("数据") {
                LabeledContent("本地数据库", value: model.store.path)
                LabeledContent("已存资讯", value: "\(model.store.articleCount()) 条")
                Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: model.store.path)]) }
            }
        }
        .formStyle(.grouped)
    }
}
