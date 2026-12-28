import SwiftUI

struct ContentView: View {
    @StateObject var ble = BLEManager()
    @State private var customWatts: [Double] = [65, 65, 30]
    @State private var showLog = false

    var body: some View {
        NavigationStack {
            List {
                Section("连接") {
                    Text(ble.status)
                    if !ble.connected {
                        Button("扫描设备") { ble.scan() }
                        ForEach(ble.devices, id: \.identifier) { d in
                            Button(d.name ?? d.identifier.uuidString) { ble.connect(d) }
                        }
                    } else {
                        Button("断开", role: .destructive) { ble.disconnect() }
                    }
                    TextField("Anker user_id（40位十六进制，登录后获取）", text: $ble.userId)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .onChange(of: ble.userId) { UserDefaults.standard.set(ble.userId, forKey: "user_id") }
                }
                Section("实时功率") {
                    Text("总功率 \(ble.totalWatts, specifier: "%.1f") W")
                    if let m = ble.modeAA { Text("当前模式 AA=\(m)") }
                    ForEach(ble.ports) { p in
                        HStack {
                            Text("C\(p.id)")
                            Spacer()
                            Text("\(p.watts, specifier: "%.1f")W · \(p.cableText)")
                            Toggle("", isOn: Binding(get: { p.enabled },
                                set: { ble.setPort(p.id - 1, on: $0) })).labelsHidden()
                        }
                    }
                }
                Section("充电模式") {
                    HStack {
                        Button("智能") { ble.setMode(0) }
                        Button("标准") { ble.setMode(1) }
                        Button("双电脑") { ble.setFixedAllocation(0) }
                        Button("C1优先") { ble.setFixedAllocation(1) }
                    }.buttonStyle(.bordered)
                    ForEach(0..<3, id: \.self) { i in
                        HStack { Text("C\(i+1) 上限 \(Int(customWatts[i]))W")
                            Slider(value: $customWatts[i], in: 0...140, step: 1) }
                    }
                    Text("合计 \(Int(customWatts.reduce(0,+)))W / 160W")
                    Button("应用自定义模式") {
                        ble.applyCustomSplit(profile: 1, autoExit: false, watts: customWatts.map { Int($0) })
                    }
                }
                Section("屏幕") {
                    HStack { Text("亮度 \(Int(ble.brightness))%")
                        Slider(value: $ble.brightness, in: 25...100, step: 1) { _ in
                            ble.setBrightness(Int(ble.brightness)) } }
                    Picker("自动锁屏", selection: .constant(1)) {
                        Text("30秒").tag(0); Text("1分钟").tag(1); Text("5分钟").tag(2)
                        Text("30分钟").tag(3); Text("12小时").tag(4)
                    }.onChange(of: 1) { }
                    HStack {
                        Button("方向↑") { ble.setDirection(0) }
                        Button("方向←") { ble.setDirection(1) }
                        Button("方向↓") { ble.setDirection(2) }
                        Button("方向→") { ble.setDirection(3) }
                    }.buttonStyle(.bordered)
                    Button("自动旋转开") { ble.setGyro(true) }
                    Button("自动旋转关") { ble.setGyro(false) }
                }
                Section("定时关断") {
                    ForEach(0..<3, id: \.self) { i in
                        HStack { Text("C\(i+1)")
                            Button("30分") { ble.setCountdown(i, seconds: 1800) }
                            Button("1小时") { ble.setCountdown(i, seconds: 3600) }
                            Button("取消") { ble.setCountdown(i, seconds: 0) }
                        }.buttonStyle(.bordered)
                    }
                }
                Section {
                    Button(showLog ? "隐藏日志" : "显示协议日志") { showLog.toggle() }
                    if showLog { ForEach(Array(ble.log.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.caption2.monospaced()) } }
                }
            }
            .navigationTitle("HyperAnker")
        }
    }
}
