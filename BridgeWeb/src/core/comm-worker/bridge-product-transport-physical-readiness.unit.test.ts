import { afterEach, expect, test, vi } from 'vitest';

import { createBridgeProductDeferred } from './bridge-product-async-queue.js';
import { bridgeProductBatchFrameSchema } from './bridge-product-batch-wire-contracts.js';
import {
	bridgeProductAdmissionResponseSchema,
	bridgeProductOperationResultRequestSchema,
	bridgeProductOperationResultResponseSchema,
} from './bridge-product-operation-wire-contracts.js';
import {
	bridgeProductControlRequestSchema,
	type BridgeProductControlRequest,
} from './bridge-product-session-contracts.js';
import {
	createTransportHarness,
	disposeTransportHarnesses,
	metadataAccepted,
} from './test-fixtures/bridge-product-transport-metadata.test-support.js';
import {
	establishFileSubscription,
	observeSettlement,
	retainedResponse,
} from './test-fixtures/bridge-product-transport-recovery.test-support.js';

afterEach(async (): Promise<void> => {
	try {
		await disposeTransportHarnesses();
	} finally {
		vi.unstubAllGlobals();
	}
});

test('a refused pre-recovery File E4 joins replacement physical readiness and is readmitted once', async () => {
	const recoveryStatuses: string[] = [];
	const harness = createTransportHarness({
		onViewRecoveryStatus: (event): void => {
			recoveryStatuses.push(event.status);
		},
	});
	const installed = createBridgeProductDeferred<number>();
	const installedScopes: unknown[] = [];
	harness.transport.setBatchFrameSinks?.({
		install: async (installation): Promise<void> => {
			installedScopes.push(installation.begin.scope);
		},
		certifiedInstallCompleted: (begin): void => installed.resolve(begin.scopeRevision),
		receipt: (): void => {},
		resnapshot: (): void => {},
		resnapshotLatest: (): void => {},
	});
	const first = await establishFileSubscription(harness);
	const terminal = first.events.next().then(
		(): never => {
			throw new Error('File subscription ended during held E4 recovery.');
		},
		(error: unknown): never => {
			throw error;
		},
	);
	observeSettlement(terminal, (): void => {});
	const initial = await harness.transport.setViewScopeForSubscription?.({
		scope: { kind: 'file', changeFilter: { kind: 'none' }, interests: [], pathScope: [] },
		subscriptionId: first.subscription.subscriptionId,
	});
	if (initial?.kind !== 'accepted') throw new Error('Initial File E4 was not accepted.');
	const currentRevision = initial.scopeRevision + 1;
	const currentScope = {
		kind: 'file',
		changeFilter: { kind: 'none' },
		interests: [{ lane: 'foreground', paths: ['src/current.ts'] }],
		pathScope: ['src/current.ts'],
	} as const;
	const heldResult = createBridgeProductDeferred<Response>();
	const heldResultRequested = createBridgeProductDeferred<string>();
	const heldResync = createBridgeProductDeferred<Response>();
	let oldOperationId: string | null = null;
	harness.server.resyncHandler = (): Promise<Response> => heldResync.promise;
	vi.stubGlobal(
		'fetch',
		async (input: RequestInfo | URL, init?: RequestInit): Promise<Response> => {
			const url = input instanceof Request ? input.url : input instanceof URL ? input.href : input;
			if (url !== 'agentstudio://rpc/command') return harness.server.fetch(input, init);
			const body = init?.body;
			if (!ArrayBuffer.isView(body)) throw new Error('Missing binary control body.');
			const command: unknown = JSON.parse(new TextDecoder().decode(body));
			const control = bridgeProductControlRequestSchema.safeParse(command);
			if (
				control.success &&
				control.data.kind === 'subscription.setScope' &&
				control.data.subscriptionId === first.subscription.subscriptionId &&
				control.data.scopeRevision === currentRevision &&
				oldOperationId === null
			) {
				const response = await harness.server.fetch(input, init);
				const admission = bridgeProductAdmissionResponseSchema.parse(await response.clone().json());
				if (admission.kind !== 'operation.admitted')
					throw new Error('Current File E4 was not admitted.');
				oldOperationId = admission.operationId;
				return response;
			}
			const result = bridgeProductOperationResultRequestSchema.safeParse(command);
			if (result.success && result.data.operationId === oldOperationId) {
				heldResultRequested.resolve(result.data.operationId);
				return heldResult.promise;
			}
			return harness.server.fetch(input, init);
		},
	);
	const update = harness.transport.setViewScopeForSubscription?.({
		scope: currentScope,
		subscriptionId: first.subscription.subscriptionId,
	});
	if (update === undefined) throw new Error('Current File scope update is unavailable.');
	observeSettlement(update, (): void => {});
	const operationId = await Promise.race([heldResultRequested.promise, terminal]);
	harness.server.failMetadataReader(new Error('physical stream disconnected'));
	const resync = await Promise.race([
		harness.server.waitForControlKind('workerSession.resync'),
		terminal,
	]);
	if (resync.kind !== 'workerSession.resync') throw new Error('Expected a resync request.');
	let physicalAccepted = false;
	try {
		expect(resync.activeSubscriptions.map((claim) => claim.subscriptionId)).toContain(
			first.subscription.subscriptionId,
		);
		heldResult.resolve(
			new Response(
				JSON.stringify(
					bridgeProductOperationResultResponseSchema.parse({
						failureCode: 'resync_required',
						kind: 'operation.result',
						operationId,
						outcome: 'refused',
						result: null,
					}),
				),
			),
		);
		heldResync.resolve(retainedResponse(resync));
		const resumed = await Promise.race([harness.server.waitForMetadataStream(2), terminal]);
		if (resumed.resumeFromStreamSequence === null)
			throw new Error('Missing resumed stream cursor.');
		const oldScope = harness.server.controlRequests.find(
			(
				request,
			): request is Extract<BridgeProductControlRequest, { kind: 'subscription.setScope' }> =>
				request.kind === 'subscription.setScope' &&
				request.subscriptionId === first.subscription.subscriptionId &&
				request.scopeRevision === currentRevision,
		);
		if (oldScope === undefined) throw new Error('Missing admitted File E4.');
		expect(
			harness.server.controlRequests.filter(
				(request) =>
					request.kind === 'subscription.setScope' &&
					request.subscriptionId === first.subscription.subscriptionId &&
					request.scopeRevision === currentRevision,
			),
		).toHaveLength(1);
		harness.server.emitMetadata(
			metadataAccepted(resumed, resumed.resumeFromStreamSequence + 1, 'resumed'),
		);
		physicalAccepted = true;
		const retry = await Promise.race([
			harness.server.waitForControlRequestWhere(
				(request) =>
					request.kind === 'subscription.setScope' &&
					request.subscriptionId === first.subscription.subscriptionId &&
					request.scopeRevision === currentRevision &&
					request.requestId !== oldScope.requestId,
			),
			terminal,
		]);
		if (retry.kind !== 'subscription.setScope') throw new Error('Expected re-admitted File E4.');
		expect(retry.requestSequence).toBeGreaterThan(oldScope.requestSequence);
		expect(retry.scope).toEqual(oldScope.scope);
		expect(retry.handle).toBe(oldScope.handle);
		expect(retry.incarnation).toBe(oldScope.incarnation);
		expect(await Promise.race([update, terminal])).toEqual({
			kind: 'accepted',
			scopeRevision: currentRevision,
		});
		const resnapshot = await Promise.race([
			harness.server.waitForControlRequestWhere(
				(request) =>
					request.kind === 'subscription.resnapshot' &&
					request.subscriptionId === first.subscription.subscriptionId &&
					request.scopeRevision === currentRevision,
			),
			terminal,
		]);
		if (resnapshot.kind !== 'subscription.resnapshot') throw new Error('Expected File E5.');
		const identity = {
			batchId: 'current-file-after-refused-pre-recovery-scope',
			domain: resnapshot.domain,
			handle: resnapshot.handle,
			incarnation: resnapshot.incarnation,
			metadataStreamId: resumed.metadataStreamId,
			paneSessionId: resumed.paneSessionId,
			scopeRevision: resnapshot.scopeRevision,
			subscriptionId: resnapshot.subscriptionId,
			subscriptionKind: resnapshot.subscriptionKind,
			wireVersion: resumed.wireVersion,
			workerInstanceId: resumed.workerInstanceId,
		};
		harness.server.emitMetadata(
			bridgeProductBatchFrameSchema.parse({
				...identity,
				baseRevision: 0,
				kind: 'subscription.batchBegin',
				mode: 'snapshot',
				partCount: 0,
				scope: currentScope,
				snapshotCause: 'requested',
				streamSequence: resumed.resumeFromStreamSequence + 2,
				targetRevision: 1,
			}),
		);
		harness.server.emitMetadata(
			bridgeProductBatchFrameSchema.parse({
				...identity,
				coveredScope: currentScope,
				kind: 'subscription.batchComplete',
				streamSequence: resumed.resumeFromStreamSequence + 3,
			}),
		);
		expect(await Promise.race([installed.promise, terminal])).toBe(currentRevision);
		expect(installedScopes).toEqual([currentScope]);
		expect(recoveryStatuses).not.toContain('failedRetryable');
	} finally {
		if (!physicalAccepted) {
			heldResync.resolve(retainedResponse(resync));
		}
		heldResult.reject(new Error('Held File E4 result was not consumed.'));
		await Promise.allSettled([update]);
		harness.server.shutdown();
	}
});

test('a concurrent File scope waits for the replacement physical stream before E4 admission', async () => {
	const harness = createTransportHarness();
	const installed = createBridgeProductDeferred<number>();
	const installedScopes: unknown[] = [];
	harness.transport.setBatchFrameSinks?.({
		install: async (installation): Promise<void> => {
			installedScopes.push(installation.begin.scope);
		},
		certifiedInstallCompleted: (begin): void => installed.resolve(begin.scopeRevision),
		receipt: (): void => {},
		resnapshot: (): void => {},
		resnapshotLatest: (): void => {},
	});
	const first = await establishFileSubscription(harness);
	const terminal = first.events.next().then(
		(): never => {
			throw new Error('File subscription ended while physical recovery was held.');
		},
		(error: unknown): never => {
			throw error;
		},
	);
	observeSettlement(terminal, (): void => {});
	const initial = await harness.transport.setViewScopeForSubscription?.({
		scope: { kind: 'file', changeFilter: { kind: 'none' }, interests: [], pathScope: [] },
		subscriptionId: first.subscription.subscriptionId,
	});
	if (initial?.kind !== 'accepted') throw new Error('Initial File E4 was not accepted.');
	const setScope = vi.spyOn(harness.controlMux, 'setViewScope');
	const heldResync = createBridgeProductDeferred<Response>();
	harness.server.resyncHandler = (): Promise<Response> => heldResync.promise;
	harness.server.failMetadataReader(new Error('physical stream disconnected'));
	const resync = await Promise.race([
		harness.server.waitForControlKind('workerSession.resync'),
		terminal,
	]);
	if (resync.kind !== 'workerSession.resync')
		throw new Error('Expected the resync control request.');
	const currentScope = {
		kind: 'file',
		changeFilter: { kind: 'none' },
		interests: [{ lane: 'foreground', paths: ['src/current.ts'] }],
		pathScope: ['src/current.ts'],
	} as const;
	const update = harness.transport.setViewScopeForSubscription?.({
		scope: currentScope,
		subscriptionId: first.subscription.subscriptionId,
	});
	if (update === undefined) throw new Error('File scope update is unavailable.');
	observeSettlement(update, (): void => {});
	const beforeResync = setScope.mock.calls.length;
	heldResync.resolve(retainedResponse(resync));
	const resumed = await Promise.race([harness.server.waitForMetadataStream(2), terminal]);
	if (resumed.resumeFromStreamSequence === null) throw new Error('Missing resumed stream cursor.');
	let acceptedPhysicalStream = false;
	try {
		// The old path submits E4 while the replacement stream is still unopened.
		expect(beforeResync).toBe(0);
		expect(setScope).toHaveBeenCalledTimes(0);
		harness.server.emitMetadata(
			metadataAccepted(resumed, resumed.resumeFromStreamSequence + 1, 'resumed'),
		);
		acceptedPhysicalStream = true;
		const settlement = await Promise.race([update, terminal]);
		expect(settlement.kind).toBe('accepted');
		if (settlement.kind !== 'accepted') throw new Error('Current File E4 was not accepted.');
		const recovery = await Promise.race([
			harness.server.waitForControlKind('subscription.resnapshot'),
			terminal,
		]);
		if (recovery.kind !== 'subscription.resnapshot')
			throw new Error('Expected the retained File resnapshot.');
		expect(recovery.subscriptionId).toBe(first.subscription.subscriptionId);
		expect(recovery.scopeRevision).toBe(settlement.scopeRevision);
		const identity = {
			batchId: 'current-file-after-physical-recovery',
			domain: recovery.domain,
			handle: recovery.handle,
			incarnation: recovery.incarnation,
			metadataStreamId: resumed.metadataStreamId,
			paneSessionId: resumed.paneSessionId,
			scopeRevision: recovery.scopeRevision,
			subscriptionId: recovery.subscriptionId,
			subscriptionKind: recovery.subscriptionKind,
			wireVersion: resumed.wireVersion,
			workerInstanceId: resumed.workerInstanceId,
		};
		harness.server.emitMetadata(
			bridgeProductBatchFrameSchema.parse({
				...identity,
				baseRevision: 0,
				kind: 'subscription.batchBegin',
				mode: 'snapshot',
				partCount: 0,
				scope: currentScope,
				snapshotCause: 'requested',
				streamSequence: resumed.resumeFromStreamSequence + 2,
				targetRevision: 1,
			}),
		);
		harness.server.emitMetadata(
			bridgeProductBatchFrameSchema.parse({
				...identity,
				coveredScope: currentScope,
				kind: 'subscription.batchComplete',
				streamSequence: resumed.resumeFromStreamSequence + 3,
			}),
		);
		expect(await Promise.race([installed.promise, terminal])).toBe(settlement.scopeRevision);
		expect(installedScopes).toEqual([currentScope]);
	} finally {
		if (!acceptedPhysicalStream) {
			harness.server.emitMetadata(
				metadataAccepted(resumed, resumed.resumeFromStreamSequence + 1, 'resumed'),
			);
		}
		await Promise.allSettled([update]);
		setScope.mockRestore();
		harness.server.shutdown();
	}
});

test('a failed resync releases the held File E4 without submitting it', async () => {
	const harness = createTransportHarness();
	const first = await establishFileSubscription(harness);
	await harness.transport.setViewScopeForSubscription?.({
		scope: { kind: 'file', changeFilter: { kind: 'none' }, interests: [], pathScope: [] },
		subscriptionId: first.subscription.subscriptionId,
	});
	const setScope = vi.spyOn(harness.controlMux, 'setViewScope');
	const heldResync = createBridgeProductDeferred<Response>();
	harness.server.resyncHandler = (): Promise<Response> => heldResync.promise;
	harness.server.failMetadataReader(new Error('physical stream disconnected'));
	await harness.server.waitForControlKind('workerSession.resync');
	const update = harness.transport.setViewScopeForSubscription?.({
		scope: { kind: 'file', changeFilter: { kind: 'none' }, interests: [], pathScope: ['new'] },
		subscriptionId: first.subscription.subscriptionId,
	});
	if (update === undefined) throw new Error('File scope update is unavailable.');
	const outcome = update.then(
		(settlement): string => settlement.kind,
		(error: unknown): string =>
			error instanceof Error ? error.message : 'non-Error scope failure',
	);
	const failure = new Error('held resync failed');
	try {
		expect(setScope).toHaveBeenCalledTimes(0);
		heldResync.reject(failure);
		const settled = await outcome;
		expect(['cancelled', 'held resync failed']).toContain(settled);
		expect(setScope).toHaveBeenCalledTimes(0);
	} finally {
		heldResync.reject(failure);
		await outcome;
		setScope.mockRestore();
		harness.server.shutdown();
	}
});

test('a failed replacement stream releases the held File E4 without submitting it', async () => {
	const harness = createTransportHarness();
	const first = await establishFileSubscription(harness);
	await harness.transport.setViewScopeForSubscription?.({
		scope: { kind: 'file', changeFilter: { kind: 'none' }, interests: [], pathScope: [] },
		subscriptionId: first.subscription.subscriptionId,
	});
	const setScope = vi.spyOn(harness.controlMux, 'setViewScope');
	harness.server.failMetadataReader(new Error('physical stream disconnected'));
	const resumed = await harness.server.waitForMetadataStream(2);
	const update = harness.transport.setViewScopeForSubscription?.({
		scope: { kind: 'file', changeFilter: { kind: 'none' }, interests: [], pathScope: ['new'] },
		subscriptionId: first.subscription.subscriptionId,
	});
	if (update === undefined) throw new Error('File scope update is unavailable.');
	const outcome = update.then(
		(settlement): string => settlement.kind,
		(error: unknown): string =>
			error instanceof Error ? error.message : 'non-Error scope failure',
	);
	try {
		expect(resumed.resumeFromStreamSequence).not.toBeNull();
		expect(setScope).toHaveBeenCalledTimes(0);
		harness.server.failMetadataReader(new Error('replacement physical stream failed'));
		const settled = await outcome;
		expect(['cancelled', 'replacement physical stream failed']).toContain(settled);
		expect(setScope).toHaveBeenCalledTimes(0);
	} finally {
		await outcome;
		setScope.mockRestore();
		harness.server.shutdown();
	}
});

test('a superseded scope cannot submit its obsolete E4 after physical acceptance', async () => {
	const harness = createTransportHarness();
	const first = await establishFileSubscription(harness);
	await harness.transport.setViewScopeForSubscription?.({
		scope: { kind: 'file', changeFilter: { kind: 'none' }, interests: [], pathScope: [] },
		subscriptionId: first.subscription.subscriptionId,
	});
	const setScope = vi.spyOn(harness.controlMux, 'setViewScope');
	harness.server.failMetadataReader(new Error('physical stream disconnected'));
	const resumed = await harness.server.waitForMetadataStream(2);
	if (resumed.resumeFromStreamSequence === null) throw new Error('Missing resumed stream cursor.');
	const older = harness.transport.setViewScopeForSubscription?.({
		scope: { kind: 'file', changeFilter: { kind: 'none' }, interests: [], pathScope: ['older'] },
		subscriptionId: first.subscription.subscriptionId,
	});
	const newer = harness.transport.setViewScopeForSubscription?.({
		scope: { kind: 'file', changeFilter: { kind: 'none' }, interests: [], pathScope: ['newer'] },
		subscriptionId: first.subscription.subscriptionId,
	});
	if (older === undefined || newer === undefined)
		throw new Error('File scope update is unavailable.');
	try {
		expect(setScope).toHaveBeenCalledTimes(0);
		harness.server.emitMetadata(
			metadataAccepted(resumed, resumed.resumeFromStreamSequence + 1, 'resumed'),
		);
		expect(await older).toEqual({ kind: 'cancelled' });
		const current = await newer;
		expect(current.kind).toBe('accepted');
		expect(setScope).toHaveBeenCalledTimes(1);
		const admitted = setScope.mock.calls[0]?.[0];
		if (admitted?.scope.kind !== 'file') throw new Error('Expected a File scope admission.');
		expect(admitted.scope.pathScope).toEqual(['newer']);
	} finally {
		await Promise.allSettled([older, newer]);
		setScope.mockRestore();
		harness.server.shutdown();
	}
});
