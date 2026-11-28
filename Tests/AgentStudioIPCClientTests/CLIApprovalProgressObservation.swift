import AgentStudioIPCTransport
import AgentStudioProgrammaticControl
import AgentStudioTestHarness
import Darwin
import Foundation
import Synchronization

/// Keeps the reply behind the real stderr sink. Once the pending frame has
/// been read, an empty next receive closes the observation if the sink did not
/// run. That gives a buffering regression an exit without a timed wait.
final class CLIApprovalProgressObservation: CallDeadlineTiming, Sendable {
    enum Outcome: Equatable, Sendable {
        case reportedBeforeFinalReply
        case awaitingFinalReplyBeforeReporting
        case cliExitedBeforeReporting(Int32)
    }

    private enum Phase: Equatable, Sendable {
        case awaitingPendingFrame
        case pendingFrameWritten
        case pendingFrameReadable
        case settled(Outcome)
    }

    private let expected: IPCActionApprovalPending
    private let finalReply: HeldStep<Void>
    private let phase = Mutex(Phase.awaitingPendingFrame)
    private let fixedInstant = ContinuousClock.now

    init(expected: IPCActionApprovalPending) {
        self.expected = expected
        finalReply = HeldStep("CLI pending approval stderr before final reply (\(expected.requestId))")
    }

    func sendPendingAndHoldFinalReply(_ frame: Data, connection: UnixSocketConnection) throws {
        // The server has received the action request, so the CLI has already
        // consumed the authentication response before this phase starts.
        // Publish once the whole small frame is queued. The readiness seam
        // cannot judge exhaustion between fragments of this single write.
        try phase.withLock { phase in
            guard phase == .awaitingPendingFrame else { throw CancellationError() }
            try connection.send(frame)
            phase = .pendingFrameWritten
        }
        try finalReply.arriveBlocking(())
    }

    func recordStandardError(_ line: String) {
        guard line.contains(expected.requestId.uuidString), line.contains(expected.correlationId.uuidString),
            line.contains("\(expected.timeoutSeconds)s"),
            expected.workspaceId.map({ line.contains($0.uuidString) }) ?? true
        else { return }
        let releasesReply = phase.withLock { phase in
            guard phase == .pendingFrameReadable else { return false }
            phase = .settled(.reportedBeforeFinalReply)
            return true
        }
        if releasesReply { finalReply.release() }
    }

    func finish(exitCode: Int32) {
        phase.withLock { phase in
            guard case .settled = phase else {
                phase = .settled(.cliExitedBeforeReporting(exitCode))
                return
            }
        }
        finalReply.retire()
    }

    var outcome: Outcome? {
        phase.withLock {
            guard case .settled(let outcome) = $0 else { return nil }
            return outcome
        }
    }

    func now() -> ContinuousClock.Instant { fixedInstant }

    func waitForReadiness(fileDescriptor: Int32, events: Int16, timeout: Duration) throws -> CallDeadlineReadiness {
        let isReceive = events & Int16(POLLIN) != 0
        if isReceive, phase.withLock({ $0 == .pendingFrameReadable }) {
            // Pending is the only frame on this part of the exchange. A
            // partial read leaves bytes readable and remains a valid receive.
            var byte: UInt8 = 0
            // The actual CLI deadline transport already opened this descriptor nonblocking.
            let peek = Darwin.recv(fileDescriptor, &byte, 1, MSG_PEEK)
            if peek < 0 {
                let probeError = errno
                if probeError == EINTR { return .interrupted }
                guard probeError == EAGAIN || probeError == EWOULDBLOCK else {
                    throw UnixSocketTransportError(reason: .readinessFailed, errnoCode: probeError)
                }
                phase.withLock { $0 = .settled(.awaitingFinalReplyBeforeReporting) }
                throw MissingApprovalProgress()
            }
        }

        var descriptor = pollfd(fd: fileDescriptor, events: events, revents: 0)
        // This is the transport's blocking readiness seam on the CLI thread.
        // Socket teardown/readiness closes it independent of elapsed time.
        if Darwin.poll(&descriptor, 1, -1) < 0 {
            if errno == EINTR { return .interrupted }
            throw UnixSocketTransportError(reason: .readinessFailed, errnoCode: errno)
        }
        if isReceive, descriptor.revents & Int16(POLLIN) != 0 {
            phase.withLock { phase in
                if phase == .pendingFrameWritten { phase = .pendingFrameReadable }
            }
        }
        return .ready(descriptor.revents)
    }

    private struct MissingApprovalProgress: Error {}
}
