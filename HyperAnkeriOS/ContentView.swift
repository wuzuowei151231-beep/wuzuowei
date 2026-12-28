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


extension View {
    // 玻璃只贴开关本身，不拉长整行
    @ViewBuilder
    func liquidGlassCompact() -> some View {
        if #available(iOS 26.0, *) {
            self.padding(.horizontal, 4).padding(.vertical, 2)
                .glassEffect(.regular.interactive(), in: Capsule())
        } else {
            self.padding(.horizontal, 4).padding(.vertical, 2)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.25), lineWidth: 0.5))
        }
    }
    @ViewBuilder
    func liquidGlassCircle() -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular.interactive(), in: Circle())
        } else {
            self.background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(Color.secondary.opacity(0.25), lineWidth: 0.5))
        }
    }
}

// 开关行：文字在左，液态玻璃只包住开关
struct GlassToggleRow: View {
    let title: String
    @Binding var isOn: Bool
    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .liquidGlassCompact()
        }
    }
}

// 界面结构/文案按原版 HyperAnker 复刻：底部页签 设备 / 模式 / 设置，
// 登录在 设置 → 账号与连接（Lyf.a），模式页文案来自 Lyf.p，设备页来自 Lyf.f/g/w。
struct ContentView: View {
    @StateObject var ble = BLEManager()
    @StateObject var account = AnkerAccount()
    @State private var tab = 0
    @AppStorage("custom_background_enabled") private var backgroundEnabled = false
    @AppStorage("custom_background_opacity") private var backgroundOpacity = 0.35
    @AppStorage("custom_background_image") private var backgroundImageData = Data()

    var body: some View {
        ZStack {
            if backgroundEnabled, let ui = UIImage(data: backgroundImageData) {
                Image(uiImage: ui)
                    .resizable()
                    .scaledToFill()
                    .opacity(backgroundOpacity)
                    .ignoresSafeArea()
            }
            TabView(selection: $tab) {
            DeviceView(ble: ble)
                .tabItem { Label("设备", systemImage: "bolt.fill") }.tag(0)
            ModeView(ble: ble)
                .tabItem { Label("模式", systemImage: "slider.horizontal.3") }.tag(1)
            SettingsView(ble: ble, account: account)
                .tabItem { Label("设置", systemImage: "gearshape.fill") }.tag(2)
            }
        }
    }
}

// MARK: - 设备
struct DeviceView: View {
    @ObservedObject var ble: BLEManager



    var body: some View {
        NavigationStack {
            List {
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
                                .padding(.horizontal, 6)
                                .padding(.vertical, 10)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                }
                Section("实时功率曲线") {
                    if ble.powerHistory.count < 2 {
                        Text("连接后开始采样，曲线马上出现")
                            .foregroundStyle(.secondary)
                    } else {
                        PulseAreaChart(samples: ble.powerHistory)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("HyperAnker")
        }
    }
}

// Pulse Area 风格：总功率面积折线 + 三口折线，拖动/滑动定位采样点，读数同步。
struct PulseAreaChart: View {
    let samples: [PowerSample]
    @State private var selectedDate: Date?

    // tone 配色：总功率蓝 #3869b8，三口依次青/橙/紫
    static let toneBlue = Color(red: 0x38 / 255, green: 0x69 / 255, blue: 0xb8 / 255)
    static let portColors: [Color] = [
        Color(red: 0x1f / 255, green: 0xa8 / 255, blue: 0x8a / 255),
        Color(red: 0xe8 / 255, green: 0x8b / 255, blue: 0x2e / 255),
        Color(red: 0x7c / 255, green: 0x5c / 255, blue: 0xd6 / 255),
    ]

    var maxWatts: Double { max(20, (samples.map(\.total).max() ?? 0) * 1.2) }

    var selected: PowerSample? {
        guard let selectedDate else { return samples.last }
        return samples.min { abs($0.date.timeIntervalSince(selectedDate)) < abs($1.date.timeIntervalSince(selectedDate)) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let s = selected {
                HStack(spacing: 12) {
                    Text(s.date, format: .dateTime.hour().minute().second())
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text("总 \(s.total, specifier: "%.1f")W")
                        .font(.subheadline.bold())
                        .foregroundStyle(Self.toneBlue)
                    ForEach(Array(s.ports.enumerated()), id: \.offset) { i, w in
                        Text("C\(i + 1) \(w, specifier: "%.1f")W")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Self.portColors[i % Self.portColors.count])
                    }
                    Spacer()
                    Text(selectedDate == nil ? "实时" : "拖动查看")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .animation(.easeInOut(duration: 0.4), value: s.date)
            }
            Chart {
                ForEach(samples) { s in
                    AreaMark(x: .value("时间", s.date), y: .value("功率", s.total))
                        .foregroundStyle(LinearGradient(
                            colors: [Self.toneBlue.opacity(0.35), Self.toneBlue.opacity(0.04)],
                            startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.catmullRom)
                    LineMark(x: .value("时间", s.date), y: .value("功率", s.total),
                             series: .value("系列", "总功率"))
                        .foregroundStyle(Self.toneBlue)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                        .interpolationMethod(.catmullRom)
                }
                ForEach(0..<3, id: \.self) { port in
                    ForEach(samples) { s in
                        if port < s.ports.count {
                            LineMark(x: .value("时间", s.date), y: .value("功率", s.ports[port]),
                                     series: .value("系列", "C\(port + 1)"))
                                .foregroundStyle(Self.portColors[port])
                                .lineStyle(StrokeStyle(lineWidth: 1.2))
                                .interpolationMethod(.catmullRom)
                        }
                    }
                }
                if let s = selected, selectedDate != nil {
                    RuleMark(x: .value("时间", s.date))
                        .foregroundStyle(Self.toneBlue.opacity(0.5))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    PointMark(x: .value("时间", s.date), y: .value("功率", s.total))
                        .foregroundStyle(Self.toneBlue)
                        .symbolSize(70)
                }
            }
            .chartYScale(domain: 0...maxWatts)
            .chartYAxisLabel("W")
            .chartXSelection(value: $selectedDate)
            .frame(height: 190)
            .animation(.easeInOut(duration: 0.4), value: samples.count)
            .animation(.easeInOut(duration: 0.4), value: selectedDate)
            HStack(spacing: 14) {
                legendDot(Self.toneBlue, "总功率")
                ForEach(0..<3, id: \.self) { i in legendDot(Self.portColors[i], "C\(i + 1)") }
                Spacer()
                Text("拖动曲线查看历史点").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    func legendDot(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label).font(.caption2).foregroundStyle(.secondary)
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
                GlassToggleRow(title: "C\(portId) 输出", isOn: Binding(
                    get: { port.enabled },
                    set: { ble.setPort(portId - 1, on: $0) }))
            }
            Section("定时关闭") {
                Button("关闭定时") { ble.setCountdown(portId - 1, seconds: 0) }
                Button("1 小时") { ble.setCountdown(portId - 1, seconds: 3600) }
                Button("2 小时") { ble.setCountdown(portId - 1, seconds: 7200) }
                Button("3 小时") { ble.setCountdown(portId - 1, seconds: 10800) }
            }
        }
        .scrollContentBackground(.hidden)
        .navigationTitle("C\(portId) 端口详情")
    }
}

// MARK: - 模式
struct ModeView: View {
    @ObservedObject var ble: BLEManager
    @State private var customWatts: [Double] = [65, 65, 30]
    @State private var editingSlider: Int? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // Font Lab tone-2
    static let fontLabBlue = Color(red: 0x38 / 255, green: 0x69 / 255, blue: 0xb8 / 255)

    var body: some View {
        NavigationStack {
            List {
                Section("充电模式") {
                    if !ble.connected {
                        Text("未连接充电器，连接后才能切换模式").foregroundStyle(.orange)
                    }
                    if let m = ble.modeAA {
                        Text("当前设备模式：\(Self.modeName(aa: m, selected: ble.selectedMode))")
                    }
                    HStack(spacing: 10) {
                        modeCircle(selection: 0, title: "智能")
                        modeCircle(selection: 1, title: "双电脑")
                        modeCircle(selection: 2, title: "C1 优先")
                        modeCircle(selection: 3, title: "自定义")
                    }
                    .frame(maxWidth: .infinity)
                    .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                    if ble.modePending {
                        HStack { ProgressView(); Text(ble.modeStatus).foregroundStyle(.secondary) }
                    } else if !ble.modeStatus.isEmpty {
                        Text(ble.modeStatus).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Section("自定义功率分配") {
                    HStack(alignment: .center) {
                        Text("手动指定每口功率上限").foregroundStyle(.secondary)
                        Spacer()
                        Button(ble.modePending && ble.selectedMode == 3 ? "正在应用…" : "应用自定义模式") {
                            ble.applyCustomSplit(profile: 1, autoExit: false,
                                                 watts: customWatts.map { Int($0) })
                        }
                        .font(.subheadline.bold())
                        .disabled(!ble.connected || ble.modePending || customWatts.reduce(0, +) > 160)
                    }
                    ForEach(0..<3, id: \.self) { i in
                        VStack(alignment: .leading) {
                            HStack {
                                Text("C\(i + 1) 上限")
                                // Font Lab：数字 400ms 缓动落位，拖动中紧跟不模糊
                                Text("\(Int(customWatts[i]))W")
                                    .font(.body.bold().monospacedDigit())
                                    .foregroundStyle(editingSlider == i ? Self.fontLabBlue : .primary)
                                    .contentTransition(.numericText(value: customWatts[i]))
                                    .animation(reduceMotion || editingSlider == i ? nil : .easeInOut(duration: 0.4),
                                               value: customWatts[i])
                                if ble.selectedMode == 3 {
                                    Spacer()
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                }
                            }
                            Slider(value: $customWatts[i], in: 0...140, step: 1) { editing in
                                // 按下下沉、松开平滑复位（400ms）；拖动值本身不加动画，紧跟手指
                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.4)) {
                                    editingSlider = editing ? i : nil
                                }
                            }
                            .tint(Self.fontLabBlue)
                            .liquidGlass()
                            .scaleEffect(editingSlider == i && !reduceMotion ? 0.98 : 1)
                            .offset(y: editingSlider == i && !reduceMotion ? 2 : 0)
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.4), value: editingSlider)
                            Text("0W（关闭）或 1W–140W · 每次微调 1W")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Text("三口合计：\(Int(customWatts.reduce(0, +)))W / 160W")
                        .font(.body.monospacedDigit())
                        .contentTransition(.numericText(value: customWatts.reduce(0, +)))
                        .animation(reduceMotion || editingSlider != nil ? nil : .easeInOut(duration: 0.4),
                                   value: customWatts.reduce(0, +))
                        .foregroundStyle(customWatts.reduce(0, +) > 160 ? .red : .primary)
                }
            }
            .scrollContentBackground(.hidden)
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
    func modeCircle(selection: Int, title: String) -> some View {
        let selected = ble.selectedMode == selection
        return Button {
            if selection == 3 {
                ble.applyCustomSplit(profile: 1, autoExit: false,
                                     watts: customWatts.map { Int($0) })
            } else {
                ble.selectMode(selection)
            }
        } label: {
            ZStack {
                Circle()
                    .fill(selected ? Self.fontLabBlue.opacity(0.22) : Color.clear)
                VStack(spacing: 3) {
                    if selected && ble.modePending {
                        ProgressView()
                    } else if selected {
                        Image(systemName: "checkmark")
                            .font(.caption.bold())
                    }
                    Text(title)
                        .font(.subheadline.bold())
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .foregroundStyle(selected ? Self.fontLabBlue : .primary)
            }
            .frame(width: 68, height: 68)
            .liquidGlassCircle()
            .overlay(Circle().stroke(selected ? Self.fontLabBlue : Color.secondary.opacity(0.25),
                                     lineWidth: selected ? 2 : 0.5))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!ble.connected || ble.modePending || (selection == 3 && customWatts.reduce(0, +) > 160))
        .frame(maxWidth: .infinity)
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
    @State private var selectedCloudId: Int? = nil
    @State private var backgroundPhotoItem: PhotosPickerItem? = nil
    @AppStorage("custom_background_enabled") private var backgroundEnabled = false
    @AppStorage("custom_background_opacity") private var backgroundOpacity = 0.35
    @AppStorage("custom_background_image") private var backgroundImageData = Data()

    var identityText: String {
        if ble.authenticated { return "身份已认证 · 已解锁长连接" }
        if account.loggedIn { return "已登录 · 未认证" }
        return "未登录（匿名只读）· 未认证时充电器约 60s 断开"
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    // 第一排：连接/登录状态 + 登录入口
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("连接状态：\(ble.status)")
                            Text(identityText).font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        NavigationLink {
                            LoginView(ble: ble, account: account)
                        } label: {
                            Text(account.loggedIn ? "已登录" : "登录")
                                .font(.subheadline.bold())
                        }
                    }
                    // 第二排：连接操作
                    HStack(spacing: 12) {
                        if !ble.connected {
                            if ble.scanning {
                                Button("停止扫描") { ble.stopScan() }
                            } else {
                                Button("扫描设备") { ble.scan() }
                            }
                            Button("连接上次设备") { ble.connectLast() }
                            if !ble.devices.isEmpty {
                                Menu("选择设备") {
                                    ForEach(ble.devices, id: \.identifier) { d in
                                        Button(d.name ?? "A2687") { ble.connect(d) }
                                    }
                                }
                            }
                        } else {
                            Button("刷新实时") { ble.refresh() }
                            Spacer()
                            Button("断开", role: .destructive) { ble.disconnect() }
                        }
                    }
                    .buttonStyle(.bordered)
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
                    GlassToggleRow(title: "自动旋转", isOn: $gyro)
                        .onChange(of: gyro) { _, v in ble.setGyro(v) }
                }
                Section("协议管理") {
                    Picker("端口", selection: $protocolPort) {
                        Text("C1").tag(0); Text("C2").tag(1); Text("C3").tag(2)
                    }.pickerStyle(.segmented)
                    ForEach(Array(BLEManager.protocolNames.enumerated()), id: \.offset) { bit, name in
                        GlassToggleRow(title: name, isOn: Binding(
                            get: { ble.draftProtocolMasks[protocolPort] & (1 << bit) != 0 },
                            set: { ble.toggleProtocol(port: protocolPort, bit: bit, on: $0) }))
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
                    GlassToggleRow(title: "屏保显示", isOn: Binding(
                        get: { ble.screensaverEnabled },
                        set: { ble.setScreensaverEnabled($0) }))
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
                            ble.screensaverStatus = "未连接充电器，先在设置页连接成功再上传"; return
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
                    
                    // 云端图库（照官方屏保样式页）：当前大图 + 自定义 (n/8) 横滑勾选
                    // 官方照片存在 Anker 云端，充电器只存 4 张像素
                    HStack {
                        Text("自定义屏保 (\(account.cloudGallery.count)/8)").font(.subheadline)
                        Spacer()
                        Button(account.galleryLoading ? "拉取中…" : "刷新") {
                            account.fetchGallery(serial: ble.chargerSerial)
                        }.disabled(account.galleryLoading)
                    }
                    if let current = account.cloudGallery.first(where: { $0.id == (selectedCloudId ?? ble.currentScreensaverId) }) ?? account.cloudGallery.first {
                        VStack(spacing: 4) {
                            AsyncImage(url: URL(string: current.imageURL)) { img in
                                img.resizable().scaledToFill()
                            } placeholder: { Color.gray.opacity(0.3) }
                            .frame(maxWidth: .infinity).frame(height: 220).clipped().cornerRadius(16)
                            Text("当前屏保 · 第 \(current.seq) 张\(current.name.isEmpty ? "" : " · \(current.name)")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if !account.cloudGallery.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(account.cloudGallery) { pic in
                                    let checked = pic.id == (selectedCloudId ?? ble.currentScreensaverId)
                                    Button {
                                        selectedCloudId = pic.id
                                        ble.selectScreensaver(pictureId: pic.id, hash: pic.hash)
                                        ble.screensaverEnabled = true
                                        ble.screensaverStatus = "已下发切换到第 \(pic.seq) 张，看充电器屏幕；没变说明像素不在机内（只存 4 张），需官方 App 重推"
                                    } label: {
                                        ZStack(alignment: .topTrailing) {
                                            AsyncImage(url: URL(string: pic.imageURL)) { img in
                                                img.resizable().scaledToFill()
                                            } placeholder: { Color.gray.opacity(0.3) }
                                            .frame(width: 84, height: 84).clipped().cornerRadius(12)
                                            .overlay(RoundedRectangle(cornerRadius: 12)
                                                .stroke(checked ? Color.accentColor : Color.clear, lineWidth: 3))
                                            if checked {
                                                Image(systemName: "checkmark.circle.fill")
                                                    .foregroundStyle(.white, Color.accentColor)
                                                    .padding(4)
                                            }
                                        }
                                    }.buttonStyle(.plain)
                                }
                            }.padding(.vertical, 2)
                        }
                    }
                    if !account.galleryMessage.isEmpty {
                        Text(account.galleryMessage).font(.caption).foregroundStyle(.secondary)
                    }
                    Text("图片会裁成 240×240 上传并写入充电器，无法通过蓝牙删除。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("外观") {
                    GlassToggleRow(title: "自定义背景图片", isOn: $backgroundEnabled)
                    PhotosPicker(selection: $backgroundPhotoItem, matching: .images) {
                        Text(backgroundImageData.isEmpty ? "选择背景图片" : "更换背景图片")
                    }
                    if !backgroundImageData.isEmpty, let ui = UIImage(data: backgroundImageData) {
                        Image(uiImage: ui).resizable().scaledToFill()
                            .frame(maxWidth: .infinity).frame(height: 120)
                            .clipped().cornerRadius(12)
                            .opacity(backgroundEnabled ? backgroundOpacity : 1)
                    }
                    VStack(alignment: .leading) {
                        Text("背景透明度 \(Int((1 - backgroundOpacity) * 100))%")
                        Slider(value: Binding(
                            get: { 1 - backgroundOpacity },
                            set: { backgroundOpacity = 1 - $0 }), in: 0...1, step: 0.01)
                        Text("数值越大背景越淡")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .disabled(!backgroundEnabled)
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
            .scrollContentBackground(.hidden)
            .navigationTitle("设置")
            .onAppear { if account.cloudGallery.isEmpty { account.fetchGallery(serial: ble.chargerSerial) } }
            .onChange(of: photoItem) { _, item in
                Task {
                    if let data = try? await item?.loadTransferable(type: Data.self),
                       let img = UIImage(data: data) { screensaverImage = img }
                }
            }
            .onChange(of: backgroundPhotoItem) { _, item in
                Task {
                    if let data = try? await item?.loadTransferable(type: Data.self),
                       let img = UIImage(data: data),
                       let jpeg = Self.backgroundJPEG(img) {
                        backgroundImageData = jpeg
                        backgroundEnabled = true
                    }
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
    static func backgroundJPEG(_ img: UIImage) -> Data? {
        let maxSide: CGFloat = 1600
        let scale = min(1, maxSide / max(img.size.width, img.size.height))
        let size = CGSize(width: img.size.width * scale, height: img.size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: size)
        let out = renderer.image { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
        return out.jpegData(compressionQuality: 0.75)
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
        .scrollContentBackground(.hidden)
        .navigationTitle("账号与连接")
    }
}
