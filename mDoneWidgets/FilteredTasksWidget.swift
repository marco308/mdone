#if os(iOS)
import AppIntents
import SwiftUI
import WidgetKit

struct FilteredWidgetOptions: DynamicOptionsProvider {
    func results() async -> IntentItemCollection<String> {
        let sources = FilteredWidgetStore.sources.sorted {
            $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
        let items = sources.map { source in
            let kind: LocalizedStringResource = switch source.kind {
            case .project: "Project"
            case .label: "Label"
            case .savedFilter: "Saved Filter"
            }
            return IntentItem(source.id, title: "\(source.title)", subtitle: kind)
        }
        return IntentItemCollection(sections: [IntentItemSection(items: items)])
    }
}

struct FilteredTasksWidgetIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Task List"
    static let description = IntentDescription("Show a project, label, or saved filter.")

    @Parameter(title: "List", optionsProvider: FilteredWidgetOptions())
    var listID: String?

    @Parameter(title: "Font Size", default: .standard)
    var fontSize: WidgetFontSize

    @Parameter(title: "Tap to Complete Tasks", default: true)
    var showCompleteButton: Bool

    static var parameterSummary: some ParameterSummary {
        Summary {
            \.$listID
            \.$fontSize
            \.$showCompleteButton
        }
    }
}

struct FilteredTasksProvider: AppIntentTimelineProvider {
    func placeholder(in _: Context) -> UpcomingTasksEntry {
        sample(configuration: FilteredTasksWidgetIntent())
    }

    func snapshot(for configuration: FilteredTasksWidgetIntent, in context: Context) async -> UpcomingTasksEntry {
        if context.isPreview {
            return sample(configuration: configuration)
        }
        return await entry(configuration: configuration, fetch: false)
    }

    func timeline(for configuration: FilteredTasksWidgetIntent, in _: Context) async -> Timeline<UpcomingTasksEntry> {
        let entry = await entry(configuration: configuration, fetch: true)
        return Timeline(entries: [entry], policy: .after(.now.addingTimeInterval(30 * 60)))
    }

    private func sample(configuration: FilteredTasksWidgetIntent) -> UpcomingTasksEntry {
        UpcomingTasksEntry(
            date: .now, tasks: WidgetTask.placeholders(count: 3), isAuthenticated: true,
            configuration: appearance(configuration),
            source: WidgetListSource(
                scope: "",
                kind: .project,
                itemID: 0,
                title: String(localized: "Task List"),
                viewID: nil
            )
        )
    }

    private func appearance(_ configuration: FilteredTasksWidgetIntent) -> UpcomingWidgetSettingsIntent {
        let settings = UpcomingWidgetSettingsIntent()
        settings.fontSize = configuration.fontSize
        settings.showCompleteButton = configuration.showCompleteButton
        settings.showAddTaskButton = false
        return settings
    }

    private func entry(configuration: FilteredTasksWidgetIntent, fetch: Bool) async -> UpcomingTasksEntry {
        let provider = WidgetDataProvider.shared
        let appearance = appearance(configuration)
        guard provider.isAuthenticated else {
            return UpcomingTasksEntry(date: .now, tasks: [], isAuthenticated: false, configuration: appearance)
        }
        guard let id = configuration.listID, let source = FilteredWidgetStore.source(id: id) else {
            return UpcomingTasksEntry(
                date: .now, tasks: [], isAuthenticated: true, configuration: appearance,
                message: String(localized: "Choose a project, label, or saved filter in Edit Widget.")
            )
        }

        let snapshot: FilteredWidgetData?
        if fetch {
            do {
                snapshot = try await provider.fetchFilteredTasks(source: source)
            } catch WidgetDataError.unauthorized {
                return UpcomingTasksEntry(date: .now, tasks: [], isAuthenticated: false, configuration: appearance)
            } catch {
                snapshot = FilteredWidgetStore.read(sourceID: id)
            }
        } else {
            snapshot = FilteredWidgetStore.read(sourceID: id)
        }
        return UpcomingTasksEntry(
            date: .now, tasks: snapshot?.tasks ?? [], isAuthenticated: true,
            configuration: appearance, source: source,
            message: snapshot == nil ? String(localized: "Unable to load this list. Open mDone to refresh.") : nil
        )
    }
}

struct FilteredTasksWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: "FilteredTasksWidget",
            intent: FilteredTasksWidgetIntent.self,
            provider: FilteredTasksProvider()
        ) { entry in
            UpcomingWidgetView(entry: entry)
                .widgetURL(entry.source.flatMap { MDoneWidgetLinks.url("widget-list", sourceID: $0.id) })
        }
        .configurationDisplayName("Task List")
        .description("Show tasks from a project, label, or saved filter.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge])
    }
}
#endif
