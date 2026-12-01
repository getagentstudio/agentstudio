package struct PaneContextDisplay: Sendable, Equatable {
    package let revision: PaneContextRevision
    package let agentTitle: String?
    package let agentLine: AgentLineDetail?
    package let own: PaneMessageCounts
    package let includingDrawers: PaneMessageCounts
    package let pullRequests: PullRequestSummaryDetail
    package let runtimeStatus: PaneRuntimeStatusPresentation?

    package var presentationTitle: String? { agentTitle ?? runtimeStatus?.title }

    package init(
        revision: PaneContextRevision, agentTitle: String?, agentLine: AgentLineDetail?,
        own: PaneMessageCounts, includingDrawers: PaneMessageCounts, pullRequests: PullRequestSummaryDetail,
        runtimeStatus: PaneRuntimeStatusPresentation? = nil
    ) {
        self.revision = revision
        self.agentTitle = agentTitle
        self.agentLine = agentLine
        self.own = own
        self.includingDrawers = includingDrawers
        self.pullRequests = pullRequests
        self.runtimeStatus = runtimeStatus
    }

    func withRuntimeStatus(_ status: PaneRuntimeStatusPresentation?) -> Self {
        Self(
            revision: revision, agentTitle: agentTitle, agentLine: agentLine, own: own,
            includingDrawers: includingDrawers, pullRequests: pullRequests, runtimeStatus: status)
    }

    static let empty = Self(
        revision: .init(0), agentTitle: nil, agentLine: nil, own: .zero, includingDrawers: .zero,
        pullRequests: .notApplicable)
}
