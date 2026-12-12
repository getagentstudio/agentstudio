import Foundation
import Synchronization

final class PaneContextNativeLeaseAdmission: Sendable {
    private let accepting = Mutex(true)
    var isAccepting: Bool { accepting.withLock { $0 } }
    func close() { accepting.withLock { $0 = false } }
}

/// One attached native callback. It receives a decision only for its exact key.
struct PaneContextNativeDecisionWaiter: Sendable {
    let key: NativeRequestKey
    let continuation: AsyncStream<NativeRequestDecision>.Continuation
}

final class PaneContextNativeSnapshotSubscriber: Sendable {
    let continuation: AsyncStream<NativeRequestSnapshotOutcome>.Continuation
    private let ended = Mutex(false)

    init(continuation: AsyncStream<NativeRequestSnapshotOutcome>.Continuation) {
        self.continuation = continuation
    }

    var isEnded: Bool { ended.withLock { $0 } }
    func didEnd() { ended.withLock { $0 = true } }
}

/// Latest-state delivery for one subscriber. A snapshot older than the newest one already admitted is
/// discarded, so a held initial read cannot overwrite a newer committed write; equal outcomes are suppressed.
struct PaneContextNativeSnapshotDelivery: Sendable {
    let subscriber: PaneContextNativeSnapshotSubscriber
    private var newestRevision: UInt64?
    private var lastOutcome: NativeRequestSnapshotOutcome?

    init(subscriber: PaneContextNativeSnapshotSubscriber) {
        self.subscriber = subscriber
    }

    /// Records the outcome and reports whether the subscriber must see it.
    mutating func admit(_ outcome: NativeRequestSnapshotOutcome) -> Bool {
        switch outcome {
        case .unavailable:
            guard lastOutcome != outcome else { return false }
            lastOutcome = outcome
            return true
        case .available(let snapshot):
            let previous: NativeRequestsSnapshot?
            if case .available(let last) = lastOutcome { previous = last } else { previous = nil }
            if let newestRevision {
                if snapshot.revision < newestRevision { return false }
                // After an unavailable outcome the same committed revision restores the view.
                if snapshot.revision == newestRevision, previous != nil { return false }
            }
            newestRevision = snapshot.revision
            lastOutcome = outcome
            return previous?.pending != snapshot.pending
        }
    }
}
