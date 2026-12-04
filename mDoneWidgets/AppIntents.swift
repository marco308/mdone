import AppIntents
import SwiftUI
import WidgetKit

// MARK: - Widget Configuration Enums

enum WidgetFontSize: String, AppEnum {
    case compact
    case standard
    case large

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Font Size"
    static var caseDisplayRepresentations: [WidgetFontSize: DisplayRepresentation] = [
        .compact: "Compact",
        .standard: "Standard",
        .large: "Large"
    ]
}

enum TodayTaskFilterMode: String, AppEnum {
    case todayAndOverdue
    case todayOnly
    case overdueOnly

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Show"
    static var caseDisplayRepresentations: [TodayTaskFilterMode: DisplayRepresentation] = [
        .todayAndOverdue: "Today + Overdue",
        .todayOnly: "Today Only",
        .overdueOnly: "Overdue Only"
    ]
}

// MARK: - Today Widget Configuration

struct TodayWidgetSettingsIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Today's Tasks Settings"
    static var description = IntentDescription("Customize how today's tasks appear in this widget.")

    @Parameter(title: "Font Size", default: .standard)
    var fontSize: WidgetFontSize

    @Parameter(title: "Show", default: .todayAndOverdue)
    var filterMode: TodayTaskFilterMode

    @Parameter(title: "Tap to Complete Tasks", default: true)
    var showCompleteButton: Bool

    @Parameter(title: "Add Task Button", default: true)
    var showAddTaskButton: Bool

    init() {}
}

// MARK: - Upcoming Widget Configuration

struct UpcomingWidgetSettingsIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Upcoming Tasks Settings"
    static var description = IntentDescription("Customize how upcoming tasks appear in this widget.")

    @Parameter(title: "Font Size", default: .standard)
    var fontSize: WidgetFontSize

    @Parameter(title: "Tap to Complete Tasks", default: true)
    var showCompleteButton: Bool

    @Parameter(title: "Add Task Button", default: true)
    var showAddTaskButton: Bool
}

// MARK: - Complete Task Intent

struct CompleteTaskIntent: AppIntent {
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

// The former OpenTaskIntent and QuickAddIntent lived here with
// openAppWhenRun = true, which is unsupported inside an app extension and made
// them fail from Shortcuts with an internal error (#121). Quick Add now lives
// in the app target (mDone/App/AppIntents.swift); widgets open the app through
// the mdone:// deep links instead of intents.
