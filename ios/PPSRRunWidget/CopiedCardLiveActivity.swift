import ActivityKit
import SwiftUI
import WidgetKit

/// The card currently on the clipboard, on the Lock Screen and in the Island.
///
/// Its own activity type rather than a mode of the standby pill so the two can be
/// up together: one is the pile of cards waiting, this is the single card in your
/// hand. They answer different questions and are dismissed at different times.
///
/// The look is taken from the payload — `context.state.look` — never from shared
/// storage. This process could not reliably read the App Group, which is why every
/// pill drew in Signal with the default fit whatever the user chose; the payload
/// arrives through ActivityKit itself and cannot go missing the same way. A pill
/// from an older build that carries no look falls back to storage, and the app
/// re-sends the true look on its next foreground.
struct CopiedCardLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CopiedCardActivityAttributes.self) { context in
            CopiedCardPillLockScreen(look: context.state.resolvedLook, state: context.state)
        } dynamicIsland: { context in
            let state = context.state
            let look = state.resolvedLook
            NotchDrawHeartbeat.record(look, pill: "copied-card", carriedLook: state.look != nil)

            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    CopiedCardPill(slot: .expandedLeading, look: look, state: state)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    CopiedCardPill(slot: .expandedTrailing, look: look, state: state)
                }

                DynamicIslandExpandedRegion(.bottom) {
                    CopiedCardPill(slot: .expandedBottom, look: look, state: state)
                }
            } compactLeading: {
                CopiedCardPill(slot: .compactLeading, look: look, state: state)
            } compactTrailing: {
                CopiedCardPill(slot: .compactTrailing, look: look, state: state)
            } minimal: {
                CopiedCardPill(slot: .minimal, look: look, state: state)
            }
            .keylineTint(look.copiedCardKeyline)
        }
    }
}

/// The Lock Screen presentation, which shows the card in full.
///
/// A Live Activity gets a Lock Screen twin whether its author wants one or not, so
/// the only question was what it shows. It used to be a masked form; it is now the
/// whole card, at the owner's instruction — this is the surface that makes a copied
/// card readable without unlocking the phone, which is the entire point of it.
private struct CopiedCardPillLockScreen: View {
    let look: NotchLook
    let state: CopiedCardActivityAttributes.ContentState

    var body: some View {
        let _ = NotchDrawHeartbeat.record(look, pill: "copied-card", carriedLook: state.look != nil)
        CopiedCardPill(slot: .lockScreen, look: look, state: state)
            .activityBackgroundTint(look.activityBackgroundTint)
            .activitySystemActionForegroundColor(look.copiedCardKeyline)
    }
}
