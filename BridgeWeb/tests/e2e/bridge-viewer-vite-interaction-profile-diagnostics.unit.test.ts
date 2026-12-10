import type { Page, Request, Response } from 'playwright';
import { expect, test } from 'vitest';

import {
	bridgeProductAdmissionResponseSchema,
	bridgeProductOperationResultResponseSchema,
} from '../../src/core/comm-worker/bridge-product-operation-wire-contracts.js';
import { bridgeProductControlRequestSchema } from '../../src/core/comm-worker/bridge-product-session-contracts.js';
import { observeInteractionProfileFailures } from './bridge-viewer-vite-interaction-profile-diagnostics.ts';

const session = { paneSessionId: 'pane', workerInstanceId: 'worker', wireVersion: 2 } as const;

test('the failure ledger joins native admission and result without retaining command content', async (): Promise<void> => {
	const responseListeners = new Set<(response: Response) => void>();
	const page = {
		addInitScript: async (): Promise<void> => {},
		evaluate: async (): Promise<readonly unknown[]> => [],
		on: (_event: string, listener: (response: Response) => void): void => {
			responseListeners.add(listener);
		},
		off: (_event: string, listener: (response: Response) => void): void => {
			responseListeners.delete(listener);
		},
	} as unknown as Page;
	const emit = (requestBody: unknown, responseBody: unknown): void => {
		const request = { postDataJSON: (): unknown => requestBody } as unknown as Request;
		const response = {
			json: async (): Promise<unknown> => responseBody,
			request: (): Request => request,
			status: (): number => 200,
			url: (): string => 'http://fixture/__bridge-product/command',
		} as unknown as Response;
		for (const listener of responseListeners) listener(response);
	};
	const observer = await observeInteractionProfileFailures(page);
	const request = bridgeProductControlRequestSchema.parse({
		...session,
		kind: 'subscription.cancel',
		requestId: 'request-55',
		requestSequence: 55,
		subscriptionId: 'file-E5',
		subscriptionKind: 'file.metadata',
		workerDerivationEpoch: 1,
	});
	emit(
		request,
		bridgeProductAdmissionResponseSchema.parse({
			...session,
			kind: 'operation.admitted',
			operationId: 'operation-55',
			requestId: request.requestId,
			requestSequence: request.requestSequence,
			waitKind: 'ordinary',
		}),
	);
	emit(
		{ ...session, kind: 'operation.result', operationId: 'operation-55' },
		bridgeProductOperationResultResponseSchema.parse({
			failureCode: 'superseded',
			kind: 'operation.result',
			operationId: 'operation-55',
			outcome: 'refused',
			result: null,
		}),
	);
	emit(
		{ ...request, requestId: 'request-retry' },
		bridgeProductAdmissionResponseSchema.parse({
			...session,
			code: 'sequence_conflict',
			kind: 'request.error',
			nextExpectedRequestSequence: 56,
			requestId: 'request-retry',
			requestSequence: 55,
			retryAfterMilliseconds: null,
			retryable: true,
			safeMessage: 'diagnostic-only sentinel',
		}),
	);
	await observer.dispose();
	const observations = await observer.read();
	expect(observations.controlCorrelations).toEqual([
		expect.objectContaining({
			code: null,
			nextExpectedRequestSequence: null,
			operationId: 'operation-55',
			outcome: 'admitted',
			requestId: 'request-55',
			requestKind: 'subscription.cancel',
			requestSequence: 55,
			responseKind: 'operation.admitted',
			subscriptionId: 'file-E5',
			subscriptionKind: 'file.metadata',
		}),
		expect.objectContaining({
			code: 'superseded',
			operationId: 'operation-55',
			outcome: 'refused',
			requestId: 'request-55',
			requestKind: 'subscription.cancel',
			responseKind: 'operation.result',
			subscriptionId: 'file-E5',
		}),
		expect.objectContaining({
			code: 'sequence_conflict',
			nextExpectedRequestSequence: 56,
			operationId: null,
			outcome: 'rejected',
			requestId: 'request-retry',
			requestSequence: 55,
			responseKind: 'request.error',
		}),
	]);
	expect(JSON.stringify(observations.controlCorrelations)).not.toContain(
		'diagnostic-only sentinel',
	);
	expect(responseListeners.size).toBe(0);
});
