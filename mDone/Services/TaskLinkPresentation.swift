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
    private var rejection: TaskLinkFailure?

    @discardableResult
    func receive(_ url: URL, serverURL: String?) -> Bool {
        guard TaskLinkRouter.handles(url) else { return false }
        clearPending()
        rejection = nil

        if !presented.isEmpty {
            // Report bad links on the current sheet, before asking it to close.
            guard let link = try? TaskDeepLink(url: url) else {
                rejection = .invalidLink
                return true
            }
            if let serverURL, !link.matches(serverURL: serverURL) {
                rejection = .wrongServer
                return true
            }
        }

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
        dismissRejection(in: id)
        presented.removeAll { $0 == id }
        openIfReady()
    }

    func request(for id: UUID) -> UUID? {
        presented.last == id ? pendingID : nil
    }

    func keepEditing(in id: UUID) {
        guard request(for: id) != nil else { return }
        clearPending()
    }

    func rejection(for id: UUID) -> TaskLinkFailure? {
        presented.last == id ? rejection : nil
    }

    func dismissRejection(in id: UUID) {
        if presented.last == id {
            rejection = nil
        }
    }

    func resetPresentations() {
        presented.removeAll()
        rejection = nil
        openIfReady()
    }

    private func openIfReady() {
        guard presented.isEmpty, let pending else { return }
        clearPending()
        router.receive(pending)
    }

    private func clearPending() {
        pending = nil
        pendingID = nil
    }
}
