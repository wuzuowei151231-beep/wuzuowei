import SwiftUI
import UserNotifications
import AppIntents

struct ChargeRecord: Codable, Identifiable {
    var id = UUID()
    var start: Date
    var end: Date
    var peak: Double
    var energyWh: Double
}

enum LabStore {
    static var records: [ChargeRecord] {
        get {
            guard let d = UserDefaults.standard.data(forKey: "charge_records"),
                  let r = try? JSONDecoder().decode([ChargeRecord].self, from: d) else { return [] }
            return r
        }
        set {
            if let d = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(d, forKey: "charge_records")
            }
        }
    }
    static func notifyFull() {
        let c = UNMutableNotificationContent()
        c.title = "Anker Prime"
        c.body = "充电功率已降下来，可能充满了"
        c.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
    static func requestNotify() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }
}

struct LabFeaturesView: View {
    @ObservedObject var ble: BLEManager
    @AppStorage("lab_record") private var record = false
    @AppStorage("lab_full_notify") private var fullNotify = false
    @AppStorage("lab_widget") private var widget = false
    @AppStorage("lab_shortcut") private var shortcut = false
    @AppStorage("lab_glow") private var glow = false
    @State private var records: [ChargeRecord] = LabStore.records

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 14) {
                    row("充电记录", "插拔时长、峰值、估算电量", $record)
                    Divider()
                    row("充满提醒", "功率降到 5W 以下推送通知", $fullNotify)
                    Divider()
                    row("桌面小组件", "显示当前功率（需添加小组件）", $widget)
                    Divider()
                    row("快捷指令", "语音切换充电模式", $shortcut)
                    Divider()
                    row("充电动画", "插线时首页充电头发光呼吸", $glow)
                }.officialCard()
                if record {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("充电记录").font(.headline)
                        if records.isEmpty {
                            Text("暂无记录，插线充电后自动记").foregroundStyle(.secondary)
                        }
                        ForEach(records.reversed()) { r in
                            HStack {
                                Text(r.start, style: .time)
                                Spacer()
                                Text("\(Int(r.end.timeIntervalSince(r.start) / 60)) 分钟 · 峰值 \(String(format: "%.0f", r.peak))W · \(String(format: "%.2f", r.energyWh))Wh")
                                    .foregroundStyle(.secondary)
                            }.font(.subheadline)
                        }
                    }.officialCard()
                }
            }.padding(16)
        }
        .pageBackground()
        .navigationTitle("实验功能")
        .onAppear { records = LabStore.records }
        .onChange(of: fullNotify) { _, on in if on { LabStore.requestNotify() } }
    }

    func row(_ title: String, _ sub: String, _ isOn: Binding<Bool>) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(sub).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("", isOn: isOn).labelsHidden().tint(Theme.cyan)
        }
    }
}

struct SetModeIntent: AppIntent {
    static var title: LocalizedStringResource = "切换充电模式"
    @Parameter(title: "模式", default: "AI") var mode: String
    func perform() async throws -> some IntentResult {
        UserDefaults.standard.set(mode, forKey: "shortcut_mode_request")
        return .result()
    }
}

struct AnkerShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SetModeIntent(), phrases: ["用 \(.applicationName) 切换充电模式"],
                    shortTitle: "切换充电模式", systemImageName: "bolt.fill")
    }
}
