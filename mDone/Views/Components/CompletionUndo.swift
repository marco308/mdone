import SwiftUI

/// Undo for task completion on Mac and iPad (#325).
///
/// Each completion goes on the window's undo stack, so Edit > Undo and
/// Cmd+Z put the task back, several completions deep. The iPad also shows a
/// toast with an Undo button for a few seconds.
///
/// The iPhone is left out on purpose: it has its own shake-to-undo prompt
/// (#82), and registering with UIKit's undo manager there would add the
/// system's shake-to-undo alert on top of it.
private struct CompletionUndoModifier: ViewModifier {
    @Environment(AppState.self) private var appState
    @Environment(\.undoManager) private var undoManager
    #if os(iOS)
    @State private var toast: Toast?
    #endif

    /// The object an undo entry is registered against. `UndoManager` keeps
    /// only an unowned reference to its targets, so the entry's handler holds
    /// this strongly. It also lets the toast remove its own entry.
    private final class Entry {
        let task: VTask
        init(task: VTask) {
            self.task = task
        }
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: appState.lastCompletionEvent?.id) { _, _ in
                guard Self.isSupported, let event = appState.lastCompletionEvent else { return }
                let entry = Entry(task: event.task)
                register(entry)
                #if os(iOS)
                withAnimation(.snappy) {
                    toast = Toast(entry: entry)
                }
                #endif
            }
            #if os(iOS)
            .overlay(alignment: .bottom) {
                if let toast {
                    toastView(toast)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            // The toast only offers undo while its task is still the pending
            // undo target: once Cmd+Z or an untick has put the task back, or
            // a later completion has taken over, it goes.
            .onChange(of: appState.undoableCompletion?.id) { _, pendingId in
                guard let toast, toast.entry.task.id != pendingId else { return }
                withAnimation(.snappy) {
                    self.toast = nil
                }
            }
            .task(id: toast?.id) {
                guard toast != nil else { return }
                // Longer with VoiceOver on: reaching the button takes time.
                let seconds: UInt64 = UIAccessibility.isVoiceOverRunning ? 10 : 5
                try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
                guard !Task.isCancelled else { return }
                withAnimation(.snappy) {
                    toast = nil
                }
            }
            #endif
    }

    private static var isSupported: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        true
        #endif
    }

    private func register(_ entry: Entry) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: entry) { [appState, entry] _ in
            Task { await appState.undoCompletion(of: entry.task) }
        }
        undoManager.setActionName(String(localized: "Complete Task"))
    }

    #if os(iOS)
    private struct Toast: Identifiable {
        let id = UUID()
        let entry: Entry
    }

    private func toastView(_ toast: Toast) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .accessibilityHidden(true)
            Text("Completed \u{201C}\(toast.entry.task.title)\u{201D}")
                .lineLimit(1)
            Button("Undo") {
                // Take it off the undo stack too, so a later Cmd+Z doesn't
                // try to undo the same completion again.
                undoManager?.removeAllActions(withTarget: toast.entry)
                withAnimation(.snappy) {
                    self.toast = nil
                }
                Task { await appState.undoCompletion(of: toast.entry.task) }
            }
            .fontWeight(.semibold)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.15), radius: 10, y: 3)
        .padding(.horizontal, 24)
        // Clears the task list's quick-add bar, which sits along the bottom.
        .padding(.bottom, 80)
        .frame(maxWidth: 520)
    }
    #endif
}

extension View {
    /// Adds undo for task completion: the window's undo stack on Mac and
    /// iPad, plus a toast on iPad. Does nothing on iPhone.
    func completionUndo() -> some View {
        modifier(CompletionUndoModifier())
    }
}
