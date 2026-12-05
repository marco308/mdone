import SwiftUI
import WidgetKit

@main
struct mDoneWidgets: WidgetBundle {
    var body: some Widget {
        TodayTasksWidget()
        UpcomingWidget()
        QuickAddWidget()
        #if os(iOS)
        FilteredTasksWidget()
        LockScreenCircularWidget()
        LockScreenRectangularWidget()
        LockScreenInlineWidget()
        FocusTaskLiveActivity()
        #endif
    }
}
