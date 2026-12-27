import SwiftUI
import WidgetKit
import ActivityKit

extension ActivityViewContext where Attributes == PinAttributes {
    var noteText: String { Pin.join(state.title ?? attributes.title, state.body) }
    var noteID: String { attributes.noteID ?? activityID }
}

@main
struct PinWidgets: WidgetBundle {
    // The extension targets iOS 18 (app.json widget_min_ios) for the Apple Watch layout.
    var body: some Widget { PinLiveActivityWatch() }
}

struct PinLiveActivity: Widget {
    static let accent = Color(red: 1.0, green: 0.62, blue: 0.1)

    static func lockScreen(_ context: ActivityViewContext<PinAttributes>) -> some View {
        let theme = CardTheme(stored: context.state.theme)
        return PinCard(text: context.noteText, size: CardSize(stored: context.state.size),
                       centered: context.state.centered ?? false, theme: theme,
                       image: PinImage.load(context.attributes.image), tick: .intent(context.noteID))
            .activityBackgroundTint(theme.color)
            .activitySystemActionForegroundColor(theme.ink)
            .widgetURL(Pin.tapURL(source: context.attributes.source, id: context.noteID))
    }

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PinAttributes.self) { context in
            PinLiveActivity.lockScreen(context)
        } dynamicIsland: { context in
            PinLiveActivity.island(context)
        }
    }

    static func island(_ context: ActivityViewContext<PinAttributes>) -> DynamicIsland {
        DynamicIsland {
            DynamicIslandExpandedRegion(.bottom) {
                IslandNote(text: context.noteText, tick: .intent(context.noteID))
            }
        } compactLeading: {
            Image(systemName: "pin.fill").foregroundColor(PinLiveActivity.accent)
        } compactTrailing: {
            Text(Pin.label(context.noteText)).font(.caption).lineLimit(1).frame(maxWidth: 64)
        } minimal: {
            Image(systemName: "pin.fill").foregroundColor(PinLiveActivity.accent)
        }
        .widgetURL(Pin.tapURL(source: context.attributes.source, id: context.noteID))
    }
}

/// Same Live Activity plus a larger layout for the Apple Watch Smart Stack.
struct PinLiveActivityWatch: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PinAttributes.self) { context in
            PinFamilyView(context: context)
        } dynamicIsland: { context in
            PinLiveActivity.island(context)
        }
        .supplementalActivityFamilies([.small, .medium])
    }
}

struct PinFamilyView: View {
    @Environment(\.activityFamily) var family
    let context: ActivityViewContext<PinAttributes>

    var body: some View {
        if family == .small {
            let theme = CardTheme(stored: context.state.theme)
            PinWatchCard(text: context.noteText, theme: theme,
                         image: PinImage.load(context.attributes.image), tick: .intent(context.noteID))
                .activityBackgroundTint(theme.color)
                .widgetURL(Pin.tapURL(source: context.attributes.source, id: context.noteID))
        } else {
            PinLiveActivity.lockScreen(context)
        }
    }
}
