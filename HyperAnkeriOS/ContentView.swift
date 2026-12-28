import SwiftUI
import UIKit
import PhotosUI
import Charts


// 液态玻璃：iOS 26+ 用系统 glassEffect，低版本回退毛玻璃胶囊。
extension View {
    @ViewBuilder
    func liquidGlass() -> some View {
        if #available(iOS 26.0, *) {
            self
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .glassEffect(.regular.interactive(), in: Capsule())
        } else {
            self
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.25), lineWidth: 0.5))
        }
    }
}

// 界面结构/文案按原版 HyperAnker 复刻：底部页签 设备 / 模式 / 设置，
// 登录在 设置 → 账号与连接（Lyf.a），模式页文案来自 Lyf.p，设备页来自 Lyf.f/g/w。
struct ContentView: View {
    @StateObject var ble = BLEManager()
    @StateObject var account = AnkerAccount()
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            DeviceView(ble: ble, account: account, tab: $tab)
                .tabItem { Label("设备", systemImage: "bolt.fill") }.tag(0)
            ModeView(ble: ble)
                .tabItem { Label("模式", systemImage: "slider.horizontal.3") }.tag(1)
            SettingsView(ble: ble, account: account)
                .tabItem { Label("设置", systemImage: "gearshape.fill") }.tag(2)
        }
    }
}

// MARK: - 设备
struct DeviceView: View {
    @ObservedObject var ble: BLEManager
    @ObservedObject var account: AnkerAccount
    @Binding var tab: Int

    var identityText: String {
        if ble.authenticated { return "身份已认证 · 已解锁长连接" }
        if account.loggedIn { return "已登录 · 未认证" }
        return "未登录（匿名只读）· 未认证时充电器约 60s 断开"
    }


    struct ChartPoint: Identifiable {
        let id = UUID()
        let date: Date
        let watts: Double
        let series: String
    }
    var chartPoints: [ChartPoint] {
        ble.powerHistory.flatMap { s in
            [ChartPoint(date: s.date, watts: s.total, series: "总功率")]
                + s.ports.enumerated().map { ChartPoint(date: s.date, watts: $0.element, series: "C\($0.offset + 1)") }
        }
    }
    var chartMaxWatts: Double {
        max(20, (ble.powerHistory.map(\.total).max() ?? 0) * 1.2)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("连接状态：\(ble.status)")
                    Text(identityText).font(.subheadline).foregroundStyle(.secondary)
                    if !account.loggedIn {
                        Button("登录 Anker 账号") { tab = 2 }
                    }
                    if !ble.connected {
                        if ble.scanning {
                            Button("停止扫描") { ble.stopScan() }
                        } else {
                            Button("扫描设备") { ble.scan() }
                        }
                        Button("连接上次设备") { ble.connectLast() }
                        ForEach(ble.devices, id: \.identifier) { d in
                            Button(d.name ?? "A2687") { ble.connect(d) }
                        }
                    } else {
                        Button("刷新实时") { ble.refresh() }
                        Button("断开", role: .destructive) { ble.disconnect() }
                    }
                }
                Section("总输出功率") {
                    Text("\(ble.totalWatts, specifier: "%.1f") W")
                        .font(.largeTitle.bold())
                    if let m = ble.modeAA { Text("当前设备模式：\(ModeView.modeName(aa: m, selected: ble.selectedMode))").foregroundStyle(.secondary) }
                }
                Section("端口") {
                    HStack(spacing: 12) {
                        ForEach(ble.ports) { p in
                            NavigationLink {
                                PortDetailView(ble: ble, portId: p.id)
                            } label: {
                                VStack(spacing: 6) {
                                    Text("C\(p.id)").font(.headline)
                                    Text("\(p.watts, specifier: "%.1f")W")
                                        .font(.title3.bold())
                                    Text(p.enabled ? "已开启" : "已关闭")
                                        .font(.caption)
                                        .foregroundStyle(p.enabled ? .green : .secondary)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .liquidGlass()
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                }
                Section("实时功率曲线") {
                    if ble.powerHistory.count < 2 {
                        Text("连接后开始采样，曲线马上出现")
                            .foregroundStyle(.secondary)
                    } else {
                        Chart(chartPoints) { point in
                            LineMark(x: .value("时间", point.date),
                                     y: .value("功率", point.watts),
                                     series: .value("系列", point.series))
                                .foregroundStyle(by: .value("系列", point.series))
                                .interpolationMethod(.catmullRom)
                        }
                        .chartYScale(domain: 0...chartMaxWatts)
                        .chartYAxisLabel("W")
                        .chartLegend(position: .bottom)
                        .frame(height: 180)
                    }
                }
            }
            .navigationTitle("HyperAnker")
        }
    }
}

struct PortDetailView: View {
    @ObservedObject var ble: BLEManager
    let portId: Int
    var port: PortState { ble.ports[portId - 1] }

    var body: some View {
        List {
            Section("充电信息") {
                LabeledContent("实时功率", value: "\(String(format: "%.1f", port.watts)) W")
                LabeledContent("电压 / 电流",
                               value: "\(String(format: "%.1f", port.volts))V / \(String(format: "%.2f", port.amps))A")
                LabeledContent("充电协议", value: port.chargeText)
                LabeledContent("线缆信息", value: port.cableText)
                LabeledContent("输出状态", value: port.enabled ? "已开启" : "已关闭")
            }
            Section("端口开关") {
                Toggle("C\(portId) 输出", isOn: Binding(
                    get: { port.enabled },
                    set: { ble.setPort(portId - 1, on: $0) }))
                    .liquidGlass()
            }
            Section("定时关闭") {
                Button("关闭定时") { ble.setCountdown(portId - 1, seconds: 0) }
                Button("1 小时") { ble.setCountdown(portId - 1, seconds: 3600) }
                Button("2 小时") { ble.setCountdown(portId - 1, seconds: 7200) }
                Button("3 小时") { ble.setCountdown(portId - 1, seconds: 10800) }
            }
        }
        .navigationTitle("C\(portId) 端口详情")
    }
}

// MARK: - 模式
struct ModeView: View {
    @ObservedObject var ble: BLEManager
    @State private var customWatts: [Double] = [65, 65, 30]

    var body: some View {
        NavigationStack {
            List {
                Section("充电模式") {
                    Text("选择设备的功率分配策略").foregroundStyle(.secondary)
                    if !ble.connected {
                        Text("未连接充电器，连接后才能切换模式").foregroundStyle(.orange)
                    }
                    if let m = ble.modeAA {
                        Text("当前设备模式：\(Self.modeName(aa: m, selected: ble.selectedMode))")
                    }
                    modeRow(selection: 0, title: "智能", desc: "按设备需求动态分配，优先保证笔记本功率")
                    modeRow(selection: 1, title: "双电脑", desc: "C1/C2 各保留高功率档，C3 降为辅助输出")
                    modeRow(selection: 2, title: "C1 优先", desc: "优先满足 C1，余量再分配给 C2/C3")
                    if ble.modePending {
                        HStack { ProgressView(); Text(ble.modeStatus).foregroundStyle(.secondary) }
                    } else if !ble.modeStatus.isEmpty {
                        Text(ble.modeStatus).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Section("自定义功率分配") {
                    Text("手动指定每口功率上限（需设备支持自定义分配）").foregroundStyle(.secondary)
                    ForEach(0..<3, id: \.self) { i in
                        VStack(alignment: .leading) {
                            HStack {
                                Text("C\(i + 1) 上限 \(Int(customWatts[i]))W")
                                if ble.selectedMode == 3 {
                                    Spacer()
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                }
                            }
                            Slider(value: $customWatts[i], in: 0...140, step: 1) { editing in
                                if !editing, customWatts[i] > 0, customWatts[i] < 15 {
                                    customWatts[i] = 15 // 每口只能 0W 或 15–140W
                                }
                            }
                            .liquidGlass()
                            Text("0W（关闭）或 15W–140W · 每次微调 1W")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Text("三口合计：\(Int(customWatts.reduce(0, +)))W / 160W")
                        .foregroundStyle(customWatts.reduce(0, +) > 160 ? .red : .primary)
                    Button(ble.modePending && ble.selectedMode == 3 ? "正在应用…" : "应用自定义模式") {
                        ble.applyCustomSplit(profile: 1, autoExit: false,
                                             watts: customWatts.map { Int($0) })
                    }
                    .disabled(!ble.connected || ble.modePending || customWatts.reduce(0, +) > 160)
                }
            }
            .navigationTitle("模式")
        }
    }

    static func modeName(aa: Int, selected: Int?) -> String {
        switch aa {
        case 0: return "智能"
        case 1: return selected == 1 ? "双电脑" : (selected == 2 ? "C1 优先" : "标准")
        case 2, 4: return "自定义"
        default: return "未知"
        }
    }
    func modeRow(selection: Int, title: String, desc: String) -> some View {
        Button { ble.selectMode(selection) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary)
                    Text(desc).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if ble.selectedMode == selection {
                    if ble.modePending {
                        ProgressView()
                    } else {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .disabled(!ble.connected || ble.modePending)
    }
}

// MARK: - 设置
struct SettingsView: View {
    @ObservedObject var ble: BLEManager
    @ObservedObject var account: AnkerAccount
    @State private var showLog = false
    @State private var screenOffLevel = 1
    @State private var gyro = false
    @State private var protocolPort = 0
    @State private var photoItem: PhotosPickerItem? = nil
    @State private var screensaverImage: UIImage? = nil

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("设备设置").font(.headline)
                    Text("屏幕 · 功率 · 协议 · 屏保 · 账号与连接")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Section("屏幕") {
                    VStack(alignment: .leading) {
                        Text("屏幕亮度 \(Int(ble.brightness))%")
                        Slider(value: $ble.brightness, in: 25...100, step: 1) { editing in
                            if !editing { ble.setBrightness(Int(ble.brightness)) }
                        }
                        .liquidGlass()
                        Text("可调范围 25%–100% · 每次微调 1%")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Picker("自动锁屏", selection: $screenOffLevel) {
                        Text("30 秒").tag(0); Text("1 分钟").tag(1); Text("5 分钟").tag(2)
                        Text("30 分钟").tag(3); Text("12 小时").tag(4)
                    }
                    .onChange(of: screenOffLevel) { _, v in ble.setScreenOff(v) }
                    HStack {
                        Text("屏幕方向")
                        Spacer()
                        Button("上") { ble.setDirection(0) }
                        Button("左") { ble.setDirection(1) }
                        Button("下") { ble.setDirection(2) }
                        Button("右") { ble.setDirection(3) }
                    }.buttonStyle(.bordered)
                    Toggle("自动旋转", isOn: $gyro)
                        .liquidGlass()
                        .onChange(of: gyro) { _, v in ble.setGyro(v) }
                }
                Section("协议管理") {
                    Picker("端口", selection: $protocolPort) {
                        Text("C1").tag(0); Text("C2").tag(1); Text("C3").tag(2)
                    }.pickerStyle(.segmented)
                    ForEach(Array(BLEManager.protocolNames.enumerated()), id: \.offset) { bit, name in
                        Toggle(name, isOn: Binding(
                            get: { ble.draftProtocolMasks[protocolPort] & (1 << bit) != 0 },
                            set: { ble.toggleProtocol(port: protocolPort, bit: bit, on: $0) }))
                            .liquidGlass()
                    }
                    Button("保存当前端口") { ble.saveProtocol(port: protocolPort) }
                    Button("保存并设置到所有端口") { ble.saveProtocolToAllPorts(port: protocolPort) }
                    if !ble.protocolStatus.isEmpty {
                        Text(ble.protocolStatus).font(.caption).foregroundStyle(.secondary)
                    }
                    Text("开关先改草稿，点保存才下发。修改协议设置时充电可能短暂中断；能否快充取决于接入设备和当前功率。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("屏保") {
                    Toggle("屏保显示", isOn: Binding(
                        get: { ble.screensaverEnabled },
                        set: { ble.setScreensaverEnabled($0) }))
                        .liquidGlass()
                    PhotosPicker(selection: $photoItem, matching: .images) {
                        Text(screensaverImage == nil ? "选择图片" : "重新选择图片")
                    }
                    if let img = screensaverImage {
                        Image(uiImage: img).resizable().scaledToFit().frame(height: 120)
                    }
                    Button("上传屏保到充电器") {
                        guard let img = screensaverImage else {
                            ble.screensaverStatus = "先选择一张图片，再上传"; return
                        }
                        guard ble.connected else {
                            ble.screensaverStatus = "未连接充电器，先在设备页连接成功再上传"; return
                        }
                        if let jpeg = Self.screensaverJPEG(img) { ble.uploadScreensaver(jpeg: jpeg) }
                        else { ble.screensaverStatus = "图片处理失败，换一张试试" }
                    }
                    if screensaverImage == nil {
                        Text("先选图，上传按钮才会真正发送").font(.caption).foregroundStyle(.secondary)
                    } else if !ble.connected {
                        Text("已选图，连接充电器后点上传").font(.caption).foregroundStyle(.secondary)
                    }
                    if !ble.screensaverStatus.isEmpty {
                        Text(ble.screensaverStatus).font(.caption).foregroundStyle(.secondary)
                    }
                    Text("图片会裁成 240×240 上传并写入充电器，无法通过蓝牙删除。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("账号与连接") {
                    NavigationLink {
                        LoginView(ble: ble, account: account)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("账号与连接")
                            Text(account.loggedIn ? "已登录" : "未登录")
                                .font(.caption).foregroundStyle(.secondary)
                            Text("Anker 账号与 BLE 链路")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Section {
                    Button(showLog ? "隐藏日志" : "显示协议日志") { showLog.toggle() }
                    if showLog {
                        HStack {
                            Button("复制全部日志") {
                                UIPasteboard.general.string = ble.log.reversed().joined(separator: "\n")
                            }
                            Spacer()
                            Button("清空") { ble.log.removeAll() }
                        }
                        ForEach(Array(ble.log.enumerated()), id: \.offset) { _, line in
                            Text(line).font(.caption2.monospaced()).textSelection(.enabled)
                        }
                    }
                }
            }
            .navigationTitle("设置")
            .onChange(of: photoItem) { _, item in
                Task {
                    if let data = try? await item?.loadTransferable(type: Data.self),
                       let img = UIImage(data: data) { screensaverImage = img }
                }
            }
        }
    }
    static func screensaverJPEG(_ img: UIImage) -> Data? {
        let size = CGSize(width: 240, height: 240)
        let renderer = UIGraphicsImageRenderer(size: size)
        let out = renderer.image { _ in
            let scale = max(size.width / img.size.width, size.height / img.size.height)
            let w = img.size.width * scale, h = img.size.height * scale
            img.draw(in: CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h))
        }
        return out.jpegData(compressionQuality: 0.8)
    }
}

// MARK: - 登录（原版 Lyf.a）
struct LoginView: View {
    @ObservedObject var ble: BLEManager
    @ObservedObject var account: AnkerAccount

    var body: some View {
        List {
            Section {
                if account.loggedIn {
                    Text("已登录 · uid \(String(account.userId.prefix(8)))… · 区域 CN")
                } else {
                    Text("未登录（匿名只读）")
                }
                Text("身份认证：\(ble.authenticated ? "身份已认证 · 已解锁长连接" : "匿名只读 · 未认证时充电器约 60s 断开")")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            if !account.loggedIn {
                Section {
                    Text("登录 Anker 账号（仅短信验证码，凭据只保存在本机）。登录后恢复真实身份、长连接与写入能力。")
                        .font(.subheadline).foregroundStyle(.secondary)
                    TextField("手机号（Anker 账号）", text: $account.phone)
                        .keyboardType(.phonePad)
                        .textContentType(.telephoneNumber)
                    HStack {
                        TextField("短信验证码", text: $account.code)
                            .keyboardType(.numberPad)
                            .textContentType(.oneTimeCode)
                        Button(account.countdown > 0 ? "重新发送验证码（\(account.countdown)s)" : "获取验证码") {
                            account.sendCode()
                        }
                        .disabled(account.sendingCode || account.countdown > 0)
                    }
                    Button(account.busy ? "登录中…" : "登录") {
                        account.login { uid in ble.applyLogin(userId: uid) }
                    }
                    .disabled(account.busy)
                }
            } else {
                Section {
                    Button("退出登录", role: .destructive) {
                        account.logout()
                        ble.applyLogout()
                    }
                }
            }
            if !account.message.isEmpty {
                Section { Text(account.message).font(.subheadline) }
            }
        }
        .navigationTitle("账号与连接")
    }
}
