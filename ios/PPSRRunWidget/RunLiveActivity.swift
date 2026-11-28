import ActivityKit
import SwiftUI
import WidgetKit

/// The run pill, on the Lock Screen and in the Dynamic Island.
///
/// Every presentation is drawn by `RunPill` in the look the pill was sent with, so
/// all this file decides is which slot goes where and what the system's own chrome
/// is tinted with. The look comes out of `context.state`, not out of shared
/// storage: this process runs on its own and could not be relied on to read the
/// App Group, which is why the pills ignored every setting. See `NotchLook`.
struct RunLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RunActivityAttributes.self) { context in
            RunPillLockScreen(
                look: context.state.resolvedLook,
                state: context.state,
                startedAt: context.attributes.startedAt,
                label: context.attributes.runLabel
            )
        } dynamicIsland: { context in
            let state = context.state
            let look = state.resolvedLook
            let startedAt = context.attributes.startedAt
            let label = context.attributes.runLabel
            NotchDrawHeartbeat.record(look, pill: "run", carriedLook: state.look != nil)

            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    RunPill(slot: .expandedLeading, look: look, state: state, startedAt: startedAt, label: label)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    RunPill(slot: .expandedTrailing, look: look, state: state, startedAt: startedAt, label: label)
                }

                DynamicIslandExpandedRegion(.bottom) {
                    RunPill(slot: .expandedBottom, look: look, state: state, startedAt: startedAt, label: label)
                }
            } compactLeading: {
                RunPill(slot: .compactLeading, look: look, state: state, startedAt: startedAt, label: label)
            } compactTrailing: {
                RunPill(slot: .compactTrailing, look: look, state: state, startedAt: startedAt, label: label)
            } minimal: {
                RunPill(slot: .minimal, look: look, state: state, startedAt: startedAt, label: label)
            }
            // Tapping any presentation of this pill opens the app at whatever it was
            // last showing. There is no `widgetURL` here on purpose: a run pill is
            // about work already under way in the app, so there is no more specific
            // place to send someone than back to it.
            .keylineTint(look.keyline(for: state.phase))
        }
    }
}

/// The Lock Screen presentation, with the chosen style's paper behind it.
private struct RunPillLockScreen: View {
    let look: NotchLook
    let state: RunActivityAttributes.ContentState
    let startedAt: Date
    let label: String

    var body: some View {
        let _ = NotchDrawHeartbeat.record(look, pill: "run", carriedLook: state.look != nil)
        RunPill(slot: .lockScreen, look: look, state: state, startedAt: startedAt, label: label)
            .activityBackgroundTint(look.activityTint(forRun: state))
            .activitySystemActionForegroundColor(look.keyline(for: state.phase))
    }
}
