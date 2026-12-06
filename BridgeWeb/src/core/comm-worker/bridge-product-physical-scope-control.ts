import type { BridgeProductControlMux } from './bridge-product-session-authority.js';
import type {
	ViewResnapshotAdmissionProps,
	ViewScopeAdmissionProps,
} from './bridge-product-view-control-admission.js';

/** W2 still receives scope changes immediately; native E4 waits for the accepted physical stream. */
export function createPhysicalMetadataScopeControlMux(props: {
	readonly controlMux: Pick<BridgeProductControlMux, 'resnapshotView' | 'setViewScope'>;
	readonly readPhysicalReadiness: () => {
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
			return props.controlMux.setViewScope(request);
		},
	};
}
