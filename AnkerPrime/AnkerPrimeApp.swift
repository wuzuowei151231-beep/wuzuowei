import SwiftUI

@main
struct AnkerPrimeApp: App {
    init() {
        UserDefaults.standard.register(defaults: ["ble_auto_connect": true, "live_activity_enabled": true])
        // 启动即开启电池监测，否则首次读取 batteryState 会是 unknown/unplugged
        UIDevice.current.isBatteryMonitoringEnabled = true
    }
    var body: some Scene { WindowGroup { ContentView() } }
}
