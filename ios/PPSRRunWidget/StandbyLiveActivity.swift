import ActivityKit
import SwiftUI
import WidgetKit

/// The standby one-tap pill, on the Lock Screen and in the Dynamic Island.
///
/// Separate from `RunLiveActivity` so the two can be up at the same time: one is
/// about the run in progress, this one about the pile of cards already through it.
///
/// Drawn in the look carried by `context.state`, never one read from shared
/// storage — see `NotchLook` for why that read was failing in this process.
struct StandbyLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: StandbyActivityAttributes.self) { context in
            StandbyPillLockScreen(look: context.state.resolvedLook, state: context.state)
        } dynamicIsland: { context in
            let state = context.state
            let look = state.resolvedLook
            NotchDrawHeartbeat.record(look, pill: "standby", carriedLook: state.look != nil)

            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    StandbyPill(slot: .expandedLeading, look: look, state: state)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    StandbyPill(slot: .expandedTrailing, look: look, state: state)
                }

                DynamicIslandExpandedRegion(.bottom) {
                    StandbyPill(slot: .expandedBottom, look: look, state: state)
                }
            } compactLeading: {
                StandbyPill(slot: .compactLeading, look: look, state: state)
            } compactTrailing: {
                StandbyPill(slot: .compactTrailing, look: look, state: state)
            } minimal: {
                StandbyPill(slot: .minimal, look: look, state: state)
            }
            .keylineTint(look.standbyKeyline(isLive: state.isLive))
        }
    }
}

/// The Lock Screen presentation, with the chosen style's paper behind it.
private struct StandbyPillLockScreen: View {
    let look: NotchLook
    let state: StandbyActivityAttributes.ContentState

    var body: some View {
        let _ = NotchDrawHeartbeat.record(look, pill: "standby", carriedLook: state.look != nil)
        StandbyPill(slot: .lockScreen, look: look, state: state)
            .activityBackgroundTint(look.activityBackgroundTint)
            .activitySystemActionForegroundColor(look.standbyKeyline(isLive: state.isLive))
    }
}
