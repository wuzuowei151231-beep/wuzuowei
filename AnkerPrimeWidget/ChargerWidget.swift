import ActivityKit
import SwiftUI
import WidgetKit

@main
struct ChargerWidgetBundle: WidgetBundle {
    var body: some Widget { ChargerLiveActivity(); ChargerHomeWidget() }
}

struct ChargerLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ChargerActivityAttributes.self) { context in
            HStack {
                Image(systemName: "bolt.fill").foregroundStyle(themeColor(context.state))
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
                        .foregroundStyle(themeColor(context.state))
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
                Image(systemName: "bolt.fill").foregroundStyle(themeColor(context.state))
            } compactTrailing: {
                Text(String(format: "%.0fW", context.state.totalWatts))
                    .monospacedDigit().foregroundStyle(themeColor(context.state))
            } minimal: {
                Image(systemName: "bolt.fill").foregroundStyle(themeColor(context.state))
            }
        }
    }
}

struct ChargerEntry: TimelineEntry { let date: Date; let watts: Double }
struct ChargerProvider: TimelineProvider {
    func placeholder(in context: Context) -> ChargerEntry { ChargerEntry(date: Date(), watts: 0) }
    func getSnapshot(in context: Context, completion: @escaping (ChargerEntry) -> Void) {
        completion(ChargerEntry(date: Date(), watts: UserDefaults.standard.double(forKey: "widget_total_watts")))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<ChargerEntry>) -> Void) {
        let e = ChargerEntry(date: Date(), watts: UserDefaults.standard.double(forKey: "widget_total_watts"))
        completion(Timeline(entries: [e], policy: .after(Date().addingTimeInterval(900))))
    }
}


func themeColor(_ st: ChargerActivityAttributes.ContentState) -> Color {
    st.r < 0 ? .cyan : Color(red: st.r, green: st.g, blue: st.b)
}

struct ChargerHomeWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "ChargerHomeWidget", provider: ChargerProvider()) { entry in
            VStack {
                Image(systemName: "bolt.fill").foregroundStyle(.cyan)
                Text(String(format: "%.1f W", entry.watts)).font(.title2.bold()).monospacedDigit()
                Text("Anker Prime").font(.caption).foregroundStyle(.secondary)
            }
        }
        .configurationDisplayName("Anker Prime 功率")
        .description("显示当前总功率")
        .supportedFamilies([.systemSmall])
    }
}
