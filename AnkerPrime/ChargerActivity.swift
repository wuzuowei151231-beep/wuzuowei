import ActivityKit
import Foundation

struct ChargerActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var totalWatts: Double
        var portWatts: [Double]
        var r: Double = -1; var g: Double = 0; var b: Double = 0
    }
    var name: String
}
