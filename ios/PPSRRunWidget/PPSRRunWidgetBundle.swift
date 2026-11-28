import SwiftUI
import WidgetKit

@main
struct PPSRRunWidgetBundle: WidgetBundle {
    var body: some Widget {
        RunLiveActivity()
        StandbyLiveActivity()
        ScreenCheckLiveActivity()
        CopiedCardLiveActivity()
        LastRunWidget()
        CopyNewestCardControl()
        StandbyPillControl()
        CheckNextCardControl()
        NextCopiedCardControl()
        OneTapListControl()
    }
}
