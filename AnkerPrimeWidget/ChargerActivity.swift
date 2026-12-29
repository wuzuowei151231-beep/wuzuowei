import ActivityKit
import Foundation

struct ChargerActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var totalWatts: Double
        var portWatts: [Double]
    }
    var name: String
}
