import ActivityKit
import SwiftUI
import WidgetKit

@main
struct ChargerWidgetBundle: WidgetBundle {
    var body: some Widget { ChargerLiveActivity() }
}

struct ChargerLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ChargerActivityAttributes.self) { context in
            HStack {
                Image(systemName: "bolt.fill").foregroundStyle(.cyan)
                Text("Anker Prime").font(.headline)
                Spacer()
                Text(String(format: "%.1f W", context.state.totalWatts))
                    .font(.title3.bold()).monospacedDigit()
            }
            .padding()
            .activityBackgroundTint(.black.opacity(0.85))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label("Anker Prime", systemImage: "bolt.fill")
                        .foregroundStyle(.cyan)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(String(format: "%.1f W", context.state.totalWatts))
                        .font(.title3.bold()).monospacedDigit()
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        ForEach(0..<3, id: \.self) { i in
                            Text("C\(i + 1) \(String(format: "%.1f", i < context.state.portWatts.count ? context.state.portWatts[i] : 0))W")
                                .font(.caption).monospacedDigit()
                            if i < 2 { Spacer() }
                        }
                    }
                }
            } compactLeading: {
                Image(systemName: "bolt.fill").foregroundStyle(.cyan)
            } compactTrailing: {
                Text(String(format: "%.0fW", context.state.totalWatts))
                    .monospacedDigit().foregroundStyle(.cyan)
            } minimal: {
                Image(systemName: "bolt.fill").foregroundStyle(.cyan)
            }
        }
    }
}
