import { expect, test, vi } from 'vitest';

import { createBridgeProductDeferred } from './bridge-product-async-queue.js';
import { BridgeProductControlRequestError } from './bridge-product-control-request-error.js';
import { createPhysicalMetadataScopeControlMux } from './bridge-product-physical-scope-control.js';
import type { BridgeProductControlMux } from './bridge-product-session-authority.js';
import type { ViewScopeAdmissionProps } from './bridge-product-view-control-admission.js';

type ScopeAccepted = Awaited<ReturnType<BridgeProductControlMux['setViewScope']>>;

const scope = {
	changeFilter: { kind: 'none' },
	interests: [],
	kind: 'file',
	pathScope: ['src/current.ts'],
} as const;

function scopeRequest(signal?: AbortSignal): ViewScopeAdmissionProps {
	return {
		domain: 'default',
		handle: 'current-handle',
		incarnation: 'current-incarnation',
		scope,
		scopeRevision: 2,
		...(signal === undefined ? {} : { signal }),
		subscriptionId: 'file-subscription',
		subscriptionKind: 'file.metadata',
	};
}

function refusedScope(code: 'resync_required' | 'superseded'): BridgeProductControlRequestError {
	return new BridgeProductControlRequestError({
		code,
		message: `Native File E4 refused with ${code}.`,
		outcome: 'refused',
		retryAfterMilliseconds: null,
		retryable: true,
	});
}

function scopeControl(
	setViewScope: (request: ViewScopeAdmissionProps) => Promise<ScopeAccepted>,
): Pick<BridgeProductControlMux, 'resnapshotView' | 'setViewScope'> {
	return {
		resnapshotView: async (): Promise<never> => {
			throw new Error('Resnapshot is outside this scope-control test.');
		},
		setViewScope,
	};
}

test('a refused current E4 without a replacement physical recovery remains refused', async () => {
	const refusal = refusedScope('resync_required');
	const oldReady = Promise.resolve();
	const setViewScope = vi.fn(async (): Promise<ScopeAccepted> => {
		throw refusal;
	});
	const control = createPhysicalMetadataScopeControlMux({
		controlMux: scopeControl(setViewScope),
		readPhysicalReadiness: () => ({ fromRecovery: false, ready: oldReady, recovering: false }),
	});
	await expect(control.setViewScope(scopeRequest())).rejects.toBe(refusal);
	expect(setViewScope).toHaveBeenCalledTimes(1);
});

test.each([
	['direct admission rejection', 'resync_required', undefined],
	['different native refusal', 'superseded', 'refused'],
] as const)('%s does not re-admit across a replacement stream', async (_label, code, outcome) => {
	const refusal = new BridgeProductControlRequestError({
		code,
		message: 'Current File E4 was refused.',
		...(outcome === undefined ? {} : { outcome }),
		retryAfterMilliseconds: null,
		retryable: true,
	});
	const oldReady = Promise.resolve();
	const replacementReady = Promise.resolve();
	let physical = { fromRecovery: false, ready: oldReady, recovering: false };
	const setViewScope = vi.fn(async (): Promise<ScopeAccepted> => {
		physical = { fromRecovery: true, ready: replacementReady, recovering: false };
		throw refusal;
	});
	const control = createPhysicalMetadataScopeControlMux({
		controlMux: scopeControl(setViewScope),
		readPhysicalReadiness: () => physical,
	});
	await expect(control.setViewScope(scopeRequest())).rejects.toBe(refusal);
	expect(setViewScope).toHaveBeenCalledTimes(1);
});

test.each(['retirement', 'supersession'] as const)(
	'%s during a replacement physical wait prevents re-admission of the old E4',
	async () => {
		const firstResult = createBridgeProductDeferred<ScopeAccepted>();
		const replacementReady = createBridgeProductDeferred<void>();
		const replacementObserved = createBridgeProductDeferred<void>();
		const oldReady = Promise.resolve();
		let physical = { fromRecovery: false, ready: oldReady, recovering: false };
		const setViewScope = vi.fn((): Promise<ScopeAccepted> => firstResult.promise);
		const control = createPhysicalMetadataScopeControlMux({
			controlMux: scopeControl(setViewScope),
			readPhysicalReadiness: () => {
				if (physical.fromRecovery) replacementObserved.resolve();
				return physical;
			},
		});
		const cancellation = new AbortController();
		const pending = control.setViewScope(scopeRequest(cancellation.signal));
		const rejected = expect(pending).rejects.toMatchObject({ name: 'AbortError' });
		physical = { fromRecovery: true, ready: replacementReady.promise, recovering: true };
		firstResult.reject(refusedScope('resync_required'));
		try {
			await replacementObserved.promise;
			cancellation.abort();
			replacementReady.resolve();
			await rejected;
			expect(setViewScope).toHaveBeenCalledTimes(1);
		} finally {
			cancellation.abort();
			replacementReady.resolve();
			await pending.catch((): void => {});
		}
	},
);

test('a second refused E4 is surfaced after exactly one recovery re-admission', async () => {
	const firstResult = createBridgeProductDeferred<ScopeAccepted>();
	const oldReady = Promise.resolve();
	const replacementReady = Promise.resolve();
	let physical = { fromRecovery: false, ready: oldReady, recovering: false };
	const secondRefusal = refusedScope('resync_required');
	const setViewScope = vi.fn((_request: ViewScopeAdmissionProps): Promise<ScopeAccepted> => {
		return setViewScope.mock.calls.length === 1
			? firstResult.promise
			: Promise.reject(secondRefusal);
	});
	const control = createPhysicalMetadataScopeControlMux({
		controlMux: scopeControl(setViewScope),
		readPhysicalReadiness: () => physical,
	});
	const pending = control.setViewScope(scopeRequest());
	const rejected = expect(pending).rejects.toBe(secondRefusal);
	physical = { fromRecovery: true, ready: replacementReady, recovering: false };
	firstResult.reject(refusedScope('resync_required'));
	await rejected;
	expect(setViewScope).toHaveBeenCalledTimes(2);
	expect(setViewScope.mock.calls[1]?.[0]).toEqual(setViewScope.mock.calls[0]?.[0]);
});
