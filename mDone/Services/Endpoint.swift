import Foundation

enum HTTPMethod: String {
    case GET, POST, PUT, PATCH, DELETE
}

struct Endpoint {
    let path: String
    let method: HTTPMethod
    let queryItems: [URLQueryItem]?

    init(path: String, method: HTTPMethod = .GET, queryItems: [URLQueryItem]? = nil) {
        self.path = path
        self.method = method
        self.queryItems = queryItems
    }

    /// An endpoint under the Vikunja API prefix: `api: "/tasks/1"` is
    /// `/api/v2/tasks/1`. Every Vikunja endpoint below is built this way so the
    /// API version is named once, in `VikunjaAPI`.
    init(api route: String, method: HTTPMethod = .GET, queryItems: [URLQueryItem]? = nil) {
        self.init(path: VikunjaAPI.path(route), method: method, queryItems: queryItems)
    }

    // MARK: - Auth

    static let login = Endpoint(api: "/login", method: .POST)

    /// Vikunja 2.0.0+ JWT refresh. Accepts the `vikunja_refresh_token` cookie
    /// (not a Bearer token) and returns a fresh short-lived JWT plus a new
    /// Set-Cookie that invalidates the previous refresh token.
    static let refreshToken = Endpoint(api: "/user/token/refresh", method: .POST)

    /// Instance metadata, including which auth methods the server offers.
    /// Unauthenticated: this is what the login screen reads before it knows
    /// anything about the server.
    static let info = Endpoint(api: "/info")

    /// The same document from the v1 API, for a server too old to have v2.
    /// Reading its version is how the app can say "update your server"
    /// instead of failing with a bare 404 (#291).
    static let legacyInfo = Endpoint(path: VikunjaAPI.legacyPath("/info"))

    /// Exchanges an OIDC authorization code for a Vikunja JWT. `provider` is
    /// the provider `key` from `/info`, not its display name.
    ///
    /// v2 has served this since 2.4.0, but registers it only while OpenID is
    /// enabled on the server, so it is missing from the `openapi.json` of a
    /// server without OIDC. That is why it was once thought to be v1-only.
    /// It answers like the password login: `{token}` and the refresh cookie.
    ///
    /// The key is percent-encoded because it comes from the server rather than
    /// from us, and `APIClient.buildRequest` concatenates paths and calls
    /// `URL(string:)` without escaping. An unescaped key containing `/` or `..`
    /// would move this POST to a different path, and this is the request that
    /// carries the authorization code.
    static func openIDCallback(provider: String) -> Endpoint {
        Endpoint(api: "/auth/openid/\(pathSegment(provider))/callback", method: .POST)
    }

    /// Percent-encodes a single path segment. Deliberately narrower than
    /// `.urlPathAllowed`, which permits `/`, and narrower than RFC 3986's
    /// unreserved set, which permits `.` and would leave `..` intact.
    static func pathSegment(_ raw: String) -> String {
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_~"))
        return raw.addingPercentEncoding(withAllowedCharacters: safe) ?? ""
    }

    // MARK: - API tokens

    // Named after the route. With "apiToken" in the name, CodeQL takes these
    // paths for the token itself and reports it as sent in cleartext.

    static func tokens(page: Int = 1, perPage: Int = 50) -> Endpoint {
        Endpoint(api: "/tokens", queryItems: [
            URLQueryItem(name: "page", value: "\(page)"),
            URLQueryItem(name: "per_page", value: "\(perPage)"),
        ])
    }

    static let createToken = Endpoint(api: "/tokens", method: .POST)

    /// Needs a login (JWT): an API token is refused, even for deleting itself.
    static func deleteToken(id: Int64) -> Endpoint {
        Endpoint(api: "/tokens/\(id)", method: .DELETE)
    }

    // MARK: - User

    static let currentUser = Endpoint(api: "/user")

    // MARK: - Projects

    /// Lists projects. Vikunja excludes archived projects unless `is_archived=true`
    /// is passed, in which case it returns active **and** archived projects.
    static func projects(page: Int = 1, perPage: Int = 50, includeArchived: Bool = false) -> Endpoint {
        var items = [
            URLQueryItem(name: "page", value: "\(page)"),
            URLQueryItem(name: "per_page", value: "\(perPage)"),
        ]
        if includeArchived {
            items.append(URLQueryItem(name: "is_archived", value: "true"))
        }
        return Endpoint(api: "/projects", queryItems: items)
    }

    static func project(id: Int64) -> Endpoint {
        Endpoint(api: "/projects/\(id)")
    }

    static func projectViews(projectId: Int64) -> Endpoint {
        Endpoint(api: "/projects/\(projectId)/views")
    }

    /// The users who can see a project, through a direct share, a team or as
    /// its owner: the people a task in it can be assigned to. Unlike
    /// `/projects/{id}/users` it leaves out email addresses and needs only read
    /// access. Answers in the list envelope but in a single page.
    static func projectUsers(projectId: Int64) -> Endpoint {
        Endpoint(api: "/projects/\(projectId)/users/search")
    }

    // MARK: - Kanban Buckets

    /// Lists the buckets (columns) of a project's kanban view, with each
    /// bucket's tasks embedded. `/views/{view}/buckets` returns bucket
    /// metadata only, and `/views/{view}/tasks` a flat task list.
    ///
    /// Upstream documents this route as not paginated, but 2.4.0 and 2.8.0
    /// both still apply `page`/`per_page` to the tasks *within each bucket*:
    /// every bucket is always returned, each with one slice of its tasks. The
    /// envelope's `total` counts buckets, so it says nothing about how many
    /// pages of tasks are waiting (issue #141).
    static func kanbanBuckets(projectId: Int64, viewId: Int64, page: Int = 1, perPage: Int = 50) -> Endpoint {
        Endpoint(api: "/projects/\(projectId)/views/\(viewId)/buckets/tasks", queryItems: [
            URLQueryItem(name: "page", value: "\(page)"),
            URLQueryItem(name: "per_page", value: "\(perPage)"),
        ])
    }

    /// Moves a task into a bucket: PUT with a body of `{ "task_id": <id> }`.
    static func moveTaskToBucket(projectId: Int64, viewId: Int64, bucketId: Int64) -> Endpoint {
        Endpoint(
            api: "/projects/\(projectId)/views/\(viewId)/buckets/\(bucketId)/tasks",
            method: .PUT
        )
    }

    /// Creates a project. In v2 creates are POST and updates are PUT, the
    /// reverse of v1.
    static func createProject() -> Endpoint {
        Endpoint(api: "/projects", method: .POST)
    }

    /// Replaces a project (title, description, colour, favourite, archived).
    static func updateProject(id: Int64) -> Endpoint {
        Endpoint(api: "/projects/\(id)", method: .PUT)
    }

    /// Deletes a project. Vikunja cascades this to all tasks and descendant projects.
    static func deleteProject(id: Int64) -> Endpoint {
        Endpoint(api: "/projects/\(id)", method: .DELETE)
    }

    // MARK: - Tasks

    static func allTasks(
        page: Int = 1,
        perPage: Int = 50,
        filter: String? = nil,
        search: String? = nil,
        sortBy: String? = nil,
        orderBy: String? = nil
    ) -> Endpoint {
        var items = [
            URLQueryItem(name: "page", value: "\(page)"),
            URLQueryItem(name: "per_page", value: "\(perPage)"),
        ]
        if let filter, !filter.isEmpty {
            items.append(URLQueryItem(name: "filter", value: filter))
        }
        if let search, !search.isEmpty {
            items.append(URLQueryItem(name: "q", value: search))
        }
        if let sortBy, !sortBy.isEmpty {
            items.append(URLQueryItem(name: "sort_by", value: sortBy))
        }
        if let orderBy, !orderBy.isEmpty {
            items.append(URLQueryItem(name: "order_by", value: orderBy))
        }
        // Ask the server to embed each task's subtask relations. Current
        // Vikunja (2.x) populates `related_tasks` in list responses anyway,
        // but versions that gate it behind `expand` need this to be explicit.
        items.append(URLQueryItem(name: "expand", value: "subtasks"))
        // The count behind each row's comment badge (#2).
        items.append(URLQueryItem(name: "expand", value: "comment_count"))
        return Endpoint(api: "/tasks", queryItems: items)
    }

    /// The most recently changed task, alone, plus the envelope's total: what
    /// live refresh reads each tick to decide whether the full list is worth
    /// downloading (#241). About 1 KB, against roughly 0.7 KB per task for
    /// the full list.
    static func taskChangeProbe() -> Endpoint {
        allTasks(page: 1, perPage: 1, sortBy: "updated", orderBy: "desc")
    }

    static func projectTasks(projectId: Int64, viewId: Int64, page: Int = 1, perPage: Int = 50) -> Endpoint {
        Endpoint(api: "/projects/\(projectId)/views/\(viewId)/tasks", queryItems: [
            URLQueryItem(name: "page", value: "\(page)"),
            URLQueryItem(name: "per_page", value: "\(perPage)"),
            URLQueryItem(name: "expand", value: "subtasks"),
            URLQueryItem(name: "expand", value: "comment_count"),
        ])
    }

    static func createTask(projectId: Int64) -> Endpoint {
        Endpoint(api: "/projects/\(projectId)/tasks", method: .POST)
    }

    /// A JSON Merge Patch: the server changes only the fields in the body and
    /// keeps the rest, and `null` clears a field (#292). The `PUT` on the same
    /// path replaces the whole task and wipes anything left out, which is why
    /// the app never uses it. Needs Vikunja 2.5.0: 2.4.0 answers 422 for any
    /// task with a subscription.
    static func updateTask(id: Int64) -> Endpoint {
        Endpoint(api: "/tasks/\(id)", method: .PATCH)
    }

    static func deleteTask(id: Int64) -> Endpoint {
        Endpoint(api: "/tasks/\(id)", method: .DELETE)
    }

    static func task(id: Int64) -> Endpoint {
        Endpoint(api: "/tasks/\(id)")
    }

    /// Copies a task into the same project (#22). The server copies the
    /// fields, labels, reminders and attachments, links the copy back with a
    /// `copiedfrom` relation, and answers `{duplicated_task}`. That embedded
    /// task comes back without its labels, so the caller reads it again.
    static func duplicateTask(id: Int64) -> Endpoint {
        Endpoint(api: "/tasks/\(id)/duplicate", method: .POST)
    }

    // MARK: - Task Comments (#2)

    /// A task's comments, oldest first. Paginated.
    static func taskComments(taskId: Int64, page: Int = 1, perPage: Int = 50) -> Endpoint {
        Endpoint(api: "/tasks/\(taskId)/comments", queryItems: [
            URLQueryItem(name: "page", value: "\(page)"),
            URLQueryItem(name: "per_page", value: "\(perPage)"),
        ])
    }

    /// Body `{comment}`, HTML. The server sets the author.
    static func createTaskComment(taskId: Int64) -> Endpoint {
        Endpoint(api: "/tasks/\(taskId)/comments", method: .POST)
    }

    /// Body `{comment}`. Only the author may change a comment.
    static func updateTaskComment(taskId: Int64, commentId: Int64) -> Endpoint {
        Endpoint(api: "/tasks/\(taskId)/comments/\(commentId)", method: .PATCH)
    }

    static func deleteTaskComment(taskId: Int64, commentId: Int64) -> Endpoint {
        Endpoint(api: "/tasks/\(taskId)/comments/\(commentId)", method: .DELETE)
    }

    // MARK: - Task Relations

    /// Creates a relation between two tasks, with a body of
    /// `{ "other_task_id": <id>, "relation_kind": "<kind>" }`.
    /// The inverse relation (e.g. `parenttask` on the other task when creating
    /// a `subtask`) is created server-side automatically.
    static func createTaskRelation(taskId: Int64) -> Endpoint {
        Endpoint(api: "/tasks/\(taskId)/relations", method: .POST)
    }

    /// Removes a relation; the server also removes the inverse relation from
    /// the other task.
    static func deleteTaskRelation(taskId: Int64, relationKind: String, otherTaskId: Int64) -> Endpoint {
        Endpoint(api: "/tasks/\(taskId)/relations/\(relationKind)/\(otherTaskId)", method: .DELETE)
    }

    // MARK: - Task Assignees

    /// Replaces every assignee of a task in one call. Body:
    /// `{ "assignees": [{ "id": <userId> }] }`; an empty list unassigns all.
    /// Vikunja answers 7003 when a user cannot see the task's project.
    static func setTaskAssignees(taskId: Int64) -> Endpoint {
        Endpoint(api: "/tasks/\(taskId)/assignees/bulk", method: .PUT)
    }

    // MARK: - Labels

    static func labels(page: Int = 1, perPage: Int = 50) -> Endpoint {
        Endpoint(api: "/labels", queryItems: [
            URLQueryItem(name: "page", value: "\(page)"),
            URLQueryItem(name: "per_page", value: "\(perPage)"),
        ])
    }

    static func createLabel() -> Endpoint {
        Endpoint(api: "/labels", method: .POST)
    }

    /// Associates a label with a task. Body: `{ "label_id": <id> }`.
    static func addLabelToTask(taskId: Int64) -> Endpoint {
        Endpoint(api: "/tasks/\(taskId)/labels", method: .POST)
    }

    /// Removes a label association from a task.
    static func removeLabelFromTask(taskId: Int64, labelId: Int64) -> Endpoint {
        Endpoint(api: "/tasks/\(taskId)/labels/\(labelId)", method: .DELETE)
    }

    // MARK: - Notifications

    static func notifications(page: Int = 1) -> Endpoint {
        Endpoint(api: "/notifications", queryItems: [
            URLQueryItem(name: "page", value: "\(page)"),
        ])
    }

    static func markNotificationRead(id: Int64) -> Endpoint {
        Endpoint(api: "/notifications/\(id)", method: .PUT)
    }

    static let markAllNotificationsRead = Endpoint(api: "/notifications", method: .POST)

    // MARK: - Task Position

    static func updateTaskPosition(taskId: Int64) -> Endpoint {
        Endpoint(api: "/tasks/\(taskId)/position", method: .PUT)
    }
}
