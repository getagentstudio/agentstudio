import { BridgeProductControlRequestError } from './bridge-product-control-request-error.js';
import type { BridgeProductSubscriptionFrameSink } from './bridge-product-subscription-state.js';
import type { BridgeProductViewScopeOwner } from './bridge-product-view-scope-owner.js';

/** Native may lose a reconciled subscription before its replacement snapshot is admitted. */
export async function resnapshotRetainedView(props: {
	readonly owner: BridgeProductViewScopeOwner;
	readonly readSubscription: () => BridgeProductSubscriptionFrameSink | undefined;
	readonly subscriptionId: string;
}): Promise<void> {
	try {
		await props.owner.resnapshot(props.subscriptionId);
	} catch (error) {
		if (
			!(error instanceof BridgeProductControlRequestError) ||
			error.code !== 'unknown_subscription'
		)
			throw error;
		const subscription = props.readSubscription();
		if (subscription === undefined) return;
		const claim = subscription.reconciliationClaim();
		if (claim === null) return;
		// The existing per-surface reset opens a new E3 or publishes Retry.
		await subscription.applyReconciliation({
			disposition: 'reopenRequired',
			reason: 'native_missing',
			requiredWorkerDerivationEpoch: claim.workerDerivationEpoch,
			subscriptionId: claim.subscriptionId,
			subscriptionKind: claim.subscriptionKind,
		});
	}
}
