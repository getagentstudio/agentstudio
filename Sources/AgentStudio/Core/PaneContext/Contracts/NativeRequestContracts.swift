import Foundation

/// A provider's own request identity. Integer 0 and string "0" are distinct identities.
package enum NativeRequestIdentifier: Hashable, Sendable {
    case string(String)
    case integer(Int64)
    /// A native callback invocation's locally minted UUID, used only when upstream provides no request ID.
    case callback(UUID)
}

/// Exact native request identity. It never depends on body, cwd, focus, or pane.
package struct NativeRequestKey: Hashable, Sendable {
    package let connectionId: UUID
    package let provider: String
    package let conversationId: String
    package let requestId: NativeRequestIdentifier

    package init(connectionId: UUID, provider: String, conversationId: String, requestId: NativeRequestIdentifier) {
        self.connectionId = connectionId
        self.provider = provider
        self.conversationId = conversationId
        self.requestId = requestId
    }
}

/// Optional pane metadata. Core keeps it only when the pane is admitted and the binding is current.
package struct NativeRequestPaneAssociation: Equatable, Sendable {
    package let paneId: PaneId
    package let bindingGeneration: UUID

    package init(paneId: PaneId, bindingGeneration: UUID) {
        self.paneId = paneId
        self.bindingGeneration = bindingGeneration
    }
}

package struct NativeRequestDraft: Equatable, Sendable {
    package let key: NativeRequestKey
    package let body: String
    package let reason: AskReason
    package let form: AskForm
    package let paneAssociation: NativeRequestPaneAssociation?

    package init(
        key: NativeRequestKey, body: String, reason: AskReason, form: AskForm,
        paneAssociation: NativeRequestPaneAssociation? = nil
    ) {
        self.key = key
        self.body = body
        self.reason = reason
        self.form = form
        self.paneAssociation = paneAssociation
    }
}

/// `submitted` is an app answer candidate. Only the native provider's resolution makes a request resolved.
package enum NativeRequestState: Equatable, Sendable {
    case open
    case submitted(AskAnswerValue)
    case resolved
    case interrupted
}

package struct NativeRequestRecord: Equatable, Sendable {
    package let id: AgentMessageId
    package let key: NativeRequestKey
    package let body: String
    package let reason: AskReason
    package let form: AskForm
    package let paneAssociation: NativeRequestPaneAssociation?
    package let state: NativeRequestState
    package let createdAt: Date

    package init(
        id: AgentMessageId, key: NativeRequestKey, body: String, reason: AskReason, form: AskForm,
        paneAssociation: NativeRequestPaneAssociation?, state: NativeRequestState, createdAt: Date
    ) {
        self.id = id
        self.key = key
        self.body = body
        self.reason = reason
        self.form = form
        self.paneAssociation = paneAssociation
        self.state = state
        self.createdAt = createdAt
    }
}

package enum NativeRequestRefusal: Equatable, Sendable {
    case invalidInput
    case tooLarge(PaneContextLimitField)
    case conflict
    case retiredConnection
    case wrongConnection
    case alreadySubmitted
    /// Already resolved or interrupted.
    case notPending
    case notFound
    case invalidAnswer(AnswerInvalidity)
}

package enum NativeRequestMutationResult: Equatable, Sendable {
    case created(NativeRequestRecord)
    case existing(NativeRequestRecord)
    case changed(NativeRequestRecord)
    case refused(NativeRequestRefusal)
    case unavailable(StorageFailureSummary)
}

/// Lease outcome. Core does not authenticate the connection UUID; App admission does.
package enum NativeRequestConnectionResult: Equatable, Sendable {
    case active
    case retired
    case refused(NativeRequestRefusal)
    case unavailable(StorageFailureSummary)
}

/// What an attached native callback may await. It is not the history record's accepted-outcome claim.
package enum NativeRequestDecision: Equatable, Sendable {
    case answer(AskAnswerValue)
    case resolved
    case interrupted
    case unavailable(StorageFailureSummary)
}

/// Global pending view: open or submitted records ordered by createdAt, then id.
package struct NativeRequestsSnapshot: Equatable, Sendable {
    package let revision: UInt64
    package let pending: [NativeRequestRecord]

    package init(revision: UInt64, pending: [NativeRequestRecord]) {
        self.revision = revision
        self.pending = pending
    }
}

package enum NativeRequestSnapshotOutcome: Equatable, Sendable {
    case available(NativeRequestsSnapshot)
    case unavailable(StorageFailureSummary)
}
