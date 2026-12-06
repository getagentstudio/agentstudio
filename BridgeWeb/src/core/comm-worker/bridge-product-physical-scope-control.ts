import { BridgeProductControlRequestError } from './bridge-product-control-request-error.js';
import type { BridgeProductControlMux } from './bridge-product-session-authority.js';
import type {
	ViewResnapshotAdmissionProps,
	ViewScopeAdmissionProps,
} from './bridge-product-view-control-admission.js';

/** W2 still receives scope changes immediately; native E4 waits for the accepted physical stream. */
export function createPhysicalMetadataScopeControlMux(props: {
	readonly controlMux: Pick<BridgeProductControlMux, 'resnapshotView' | 'setViewScope'>;
	readonly readPhysicalReadiness: () => {
		readonly fromRecovery: boolean;
		readonly recovering: boolean;
		readonly ready: Promise<void> | null;
	};
}): Pick<BridgeProductControlMux, 'resnapshotView' | 'setViewScope'> {
	return {
		resnapshotView: (
			request: ViewResnapshotAdmissionProps,
		): ReturnType<BridgeProductControlMux['resnapshotView']> =>
			props.controlMux.resnapshotView(request),
		setViewScope: async (
			request: ViewScopeAdmissionProps,
		): ReturnType<BridgeProductControlMux['setViewScope']> => {
			const physical = props.readPhysicalReadiness();
			if (physical.recovering) {
				if (physical.ready === null)
					throw new Error('Physical metadata stream unavailable during recovery.');
				await physical.ready;
			}
			request.signal?.throwIfAborted();
			const submittedPhysical = props.readPhysicalReadiness();
			try {
				return await props.controlMux.setViewScope(request);
			} catch (error) {
				request.signal?.throwIfAborted();
				const replacement = props.readPhysicalReadiness();
				if (
					!(error instanceof BridgeProductControlRequestError) ||
					error.outcome !== 'refused' ||
					error.code !== 'resync_required' ||
					!replacement.fromRecovery ||
					submittedPhysical.ready === null ||
					replacement.ready === null ||
					replacement.ready === submittedPhysical.ready
				)
					throw error;
				// A separate full-recovery promise identifies the replacement stream even after acceptance.
				await replacement.ready;
				request.signal?.throwIfAborted();
				if (props.readPhysicalReadiness().ready !== replacement.ready) throw error;
				// The refused operation did not accept E4; the mux assigns a fresh native identity.
				return props.controlMux.setViewScope(request);
			}
		},
	};
}
