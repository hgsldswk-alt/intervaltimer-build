import ActivityKit
import SwiftUI
import WidgetKit

private struct LauncherEntry: TimelineEntry {
    let date: Date
}

private struct LauncherProvider: TimelineProvider {
    func placeholder(in context: Context) -> LauncherEntry { LauncherEntry(date: .now) }

    func getSnapshot(in context: Context, completion: @escaping (LauncherEntry) -> Void) {
        completion(placeholder(in: context))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<LauncherEntry>) -> Void) {
        completion(Timeline(entries: [placeholder(in: context)], policy: .never))
    }
}

private struct WorkoutLauncher: Widget {
    var enhanced = false

    private var title: String { L.t(enhanced ? "widgets.shortcuts" : "widgets.default") }

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: enhanced ? "interval.shortcuts" : "interval.launcher", provider: LauncherProvider()) { _ in
            if enhanced { PresetShortcuts() }
            else {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: "stopwatch.fill").font(.title2).accessibilityHidden(true)
                    Text(title).font(.headline)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .containerBackground(Color(red: 0.18, green: 0.24, blue: 0.12), for: .widget)
                .foregroundStyle(.white)
                .widgetURL(WidgetDestination.home.url)
            }
        }
        .configurationDisplayName(title)
        .description(L.t(enhanced ? "widgets.shortcutHelp" : "widgets.defaultHelp"))
        .supportedFamilies(enhanced ? [.systemMedium, .systemLarge] : [.systemSmall])
    }
}

private struct PresetShortcuts: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(L.t("widgets.shortcuts"), systemImage: "stopwatch.fill").font(.headline)
            HStack(spacing: 10) {
                preset("preset.short", destination: .short, icon: "bolt.fill", color: .cyan)
                preset("preset.long", destination: .long, icon: "flame.fill", color: .orange)
            }
            if family == .systemLarge {
                Text(L.t("widgets.shortcutHelp")).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .foregroundStyle(.white)
        .containerBackground(Color(red: 0.10, green: 0.17, blue: 0.22), for: .widget)
    }

    @ViewBuilder private func preset(_ key: String, destination: WidgetDestination, icon: String, color: Color) -> some View {
        if let url = destination.url {
            Link(destination: url) {
                VStack(alignment: .leading, spacing: 5) {
                    Image(systemName: icon).foregroundStyle(color).accessibilityHidden(true)
                    Text(L.t(key)).font(.caption.bold()).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }
}

private struct LockLauncher: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "interval.lock", provider: LauncherProvider()) { _ in
            LockLauncherView()
                .widgetURL(WidgetDestination.live.url)
                .containerBackground(.clear, for: .widget)
        }
        .configurationDisplayName(L.t("widgets.countdown"))
        .description(L.t("widgets.lockHelp"))
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

private struct LockLauncherView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let title = L.t("widgets.countdown")
        if family == .accessoryCircular {
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "timer").font(.title2)
            }
            .accessibilityLabel(Text(title))
        } else {
            Label(title, systemImage: "timer").font(.caption.bold())
        }
    }
}

private struct LiveCountdown: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: WorkoutActivityAttributes.self) { context in
            HStack {
                Label(context.attributes.title, systemImage: "stopwatch").lineLimit(2)
                Spacer()
                countdown(context.state).font(.title2.bold())
            }
            .padding(16)
            .activityBackgroundTint(Color(red: 0.12, green: 0.17, blue: 0.10))
            .activitySystemActionForegroundColor(.white)
            .foregroundStyle(.white)
            .widgetURL(WidgetDestination.home.url)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Image(systemName: "stopwatch") }
                DynamicIslandExpandedRegion(.trailing) { countdown(context.state) }
                DynamicIslandExpandedRegion(.bottom) { Text(context.attributes.title).lineLimit(1) }
            } compactLeading: {
                Image(systemName: "stopwatch")
            } compactTrailing: {
                countdown(context.state).frame(maxWidth: 50)
            } minimal: {
                Image(systemName: "stopwatch")
            }
            .widgetURL(WidgetDestination.home.url)
        }
    }

    @ViewBuilder private func countdown(_ state: WorkoutActivityAttributes.ContentState) -> some View {
        let now = Date()
        if let end = state.end, end > now {
            Text(timerInterval: now...end, countsDown: true).monospacedDigit()
        } else {
            Text(state.end == nil ? "\(state.seconds / 60):\(String(format: "%02d", state.seconds % 60))" : "0:00")
                .monospacedDigit()
        }
    }
}

@main
struct TrainingWidgets: WidgetBundle {
    var body: some Widget {
        WorkoutLauncher(enhanced: false)
        WorkoutLauncher(enhanced: true)
        LockLauncher()
        LiveCountdown()
    }
}
