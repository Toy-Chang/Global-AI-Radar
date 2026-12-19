import SwiftUI
import AppKit
import RadarCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    // Keep running in the menu bar after the main window closes, so scheduled jobs continue.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
struct GlobalAIRadarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel()
    @AppStorage("appearance") private var appearance = "system"

    var scheme: ColorScheme? { appearance == "light" ? .light : appearance == "dark" ? .dark : nil }

    var body: some Scene {
        Window("Global AI Radar", id: "main") {
            ContentView()
                .environmentObject(model)
                .preferredColorScheme(scheme)
                .frame(minWidth: 1000, minHeight: 620)
                .onAppear { model.start() }
        }
        .defaultSize(width: 1440, height: 900)
        .commands {
            CommandGroup(after: .newItem) {
                Button("立即刷新") { Task { await model.refreshNow() } }.keyboardShortcut("r")
            }
        }

        Settings {
            SettingsView()
                .environmentObject(model)
                .preferredColorScheme(scheme)
        }

        MenuBarExtra {
            MenuBarContent().environmentObject(model)
        } label: {
            Image(systemName: model.running != nil ? "dot.radiowaves.left.and.right" : "globe.asia.australia")
        }
    }
}

struct MenuBarContent: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let r = model.running { Text(r) } else { Text(model.settings.schedule.paused ? "计划任务：已暂停" : "计划任务：运行中") }
        Text("上次：\(model.lastRunText)")
        if let d = model.nextDaily { Text("下次简报：\(d.formatted(date: .abbreviated, time: .shortened))") }
        Divider()
        Button("打开 Global AI Radar") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("立即刷新") { Task { await model.refreshNow() } }.disabled(model.running != nil)
        Button("生成今日简报") { Task { await model.generateBriefing(.daily) } }.disabled(model.running != nil)
        Button(model.settings.schedule.paused ? "恢复计划任务" : "暂停计划任务") { model.setPaused(!model.settings.schedule.paused) }
        Divider()
        SettingsLink { Text("设置…") }
        Button("退出") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}
