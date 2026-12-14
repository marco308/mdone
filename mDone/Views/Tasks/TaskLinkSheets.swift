import SwiftUI

enum TaskLinkDismissal {
    case close
    case confirm
    case byEditor
}

private struct TaskLinkModalContext {
    let presentation: TaskLinkPresentation
    let id: UUID
    let close: () -> Void

    @MainActor var request: UUID? {
        presentation.request(for: id)
    }
}

private extension EnvironmentValues {
    @Entry var taskLinkModal: TaskLinkModalContext? = nil
}

private struct TaskLinkDismissalModifier: ViewModifier {
    @Environment(\.taskLinkModal) private var modal
    @State private var showConfirmation = false
    let hasDraft: Bool

    func body(content: Content) -> some View {
        content
            .onChange(of: modal?.request, initial: true) { _, request in
                guard request != nil else {
                    showConfirmation = false
                    return
                }
                if hasDraft {
                    showConfirmation = true
                } else {
                    modal?.close()
                }
            }
            .alert("Open linked task?", isPresented: $showConfirmation) {
                Button("Keep editing", role: .cancel) {
                    if let modal {
                        modal.presentation.keepEditing(in: modal.id)
                    }
                }
                Button("Discard and open", role: .destructive) {
                    modal?.close()
                }
            } message: {
                Text("Your unsaved changes will be lost if you open the linked task.")
            }
    }
}

private struct TaskLinkModal<Content: View>: View {
    @Environment(TaskLinkPresentation.self) private var presentation: TaskLinkPresentation?
    let id: UUID
    let dismissal: TaskLinkDismissal
    let close: () -> Void
    let content: Content

    var body: some View {
        Group {
            switch dismissal {
            case .close:
                content.prepareForTaskLink(hasDraft: false)
            case .confirm:
                content.prepareForTaskLink(hasDraft: true)
            case .byEditor:
                content
            }
        }
        .environment(\.taskLinkModal, presentation.map { TaskLinkModalContext(presentation: $0, id: id, close: close) })
        .onAppear { presentation?.didPresent(id) }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let presentation, let rejection = presentation.rejection(for: id) {
                HStack {
                    Text(rejection.localizedDescription)
                        .font(.subheadline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("OK") { presentation.dismissRejection(in: id) }
                }
                .padding()
                .background(.regularMaterial)
            }
        }
    }
}

private struct TaskLinkSheet<Sheet: View>: ViewModifier {
    @Environment(TaskLinkPresentation.self) private var presentation: TaskLinkPresentation?
    @State private var id = UUID()
    @Binding var isPresented: Bool
    let dismissal: TaskLinkDismissal
    let sheet: () -> Sheet

    func body(content: Content) -> some View {
        content.sheet(
            isPresented: $isPresented,
            onDismiss: { presentation?.didDismiss(id) },
            content: { TaskLinkModal(id: id, dismissal: dismissal, close: { isPresented = false }, content: sheet()) }
        )
    }
}

private struct TaskLinkItemSheet<Item: Identifiable, Sheet: View>: ViewModifier {
    @Environment(TaskLinkPresentation.self) private var presentation: TaskLinkPresentation?
    @State private var id = UUID()
    @Binding var item: Item?
    let sheet: (Item) -> Sheet

    func body(content: Content) -> some View {
        content.sheet(
            item: $item,
            onDismiss: { presentation?.didDismiss(id) },
            content: { item in TaskLinkModal(
                id: id,
                dismissal: .confirm,
                close: { self.item = nil },
                content: sheet(item)
            ) }
        )
    }
}

#if os(iOS)
private struct TaskLinkCover<Cover: View>: ViewModifier {
    @Environment(TaskLinkPresentation.self) private var presentation: TaskLinkPresentation?
    @State private var id = UUID()
    @Binding var isPresented: Bool
    let cover: () -> Cover

    func body(content: Content) -> some View {
        content.fullScreenCover(
            isPresented: $isPresented,
            onDismiss: { presentation?.didDismiss(id) },
            content: { TaskLinkModal(id: id, dismissal: .close, close: { isPresented = false }, content: cover()) }
        )
    }
}
#endif

private struct LinkedTaskSheet: ViewModifier {
    @Environment(TaskLinkPresentation.self) private var presentation: TaskLinkPresentation?
    @Environment(AppState.self) private var appState

    func body(content: Content) -> some View {
        if let router = presentation?.router {
            content.taskLinkSheet(isPresented: Binding(
                get: { router.isPresented && appState.isAuthenticated },
                set: {
                    if !$0, appState.isAuthenticated {
                        router.dismiss()
                    }
                }
            ), dismissal: .byEditor) {
                LinkedTaskView(router: router)
            }
        } else {
            content
        }
    }
}

extension View {
    func taskLinkSheet(
        isPresented: Binding<Bool>,
        dismissal: TaskLinkDismissal,
        @ViewBuilder content: @escaping () -> some View
    ) -> some View {
        modifier(TaskLinkSheet(isPresented: isPresented, dismissal: dismissal, sheet: content))
    }

    func taskLinkSheet<Item: Identifiable>(
        item: Binding<Item?>,
        @ViewBuilder content: @escaping (Item) -> some View
    ) -> some View {
        modifier(TaskLinkItemSheet(item: item, sheet: content))
    }

    #if os(iOS)
    func taskLinkCover(
        isPresented: Binding<Bool>,
        @ViewBuilder content: @escaping () -> some View
    ) -> some View {
        modifier(TaskLinkCover(isPresented: isPresented, cover: content))
    }
    #endif

    func prepareForTaskLink(hasDraft: Bool) -> some View {
        modifier(TaskLinkDismissalModifier(hasDraft: hasDraft))
    }

    func linkedTaskSheet() -> some View {
        modifier(LinkedTaskSheet())
    }
}
