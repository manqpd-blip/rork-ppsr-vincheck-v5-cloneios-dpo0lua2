import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// The screen-check pill, on the Lock Screen and in the Dynamic Island.
///
/// A separate activity from the batch run pill on purpose: the two can be on screen
/// at the same time, so each keeps its own state rather than one overwriting the
/// other. Both are drawn in the look their payload carries, and each style keeps
/// them visually distinct within its own palette.
struct ScreenCheckLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ScreenCheckActivityAttributes.self) { context in
            ScreenCheckPillLockScreen(
                look: context.state.resolvedLook,
                state: context.state,
                startedAt: context.attributes.startedAt
            )
        } dynamicIsland: { context in
            let state = context.state
            let look = state.resolvedLook
            let startedAt = context.attributes.startedAt
            NotchDrawHeartbeat.record(look, pill: "check", carriedLook: state.look != nil)

            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    ScreenCheckPill(slot: .expandedLeading, look: look, state: state, startedAt: startedAt)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    ScreenCheckPill(slot: .expandedTrailing, look: look, state: state, startedAt: startedAt)
                }

                DynamicIslandExpandedRegion(.bottom) {
                    ScreenCheckPill(slot: .expandedBottom, look: look, state: state, startedAt: startedAt)
                }
            } compactLeading: {
                ScreenCheckPill(slot: .compactLeading, look: look, state: state, startedAt: startedAt)
            } compactTrailing: {
                ScreenCheckPill(slot: .compactTrailing, look: look, state: state, startedAt: startedAt)
            } minimal: {
                ScreenCheckPill(slot: .minimal, look: look, state: state, startedAt: startedAt)
            }
            .keylineTint(look.keyline(for: state.stage))
        }
    }
}

/// The Lock Screen presentation, with the chosen style's paper behind it.
private struct ScreenCheckPillLockScreen: View {
    let look: NotchLook
    let state: ScreenCheckActivityAttributes.ContentState
    let startedAt: Date

    var body: some View {
        let _ = NotchDrawHeartbeat.record(look, pill: "check", carriedLook: state.look != nil)
        ScreenCheckPill(slot: .lockScreen, look: look, state: state, startedAt: startedAt)
            .activityBackgroundTint(look.activityTint(forCheck: state))
            .activitySystemActionForegroundColor(look.keyline(for: state.stage))
    }
}
