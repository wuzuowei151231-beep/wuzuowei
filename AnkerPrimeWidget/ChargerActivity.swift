import ActivityKit
import Foundation

struct ChargerActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var totalWatts: Double
        var portWatts: [Double]
        /// 电池温度（°C），-1 表示暂无读数
        var temperature: Double = -1
        var showTemperature: Bool = true
        var showWatts: Bool = true
        var r: Double = -1; var g: Double = 0; var b: Double = 0
        var wbr: Double = -1; var wbg: Double = 0; var wbb: Double = 0
    }
    var name: String
}
