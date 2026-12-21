import AppIntents
import WidgetKit

/// Include this intent in both the app and widget targets so the system can
/// resolve it when dispatching a widget button tap.
struct CompleteTaskIntent: AppIntent {
    // Only the widgets' buttons run it; it takes raw ids, so keep it out of
    // the Shortcuts action list.
    static let isDiscoverable = false
    static var title: LocalizedStringResource = "Complete Task"
    static var description: IntentDescription = "Marks a task as complete in mDone"

    @Parameter(title: "Task ID")
    var taskID: Int

    @Parameter(title: "Widget Source")
    var sourceID: String?

    init() {}

    init(taskID: Int64, sourceID: String? = nil) {
        self.taskID = Int(taskID)
        self.sourceID = sourceID
    }

    func perform() async throws -> some IntentResult {
        try await WidgetDataProvider.shared.completeTask(id: Int64(taskID), sourceID: sourceID)
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}
