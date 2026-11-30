import AgentStudioInfrastructure

@MainActor
package final class AgentApprovalPresentationAtom {
    private let revision = AtomRevision()
    private let prepared = AtomValue(initialValue: ApprovalsPopoverModel.empty, isContentEqual: ==)

    package var snapshot: ApprovalsPopoverModel { prepared.value }

    package init() {}

    package func apply(_ snapshot: ApprovalsPopoverModel) {
        let mutation = AtomMutationContext(aggregateRevision: revision)
        prepared.setValue(snapshot, mutation: mutation)
        mutation.commit()
    }
}
