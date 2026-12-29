import SwiftUI

@main
struct AnkerPrimeApp: App {
    init() { UserDefaults.standard.register(defaults: ["ble_auto_connect": true, "live_activity_enabled": true]) }
    var body: some Scene { WindowGroup { ContentView() } }
}
