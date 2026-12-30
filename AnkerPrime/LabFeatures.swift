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
    @AppStorage("lab_glow") private var glow = true
    @AppStorage("glow_breathing") private var breathing = true
    @AppStorage("glow_range_pct") private var glowRange = 0.25
    @AppStorage("glow_bright") private var glowBright = 0.75
    @AppStorage("glow_concentration") private var glowConcentration = 0.9
    @State private var records: [ChargeRecord] = LabStore.records

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 14) {
                    row("充电特效", "插线时首页充电头发光", $glow)
                    if glow {
                        Divider()
                        row("呼吸动效", "光效呼吸变化，可调颜色深浅", $breathing)
                        Divider()
                        row("不呼吸动效", "光效静止，像背景一样", Binding(
                            get: { !breathing },
                            set: { breathing = !$0 }))
                        if breathing {
                            HStack { Text("发光范围"); LiquidSlider(value: $glowRange, range: 0...1, step: 0.01); Text("\(Int(glowRange * 100))%").monospacedDigit() }
                            HStack { Text("发光亮度"); LiquidSlider(value: $glowBright, range: 0...1, step: 0.01); Text("\(Int(glowBright * 100))%").monospacedDigit() }
                            HStack { Text("颜色浓度"); LiquidSlider(value: $glowConcentration, range: 0...1, step: 0.01); Text("\(Int(glowConcentration * 100))%").monospacedDigit() }
                        }
                    }
                }.officialCard()
            }.padding(16)
            .animation(.easeInOut(duration: 0.25), value: glow)
            .animation(.easeInOut(duration: 0.25), value: breathing)
        }
        .pageBackground()
        .navigationTitle("动画")
        .toolbar { ToolbarItem(placement: .topBarTrailing) { AppearanceToggle() } }
        .onAppear {
            records = LabStore.records
            glowRange = (glowRange * 100).rounded() / 100
            glowBright = (glowBright * 100).rounded() / 100
            glowConcentration = (glowConcentration * 100).rounded() / 100
        }
        .onChange(of: fullNotify) { _, on in if on { LabStore.requestNotify() } }
    }

    func row(_ title: String, _ sub: String, _ isOn: Binding<Bool>) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(sub).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("", isOn: isOn).labelsHidden().tint(Theme.cyan).glassEffect(.clear.interactive(), in: Capsule())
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

struct ChargeRecordListView: View {
    @ObservedObject var ble: BLEManager
    @State private var records: [ChargeRecord] = LabStore.records
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if records.isEmpty {
                    Text(ble.totalWatts > 0.5 ? "正在充电 \(String(format: "%.1f", ble.totalWatts))W，拔线后生成记录" : "暂无记录，插线充电后自动记").foregroundStyle(.secondary)
                }
                ForEach(records.reversed()) { r in
                    HStack {
                        Text(r.start, style: .time)
                        Spacer()
                        Text("\(Int(r.end.timeIntervalSince(r.start) / 60)) 分钟 · 峰值 \(String(format: "%.0f", r.peak))W · \(String(format: "%.2f", r.energyWh))Wh")
                            .foregroundStyle(.secondary)
                    }.font(.subheadline)
                    Divider()
                }
                if !records.isEmpty {
                    Button("清除全部记录", role: .destructive) { UserDefaults.standard.removeObject(forKey: "charge_records"); records = [] }
                        .frame(maxWidth: .infinity)
                }
            }.padding(16)
        }
        .pageBackground()
        .navigationTitle("充电记录")
        .toolbar { ToolbarItem(placement: .topBarTrailing) { AppearanceToggle() } }
        .toolbar { Button("清除", role: .destructive) { UserDefaults.standard.removeObject(forKey: "charge_records"); records = [] } }
        .onAppear { records = LabStore.records }
    }
}
