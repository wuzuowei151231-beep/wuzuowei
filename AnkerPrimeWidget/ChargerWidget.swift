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
                if context.state.showTemperature {
                    Label(context.isStale ? "--°" : tempText(context.state), systemImage: "thermometer.medium")
                        .font(.subheadline.bold()).monospacedDigit()
                        .foregroundStyle(tempColor(context.state))
                }
                Spacer()
                if context.state.showWatts {
                    Label(context.isStale ? "-- W" : String(format: "%.1f W", context.state.totalWatts), systemImage: "bolt.fill")
                        .font(.subheadline.bold()).monospacedDigit()
                        .foregroundStyle(Color.green)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .activityBackgroundTint(context.state.wbr < 0 ? .black.opacity(0.85) : Color(red: context.state.wbr, green: context.state.wbg, blue: context.state.wbb))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    if context.state.showTemperature {
                        Label(context.isStale ? "--°" : tempText(context.state), systemImage: "thermometer.medium")
                            .font(.title3.bold()).monospacedDigit()
                            .foregroundStyle(tempColor(context.state))
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.showWatts {
                        Label(context.isStale ? "-- W" : String(format: "%.1f W", context.state.totalWatts), systemImage: "bolt.fill")
                            .font(.title3.bold()).monospacedDigit()
                            .foregroundStyle(Color.green)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        ForEach(0..<3, id: \.self) { i in
                            Text("C\(i + 1) \(String(format: "%.1f", context.isStale ? 0 : (i < context.state.portWatts.count ? context.state.portWatts[i] : 0)))W")
                                .font(.caption).monospacedDigit()
                            if i < 2 { Spacer() }
                        }
                    }
                }
            } compactLeading: {
                if context.state.showTemperature {
                    HStack(spacing: 2) {
                        Image(systemName: "thermometer.medium").font(.caption2)
                        Text(context.isStale ? "--°" : tempText(context.state)).monospacedDigit()
                    }
                    .foregroundStyle(tempColor(context.state))
                }
            } compactTrailing: {
                if context.state.showWatts {
                    HStack(spacing: 2) {
                        Image(systemName: "bolt.fill").font(.caption2)
                        Text(context.isStale ? "--W" : String(format: "%.0fW", context.state.totalWatts)).monospacedDigit()
                    }
                    .foregroundStyle(Color.green)
                }
            } minimal: {
                Image(systemName: "bolt.fill").foregroundStyle(Color.green)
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


func tempText(_ st: ChargerActivityAttributes.ContentState) -> String {
    st.temperature < 0 ? "--°" : String(format: "%.0f°", st.temperature)
}

/// 与温度页同一套逻辑：岛上显示电池温度，按电池档位算：
/// <28 蓝、28–35 绿、35–40 黄、40–45 橙、≥45 红
func tempColor(_ st: ChargerActivityAttributes.ContentState) -> Color {
    switch st.temperature {
    case ..<0: return .gray
    case ..<28: return Color(red: 0x1B / 255, green: 0x8C / 255, blue: 1)
    case ..<35: return Color(red: 0, green: 0xC8 / 255, blue: 0x53 / 255)
    case ..<40: return Color(red: 0xF5 / 255, green: 0xB8 / 255, blue: 0)
    case ..<45: return Color(red: 1, green: 0x85 / 255, blue: 0)
    default: return Color(red: 1, green: 0x2D / 255, blue: 0x20 / 255)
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
            .containerBackground(for: .widget) {
                let d = UserDefaults.standard
                if d.object(forKey: "widget_bg_r") != nil {
                    Color(red: d.double(forKey: "widget_bg_r"), green: d.double(forKey: "widget_bg_g"), blue: d.double(forKey: "widget_bg_b"))
                } else { Color(.systemBackground) }
            }
        }
        .configurationDisplayName("Anker Prime 功率")
        .description("显示当前总功率")
        .supportedFamilies([.systemSmall])
    }
}
