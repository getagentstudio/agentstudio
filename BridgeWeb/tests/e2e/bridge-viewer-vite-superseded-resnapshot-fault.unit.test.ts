import { expect, test } from 'vitest';

import { BRIDGE_PRODUCT_WIRE_VERSION } from '../../src/core/comm-worker/bridge-product-contract-primitives.js';
import { bridgeProductOperationResultResponseSchema } from '../../src/core/comm-worker/bridge-product-operation-wire-contracts.js';
import { bridgeProductViewResnapshotRequestSchema } from '../../src/core/comm-worker/bridge-product-view-control-wire-contracts.js';
import { prepareHeldResnapshotRefusal } from './bridge-viewer-vite-superseded-resnapshot-fault.ts';

const operationId = 'old-resnapshot';
const request = bridgeProductViewResnapshotRequestSchema.parse({
	kind: 'subscription.resnapshot',
	paneSessionId: 'pane',
	requestId: 'request',
	requestSequence: 19,
	wireVersion: BRIDGE_PRODUCT_WIRE_VERSION,
	workerInstanceId: 'worker',
	domain: 'default',
	handle: 'handle',
	incarnation: 'incarnation',
	scopeRevision: 3,
	subscriptionId: 'subscription',
	subscriptionKind: 'file.metadata',
});
const expectedRefusal = bridgeProductOperationResultResponseSchema.parse({
	kind: 'operation.result',
	operationId,
	outcome: 'refused',
	failureCode: 'superseded',
	result: null,
});

test('preserves a genuine native superseded refusal unchanged', () => {
	expect(prepareHeldResnapshotRefusal({ operationId, request, result: expectedRefusal })).toBe(
		expectedRefusal,
	);
});

test('faults a successful exact resnapshot acceptance into the same late refusal', () => {
	const result = bridgeProductOperationResultResponseSchema.parse({
		kind: 'operation.result',
		operationId,
		outcome: 'succeeded',
		failureCode: null,
		result: { ...request, kind: 'subscription.resnapshotAccepted' },
	});
	expect(prepareHeldResnapshotRefusal({ operationId, request, result })).toEqual(expectedRefusal);
});

test.for([
	{ outcome: 'cancelled', failureCode: null },
	{ outcome: 'outcomeUnknown', failureCode: null },
	{ outcome: 'refused', failureCode: 'internal' },
	{ outcome: 'failed', failureCode: 'superseded' },
])('does not transform unrelated native outcome $outcome/$failureCode into proof', (outcome) => {
	const result = bridgeProductOperationResultResponseSchema.parse({
		...expectedRefusal,
		...outcome,
	});
	expect(() => prepareHeldResnapshotRefusal({ operationId, request, result })).toThrow(
		'Native fixture operation failed',
	);
});

test('rejects a resnapshot acceptance for the wrong revision', () => {
	const result = bridgeProductOperationResultResponseSchema.parse({
		kind: 'operation.result',
		operationId,
		outcome: 'succeeded',
		failureCode: null,
		result: { ...request, kind: 'subscription.resnapshotAccepted', scopeRevision: 4 },
	});
	expect(() => prepareHeldResnapshotRefusal({ operationId, request, result })).toThrow(
		'View acceptance does not match',
	);
});

test('rejects a genuine superseded refusal for an unrelated operation', () => {
	expect(() =>
		prepareHeldResnapshotRefusal({
			operationId: 'another-operation',
			request,
			result: expectedRefusal,
		}),
	).toThrow('operation identity mismatch');
});
