import SwiftUI

@main
struct HyperAnkeriOSApp: App {
    init() { UserDefaults.standard.register(defaults: ["ble_auto_connect": true]) }
    var body: some Scene { WindowGroup { ContentView() } }
}
