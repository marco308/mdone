import Foundation
import Observation

/// Coordinates the sheets in one window. A queued link enters the router only
/// after the last sheet's onDismiss, so an editor stays intact while it asks
/// whether to leave and SwiftUI never has to present both sheets at once.
@MainActor @Observable
final class TaskLinkPresentation {
    let router = TaskLinkRouter()
    private var presented: [UUID] = []
    private var pending: URL?
    private var pendingID: UUID?

    @discardableResult
    func receive(_ url: URL) -> Bool {
        guard TaskLinkRouter.handles(url) else { return false }
        pending = url
        pendingID = UUID()
        openIfReady()
        return true
    }

    func didPresent(_ id: UUID) {
        if !presented.contains(id) {
            presented.append(id)
        }
    }

    func didDismiss(_ id: UUID) {
        presented.removeAll { $0 == id }
        openIfReady()
    }

    func request(for id: UUID) -> UUID? {
        presented.last == id ? pendingID : nil
    }

    func keepEditing(in id: UUID) {
        guard request(for: id) != nil else { return }
        pending = nil
        pendingID = nil
    }

    func resetPresentations() {
        presented.removeAll()
        openIfReady()
    }

    private func openIfReady() {
        guard presented.isEmpty, let pending else { return }
        self.pending = nil
        pendingID = nil
        router.receive(pending)
    }
}
