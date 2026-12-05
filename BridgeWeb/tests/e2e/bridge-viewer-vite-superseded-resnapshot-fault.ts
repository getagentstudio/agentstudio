import type { ConsoleMessage, Page, Route } from 'playwright';

import { createBridgeProductDeferred } from '../../src/core/comm-worker/bridge-product-async-queue.js';
import { assertBridgeProductResponseCorrelation } from '../../src/core/comm-worker/bridge-product-control-response-correlation.js';
import {
	bridgeProductAdmissionResponseSchema,
	bridgeProductOperationResultAcknowledgementSchema,
	bridgeProductOperationResultAcknowledgedResponseSchema,
	bridgeProductOperationResultRequestSchema,
	bridgeProductOperationResultResponseSchema,
	type BridgeProductOperationResultResponse,
} from '../../src/core/comm-worker/bridge-product-operation-wire-contracts.js';
import { bridgeProductControlRequestSchema } from '../../src/core/comm-worker/bridge-product-session-contracts.js';
import {
	bridgeProductViewAcceptedResponseSchema,
	type BridgeProductViewResnapshotRequest,
	type BridgeProductViewScopeRequest,
} from '../../src/core/comm-worker/bridge-product-view-control-wire-contracts.js';

type ScopeStage = 'intermediate' | 'successor';

function requireViewAcceptance(props: {
	readonly request: BridgeProductViewScopeRequest | BridgeProductViewResnapshotRequest;
	readonly result: BridgeProductOperationResultResponse;
}): void {
	const accepted = bridgeProductViewAcceptedResponseSchema.parse(props.result.result);
	assertBridgeProductResponseCorrelation({ request: props.request, response: accepted });
	const expectedKind =
		props.request.kind === 'subscription.setScope'
			? 'subscription.scopeAccepted'
			: 'subscription.resnapshotAccepted';
	if (
		accepted.kind !== expectedKind ||
		accepted.scopeRevision !== props.request.scopeRevision ||
		accepted.subscriptionId !== props.request.subscriptionId ||
		accepted.subscriptionKind !== props.request.subscriptionKind ||
		accepted.handle !== props.request.handle ||
		accepted.incarnation !== props.request.incarnation ||
		accepted.domain !== props.request.domain
	)
		throw new Error('View acceptance does not match its admission');
}

/** A genuine stale-scope refusal already is the late outcome this fixture needs. */
export function prepareHeldResnapshotRefusal(props: {
	readonly operationId: string;
	readonly request: BridgeProductViewResnapshotRequest;
	readonly result: BridgeProductOperationResultResponse;
}): BridgeProductOperationResultResponse {
	if (props.result.operationId !== props.operationId)
		throw new Error('Old resnapshot result operation identity mismatch');
	if (props.result.outcome === 'refused' && props.result.failureCode === 'superseded')
		return props.result;
	if (props.result.outcome !== 'succeeded')
		throw new Error(
			`Native fixture operation failed: ${JSON.stringify({
				operationId: props.result.operationId,
				outcome: props.result.outcome,
				failureCode: props.result.failureCode,
				request: props.request,
			})}`,
		);
	requireViewAcceptance({ request: props.request, result: props.result });
	return bridgeProductOperationResultResponseSchema.parse({
		...props.result,
		failureCode: 'superseded',
		outcome: 'refused',
		result: null,
	});
}

/** Holds a correlated old result until a real newer scope settles; native execution is not held. */
export async function installSupersededResnapshotFault(
	page: Page,
	signal: AbortSignal,
	options: { readonly intermediateScopeOutcome?: 'cancelled' | 'superseded' } = {},
): Promise<{
	readonly arm: () => void;
	readonly held: Promise<BridgeProductViewResnapshotRequest>;
	readonly armScope: (stage: ScopeStage) => void;
	readonly newerScope: Promise<number>;
	readonly consumed: Promise<void>;
	readonly intermediate: { readonly held: Promise<number>; readonly settled: Promise<void> } | null;
	readonly release: () => void;
	readonly failedViews: () => readonly string[];
	readonly dispose: () => Promise<void>;
}> {
	const held = createBridgeProductDeferred<BridgeProductViewResnapshotRequest>();
	const newerScope = createBridgeProductDeferred<number>();
	const consumed = createBridgeProductDeferred<void>();
	const release = createBridgeProductDeferred<void>();
	const failure = createBridgeProductDeferred<never>();
	const intermediate =
		options.intermediateScopeOutcome === undefined
			? null
			: {
					outcome: options.intermediateScopeOutcome,
					held: createBridgeProductDeferred<number>(),
					settled: createBridgeProductDeferred<void>(),
				};
	let intermediateOperationId: string | null = null;
	void intermediate?.held.promise.catch((): void => {});
	void intermediate?.settled.promise.catch((): void => {});
	void held.promise.catch((): void => {});
	void newerScope.promise.catch((): void => {});
	void consumed.promise.catch((): void => {});
	void failure.promise.catch((): void => {});
	let armed = false;
	let oldAdmissionPending = false;
	let oldResultHeld = false;
	let scopeStage: ScopeStage | null = null;
	let intermediateAdmissionPending = false;
	let intermediateRevision: number | null = null;
	let older: {
		readonly operationId: string;
		readonly request: BridgeProductViewResnapshotRequest;
	} | null = null;
	const scopes = new Map<
		string,
		{ readonly request: BridgeProductViewScopeRequest; readonly stage: ScopeStage }
	>();
	let latestScopeRevision = -1;
	const pending = new Set<Promise<void>>();
	const failedViews: string[] = [];
	const failurePrefix = '__superseded_resnapshot_view_failed:';
	const observeFailure = (message: ConsoleMessage): void => {
		if (!message.text().startsWith(failurePrefix)) return;
		failedViews.push(message.text().slice(failurePrefix.length));
		failure.reject(new Error(`Metadata view failed during held resnapshot: ${message.text()}`));
	};
	page.on('console', observeFailure);
	await page.addInitScript((prefix: string): void => {
		const OriginalMessageChannel = window.MessageChannel;
		window.MessageChannel = class extends OriginalMessageChannel {
			constructor() {
				super();
				for (const port of [this.port1, this.port2]) {
					port.addEventListener('message', (event: MessageEvent<unknown>): void => {
						const message = event.data;
						if (typeof message !== 'object' || message === null) return;
						if (
							Object.getOwnPropertyDescriptor(message, 'kind')?.value !== 'viewRecoveryStatus' ||
							Object.getOwnPropertyDescriptor(message, 'status')?.value !== 'failedRetryable'
						)
							return;
						console.debug(
							prefix + JSON.stringify(Object.getOwnPropertyDescriptor(message, 'view')?.value),
						);
					});
				}
			}
		};
	}, failurePrefix);
	const retire = (): void => {
		release.resolve();
		failure.reject(
			new Error('Superseded resnapshot proof retired before its held result/newer scope'),
		);
	};
	page.once('close', retire);
	page.once('crash', retire);
	signal.addEventListener('abort', retire, { once: true });
	if (signal.aborted) retire();
	const intercept = async (route: Route): Promise<void> => {
		const body: unknown = route.request().postDataJSON();
		const acknowledgement = bridgeProductOperationResultAcknowledgementSchema.safeParse(body);
		if (acknowledgement.success && acknowledgement.data.operationId === older?.operationId) {
			const response = await route.fetch({ timeout: 0 });
			try {
				const accepted = bridgeProductOperationResultAcknowledgedResponseSchema.parse(
					await response.json(),
				);
				if (accepted.operationId !== acknowledgement.data.operationId)
					throw new Error('Old resnapshot result acknowledgement identity mismatch');
				await route.fulfill({ response });
				consumed.resolve();
			} finally {
				await response.dispose();
			}
			return;
		}
		const resultRequest = bridgeProductOperationResultRequestSchema.safeParse(body);
		if (resultRequest.success) {
			const target = older;
			const stagedScope = scopes.get(resultRequest.data.operationId);
			const scope = stagedScope?.request;
			if (target?.operationId !== resultRequest.data.operationId && scope === undefined) {
				await route.continue();
				return;
			}
			const response = await route.fetch({ timeout: 0 });
			try {
				let result = bridgeProductOperationResultResponseSchema.parse(await response.json());
				if (result.operationId !== resultRequest.data.operationId)
					throw new Error('Staged operation result identity mismatch');
				if (
					intermediate !== null &&
					scope !== undefined &&
					result.operationId === intermediateOperationId
				) {
					if (result.outcome === 'succeeded') requireViewAcceptance({ request: scope, result });
					else if (
						result.outcome !== 'cancelled' &&
						!(result.outcome === 'refused' && result.failureCode === 'superseded')
					)
						throw new Error(`Native fixture intermediate scope failed: ${result.outcome}`);
					intermediateRevision = scope.scopeRevision;
					intermediate.held.resolve(scope.scopeRevision);
					await Promise.race([newerScope.promise, failure.promise]);
					result = bridgeProductOperationResultResponseSchema.parse({
						...result,
						outcome: intermediate.outcome === 'cancelled' ? 'cancelled' : 'refused',
						failureCode: intermediate.outcome === 'cancelled' ? null : 'superseded',
						result: null,
					});
				}
				if (target?.operationId === resultRequest.data.operationId) {
					const refused = prepareHeldResnapshotRefusal({
						operationId: target.operationId,
						request: target.request,
						result,
					});
					console.info(
						`SUPERSEDED_RESNAPSHOT_OLD_RESULT old=${target.request.scopeRevision} native=${result.outcome}${result.failureCode === null ? '' : `/${result.failureCode}`}`,
					);
					oldResultHeld = true;
					held.resolve(target.request);
					await release.promise;
					await route.fulfill({
						status: 200,
						contentType: 'application/json',
						body: JSON.stringify(refused),
					});
				} else {
					if (scope === undefined) throw new Error('Scope result has no correlated admission');
					const superseded =
						result.outcome === 'cancelled' ||
						((result.outcome === 'refused' || result.outcome === 'failed') &&
							result.failureCode === 'superseded');
					if (!superseded && result.outcome !== 'succeeded')
						throw new Error(`Native fixture scope failed: ${result.outcome}`);
					if (result.outcome === 'succeeded') requireViewAcceptance({ request: scope, result });
					await route.fulfill({
						status: 200,
						contentType: 'application/json',
						body: JSON.stringify(result),
					});
					// A cancelled intermediate result is not the end of the newest desired scope.
					if (
						stagedScope?.stage === 'successor' &&
						result.outcome === 'succeeded' &&
						scope.scopeRevision === latestScopeRevision &&
						(intermediateRevision === null || scope.scopeRevision > intermediateRevision)
					)
						newerScope.resolve(scope.scopeRevision);
					if (result.operationId === intermediateOperationId) intermediate?.settled.resolve();
				}
			} finally {
				await response.dispose();
			}
			return;
		}
		const request = bridgeProductControlRequestSchema.safeParse(body);
		if (!request.success) {
			await route.continue();
			return;
		}
		const control = request.data;
		const hold =
			armed &&
			!oldAdmissionPending &&
			older === null &&
			control.kind === 'subscription.resnapshot' &&
			control.subscriptionKind === 'file.metadata';
		const stage = scopeStage;
		const replace =
			oldResultHeld &&
			older !== null &&
			stage !== null &&
			control.kind === 'subscription.setScope' &&
			control.subscriptionId === older.request.subscriptionId &&
			control.subscriptionKind === older.request.subscriptionKind &&
			control.handle === older.request.handle &&
			control.incarnation === older.request.incarnation &&
			control.domain === older.request.domain &&
			control.scopeRevision > (intermediateRevision ?? older.request.scopeRevision) &&
			(stage === 'successor' ||
				(intermediateOperationId === null && !intermediateAdmissionPending));
		if (!hold && !replace) {
			await route.continue();
			return;
		}
		if (hold) oldAdmissionPending = true;
		if (replace && control.kind === 'subscription.setScope') {
			if (stage === 'intermediate') intermediateAdmissionPending = true;
			else latestScopeRevision = Math.max(latestScopeRevision, control.scopeRevision);
		}
		const response = await route.fetch({ timeout: 0 });
		try {
			const admission = bridgeProductAdmissionResponseSchema.parse(await response.json());
			if (admission.kind !== 'operation.admitted')
				throw new Error('Native refused the fault fixture admission');
			assertBridgeProductResponseCorrelation({ request: control, response: admission });
			if (hold && control.kind === 'subscription.resnapshot')
				older = { operationId: admission.operationId, request: control };
			if (replace && control.kind === 'subscription.setScope' && stage !== null) {
				scopes.set(admission.operationId, { request: control, stage });
				if (stage === 'intermediate') intermediateOperationId = admission.operationId;
			}
			await route.fulfill({ response });
		} finally {
			await response.dispose();
		}
	};
	const handler = (route: Route): Promise<void> => {
		const operation = intercept(route).catch(async (error: unknown): Promise<void> => {
			failure.reject(error);
			await route.abort('failed').catch((): void => {});
		});
		pending.add(operation);
		void operation.finally((): void => {
			pending.delete(operation);
		});
		return operation;
	};
	await page.route('**/__bridge-product/command', handler);
	const heldResult = Promise.race([held.promise, failure.promise]);
	const newerResult = Promise.race([newerScope.promise, failure.promise]);
	const consumedResult = Promise.race([consumed.promise, failure.promise]);
	const intermediateResult =
		intermediate === null
			? null
			: {
					held: Promise.race([intermediate.held.promise, failure.promise]),
					settled: Promise.race([intermediate.settled.promise, failure.promise]),
				};
	void intermediateResult?.held.catch((): void => {});
	void intermediateResult?.settled.catch((): void => {});
	void heldResult.catch((): void => {});
	void newerResult.catch((): void => {});
	void consumedResult.catch((): void => {});
	return {
		arm: (): void => {
			armed = true;
		},
		held: heldResult,
		armScope: (stage): void => {
			if (!oldResultHeld || (stage === 'intermediate' && intermediate === null))
				throw new Error('Scope observation armed before its held-result prerequisite');
			if (stage === 'successor' && intermediate !== null && intermediateRevision === null)
				throw new Error('Successor scope observation requires a held intermediate result');
			if (scopeStage === stage || scopeStage === 'successor')
				throw new Error('Scope observation stage already armed');
			scopeStage = stage;
		},
		newerScope: newerResult,
		consumed: consumedResult,
		intermediate: intermediateResult,
		release: (): void => release.resolve(),
		failedViews: (): readonly string[] => [...failedViews],
		dispose: async (): Promise<void> => {
			retire();
			await Promise.all(pending);
			if (!page.isClosed()) await page.unroute('**/__bridge-product/command', handler);
			page.off('close', retire);
			page.off('crash', retire);
			page.off('console', observeFailure);
			signal.removeEventListener('abort', retire);
		},
	};
}
