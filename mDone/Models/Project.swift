import Foundation

struct Project: Codable, Identifiable, Hashable {
    let id: Int64
    var title: String
    var description: String?
    var hexColor: String?
    var isArchived: Bool?
    var isFavorite: Bool?
    var position: Double?
    var owner: User?
    var created: Date?
    var updated: Date?
    var parentProjectId: Int64?
    var defaultBucketId: Int64?
    var doneBucketId: Int64?
    var views: [ProjectView]?

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    static func == (lhs: Project, rhs: Project) -> Bool {
        lhs.id == rhs.id
    }

    /// The project's Vikunja color, or `nil` when the project has no usable one.
    /// Vikunja leaves `hex_color` empty for projects created without a color, so
    /// an empty or malformed value means "no color" rather than a color we should
    /// guess at. Callers render an unset project neutrally instead of falling back
    /// to the accent color, which is itself a color a user can assign (#211).
    var normalizedHexColor: String? {
        HexColor.normalized(hexColor)
    }

    /// Vikunja's Favorites pseudo-project. The server lists it while the user
    /// has starred any task or project; it holds the starred tasks.
    static let favoritesId: Int64 = -1

    var listViewId: Int64? {
        views?.first(where: { $0.viewKind == "list" })?.id
    }

    /// The id of this project's Kanban view, if it has one. Vikunja creates a
    /// kanban view for every project by default, so this is normally non-nil
    /// once `views` has been loaded.
    var kanbanViewId: Int64? {
        views?.first(where: { $0.viewKind == "kanban" })?.id
    }

    /// Whether cards on this project's board can be dragged. A view whose
    /// `bucket_configuration_mode` is `filter` fills its columns from filter
    /// expressions, so the server has nowhere to put a manual placement;
    /// Vikunja's own board disables dragging there too.
    var boardAllowsManualPlacement: Bool {
        guard let kanban = views?.first(where: { $0.viewKind == "kanban" }) else { return false }
        return kanban.bucketConfigurationMode != "filter"
    }
}

/// Identifies what a project screen loads. Includes the list view because a
/// project opened from the cache does not know its view until the refresh.
struct ProjectLoadKey: Equatable {
    let projectId: Int64?
    let listViewId: Int64?

    init(_ project: Project?) {
        projectId = project?.id
        listViewId = project?.listViewId
    }
}

struct ProjectView: Codable, Identifiable {
    let id: Int64
    var title: String
    var projectId: Int64
    var viewKind: String?
    var position: Double?
    var bucketConfigurationMode: String?
    var defaultBucketId: Int64?
    var doneBucketId: Int64?
}

/// Request body for creating a project (`POST /projects`).
/// `title` is required by Vikunja (1–250 chars); other fields are optional.
/// Snake-casing (`hexColor` → `hex_color`) is applied by `APIClient`'s encoder.
struct ProjectCreateRequest: Encodable {
    var title: String
    var description: String?
    var hexColor: String?
    var isFavorite: Bool?
    /// Parent to nest the new project under. `nil` (the default) creates it at
    /// the top level. Snake-cased to `parent_project_id` by `APIClient`.
    var parentProjectId: Int64?
}

/// Request body for updating a project (`PUT /projects/{id}`).
///
/// We always send the project's *full* field set (not a partial patch): Vikunja's
/// update can reset omitted columns and may skip zero-value booleans, so sending
/// every field is what makes archive (`isArchived = true`) and especially
/// unarchive (`isArchived = false`) reliable. Build these from an existing
/// `Project` via the `init(from:)` convenience initializer.
struct ProjectUpdateRequest: Encodable {
    var title: String
    var description: String
    var hexColor: String
    var isFavorite: Bool
    var isArchived: Bool
    /// Desired parent project. `0` means top level (Vikunja's zero value for
    /// "no parent"). Always sent — for the same reason the other fields are —
    /// so a normal edit preserves the project's place in the hierarchy instead
    /// of silently rooting it. Snake-cased to `parent_project_id`.
    var parentProjectId: Int64

    init(
        title: String,
        description: String,
        hexColor: String,
        isFavorite: Bool,
        isArchived: Bool,
        parentProjectId: Int64 = 0
    ) {
        self.title = title
        self.description = description
        self.hexColor = hexColor
        self.isFavorite = isFavorite
        self.isArchived = isArchived
        self.parentProjectId = parentProjectId
    }

    /// Builds a full update request from an existing project, overriding only the
    /// fields you pass. Ensures we never accidentally blank out a field on the
    /// server. `parentProjectId` defaults to the project's current parent, so a
    /// plain field edit keeps the project where it is; pass it to move the project.
    init(
        from project: Project,
        title: String? = nil,
        description: String? = nil,
        hexColor: String? = nil,
        isFavorite: Bool? = nil,
        isArchived: Bool? = nil,
        parentProjectId: Int64? = nil
    ) {
        self.title = title ?? project.title
        self.description = description ?? project.description ?? ""
        self.hexColor = hexColor ?? project.hexColor ?? ""
        self.isFavorite = isFavorite ?? project.isFavorite ?? false
        self.isArchived = isArchived ?? project.isArchived ?? false
        self.parentProjectId = parentProjectId ?? project.parentProjectId ?? 0
    }
}
