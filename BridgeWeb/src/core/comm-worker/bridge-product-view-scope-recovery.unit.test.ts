import { expect, test } from 'vitest';

import { createBridgeProductDeferred } from './bridge-product-async-queue.js';
import { BridgeProductControlRequestError } from './bridge-product-control-request-error.js';
import type { BridgeProductControlMux } from './bridge-product-session-authority.js';
import type {
	ViewResnapshotAdmissionProps,
	ViewScopeAdmissionProps,
} from './bridge-product-view-control-admission.js';
import { createTestViewScopeOwner } from './bridge-product-view-scope-owner.test-support.js';

type ScopeAccepted = Awaited<ReturnType<BridgeProductControlMux['setViewScope']>>;
type ResnapshotAccepted = Awaited<ReturnType<BridgeProductControlMux['resnapshotView']>>;

const initialScope = {
	changeFilter: { kind: 'none' },
	interests: [],
	kind: 'file',
	pathScope: [],
} as const;

function acceptedScope(request: ViewScopeAdmissionProps): ScopeAccepted {
	return {
		...request,
		kind: 'subscription.scopeAccepted',
		paneSessionId: 'pane-session-1',
		requestId: 'scope-request-1',
		requestSequence: request.scopeRevision,
		wireVersion: 2,
		workerInstanceId: 'worker-instance-1',
	};
}

function acceptedResnapshot(request: ViewResnapshotAdmissionProps): ResnapshotAccepted {
	return {
		...request,
		kind: 'subscription.resnapshotAccepted',
		paneSessionId: 'pane-session-1',
		requestId: 'resnapshot-request-1',
		requestSequence: request.scopeRevision + 1,
		wireVersion: 2,
		workerInstanceId: 'worker-instance-1',
	};
}

function createRecoverySubject(
	admitScope: (request: ViewScopeAdmissionProps) => Promise<ScopeAccepted>,
): {
	readonly owner: ReturnType<typeof createTestViewScopeOwner>;
	readonly scopeAdmissions: ViewScopeAdmissionProps[];
	readonly resnapshotAdmissions: ViewResnapshotAdmissionProps[];
} {
	const scopeAdmissions: ViewScopeAdmissionProps[] = [];
	const resnapshotAdmissions: ViewResnapshotAdmissionProps[] = [];
	const owner = createTestViewScopeOwner({
		controlMux: {
			setViewScope: (request: ViewScopeAdmissionProps): Promise<ScopeAccepted> => {
				scopeAdmissions.push(request);
				return admitScope(request);
			},
			resnapshotView: async (
				request: ViewResnapshotAdmissionProps,
			): Promise<ResnapshotAccepted> => {
				resnapshotAdmissions.push(request);
				return acceptedResnapshot(request);
			},
		},
		createIdentifier: (): string => 'view-identity',
		maximumConsecutiveResnapshots: 3,
	});
	owner.register({
		scope: initialScope,
		subscriptionId: 'file-subscription',
		subscriptionKind: 'file.metadata',
	});
	return { owner, scopeAdmissions, resnapshotAdmissions };
}

test('physical recovery waits for current File E4 before issuing its exact E5', async () => {
	const pendingScope = createBridgeProductDeferred<ScopeAccepted>();
	const { owner, scopeAdmissions, resnapshotAdmissions } = createRecoverySubject((request) => {
		return request.scopeRevision === 2
			? pendingScope.promise
			: Promise.resolve(acceptedScope(request));
	});
	await owner.setScope({ scope: initialScope, subscriptionId: 'file-subscription' });
	const update = owner.setScope({
		scope: { ...initialScope, pathScope: ['src/current.ts'] },
		subscriptionId: 'file-subscription',
	});
	const heldRequest = scopeAdmissions.find((request) => request.scopeRevision === 2);
	if (heldRequest === undefined) throw new Error('Current E4 was not submitted.');
	const recovery = owner.resnapshot('file-subscription');
	try {
		// An E5 for desired revision 2 before native accepts E4 is the product race.
		expect(resnapshotAdmissions).toHaveLength(0);
		pendingScope.resolve(acceptedScope(heldRequest));
		expect(await update).toEqual({ kind: 'accepted', scopeRevision: 2 });
		await recovery;
		expect(resnapshotAdmissions.map((request) => request.scopeRevision)).toEqual([2]);
	} finally {
		pendingScope.resolve(acceptedScope(heldRequest));
		await Promise.allSettled([update, recovery]);
		owner.retire('file-subscription');
	}
});

test('recovery follows the newer E4 when its held predecessor is superseded', async () => {
	const pendingScope = createBridgeProductDeferred<ScopeAccepted>();
	const { owner, resnapshotAdmissions } = createRecoverySubject((request) => {
		if (request.scopeRevision !== 2) return Promise.resolve(acceptedScope(request));
		request.signal?.addEventListener(
			'abort',
			(): void => pendingScope.reject(new Error('Older scope was superseded.')),
			{ once: true },
		);
		return pendingScope.promise;
	});
	await owner.setScope({ scope: initialScope, subscriptionId: 'file-subscription' });
	const older = owner.setScope({
		scope: { ...initialScope, pathScope: ['src/older.ts'] },
		subscriptionId: 'file-subscription',
	});
	const recovery = owner.resnapshot('file-subscription');
	try {
		expect(resnapshotAdmissions).toHaveLength(0);
		const newer = owner.setScope({
			scope: { ...initialScope, pathScope: ['src/current.ts'] },
			subscriptionId: 'file-subscription',
		});
		expect(await older).toEqual({ kind: 'cancelled' });
		expect(await newer).toEqual({ kind: 'accepted', scopeRevision: 3 });
		await recovery;
		expect(resnapshotAdmissions.map((request) => request.scopeRevision)).toEqual([3]);
	} finally {
		owner.retire('file-subscription');
		pendingScope.reject(new Error('Test cleanup retired the held scope.'));
		await Promise.allSettled([older, recovery]);
	}
});

test('retirement ends recovery awaiting a current E4 without issuing E5', async () => {
	const pendingScope = createBridgeProductDeferred<ScopeAccepted>();
	const { owner, resnapshotAdmissions } = createRecoverySubject((request) => {
		if (request.scopeRevision !== 2) return Promise.resolve(acceptedScope(request));
		request.signal?.addEventListener(
			'abort',
			(): void => pendingScope.reject(new Error('Retired scope admission.')),
			{ once: true },
		);
		return pendingScope.promise;
	});
	await owner.setScope({ scope: initialScope, subscriptionId: 'file-subscription' });
	const pending = owner.setScope({
		scope: { ...initialScope, pathScope: ['src/current.ts'] },
		subscriptionId: 'file-subscription',
	});
	const recovery = owner.resnapshot('file-subscription');
	try {
		expect(resnapshotAdmissions).toHaveLength(0);
		owner.retire('file-subscription');
		expect(await pending).toEqual({ kind: 'cancelled' });
		await recovery;
		expect(resnapshotAdmissions).toHaveLength(0);
	} finally {
		owner.retire('file-subscription');
		pendingScope.reject(new Error('Test cleanup retired the held scope.'));
		await Promise.allSettled([pending, recovery]);
	}
});

test('a still-current E4 refusal remains a failure and cannot authorize E5', async () => {
	const pendingScope = createBridgeProductDeferred<ScopeAccepted>();
	const { owner, resnapshotAdmissions } = createRecoverySubject((request) =>
		request.scopeRevision === 2 ? pendingScope.promise : Promise.resolve(acceptedScope(request)),
	);
	await owner.setScope({ scope: initialScope, subscriptionId: 'file-subscription' });
	const pending = owner.setScope({
		scope: { ...initialScope, pathScope: ['src/current.ts'] },
		subscriptionId: 'file-subscription',
	});
	const recovery = owner.resnapshot('file-subscription');
	const refusal = new BridgeProductControlRequestError({
		code: 'superseded',
		message: 'Native rejected the still-current E4.',
		retryAfterMilliseconds: null,
		retryable: false,
	});
	try {
		expect(resnapshotAdmissions).toHaveLength(0);
		pendingScope.reject(refusal);
		await expect(pending).rejects.toBe(refusal);
		await expect(recovery).rejects.toBe(refusal);
		await expect(owner.resnapshot('file-subscription')).rejects.toBe(refusal);
		expect(resnapshotAdmissions).toHaveLength(0);
	} finally {
		pendingScope.reject(refusal);
		owner.retire('file-subscription');
		await Promise.allSettled([pending, recovery]);
	}
});

test('an aborted current E4 is re-admitted before recovery E5', async () => {
	const pendingScope = createBridgeProductDeferred<ScopeAccepted>();
	const { owner, scopeAdmissions, resnapshotAdmissions } = createRecoverySubject((request) =>
		request.scopeRevision === 2 ? pendingScope.promise : Promise.resolve(acceptedScope(request)),
	);
	await owner.setScope({ scope: initialScope, subscriptionId: 'file-subscription' });
	const abort = new AbortController();
	const pending = owner.setScope({
		scope: { ...initialScope, pathScope: ['src/current.ts'] },
		signal: abort.signal,
		subscriptionId: 'file-subscription',
	});
	const uncertain = scopeAdmissions.find((request) => request.scopeRevision === 2);
	if (uncertain === undefined) throw new Error('Aborted E4 was not submitted.');
	try {
		abort.abort();
		// A native success arriving after caller abort is still unknown to W2.
		pendingScope.resolve(acceptedScope(uncertain));
		expect(await pending).toEqual({ kind: 'cancelled' });
		await owner.resnapshot('file-subscription');
		expect(scopeAdmissions.map((request) => request.scopeRevision)).toEqual([1, 2, 3]);
		expect(resnapshotAdmissions.map((request) => request.scopeRevision)).toEqual([3]);
	} finally {
		pendingScope.resolve(acceptedScope(uncertain));
		owner.retire('file-subscription');
		await Promise.allSettled([pending]);
	}
});
