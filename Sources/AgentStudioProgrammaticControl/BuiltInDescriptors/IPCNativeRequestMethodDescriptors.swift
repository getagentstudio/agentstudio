import Foundation

/// Native provider facts and native callback asks. Both methods address the
/// app, carry no interactive command identity and are owned by the existing
/// pane context service through the app's native requests port.
package struct IPCNativeRequestMethodDescriptors: Sendable {
    package let sessionEvent: IPCMethodDescriptor<IPCNativeSessionEventParams, IPCNativeSessionEventResult>
    package let requestAsk: IPCMethodDescriptor<IPCNativeRequestAskParams, IPCPaneAskOutcome>

    init(examples: IPCBuiltInMethodExampleContext) throws {
        sessionEvent = try Self.sessionEventEntry.makeDescriptor(
            inputs: IPCBuiltInMethodCatalogInputs(examples: examples))
        requestAsk = try Self.requestAskEntry.makeDescriptor(
            inputs: IPCBuiltInMethodCatalogInputs(examples: examples))
    }

    init(representations: [String: any IPCMethodDescriptorRepresentation]) throws {
        sessionEvent = try Self.sessionEventEntry.typedDescriptor(in: representations)
        requestAsk = try Self.requestAskEntry.typedDescriptor(in: representations)
    }

    package static let sessionEventMethodName = "native.session.event"
    package static let requestAskMethodName = "native.request.ask"

    static let sessionEventEntry = IPCBuiltInMethodEntry<IPCNativeSessionEventParams, IPCNativeSessionEventResult>(
        name: sessionEventMethodName,
        summary:
            "Report one actual native provider lifecycle or tool fact for the caller's claimed provider session. Names no pane; the app verifies the native process before any effect.",
        modelCalls: [], correlationPolicy: .required, agentEligibility: .providerSession,
        makeDescriptor: { entryName, entrySummary, _, entryEligibility, inputs in
            let examples = inputs.examples
            return try IPCMethodDescriptor(
                name: entryName, description: entrySummary, callIntent: .identity,
                examples: [
                    .init(
                        description: "Report a native permission fact",
                        parameters: IPCNativeSessionEventParams(
                            provider: IPCSessionProviderIdentity(
                                identifier: IPCNativeSessionProvider.claudeCode, version: "1.0.0", mode: "cli"),
                            event: IPCSessionEventIdentity(
                                name: .permission, conversationId: "conversation-1", turnId: nil, requestId: nil,
                                toolId: nil, subagentId: nil, occurrenceId: examples.subscriptionId),
                            correlationId: examples.correlationId),
                        result: IPCNativeSessionEventResult(
                            disposition: .accepted, correlationId: examples.correlationId))
                ],
                exposure: .allChannels,
                requiredPrivileges: [.sessionReportWrite],
                dataScope: .sessionReport,
                allowedTargetKinds: [],
                commandRelationship: .noInteractiveIdentity,
                executionOwner: .paneContextService,
                principalAvailability: .authenticated,
                resultSemantics: .accepted,
                documentedErrors: Self.errors(waitsBesideReader: false),
                isMutating: true,
                correlationPolicy: .required,
                agentEligibility: entryEligibility
            )
        })

    static let requestAskEntry = IPCBuiltInMethodEntry<IPCNativeRequestAskParams, IPCPaneAskOutcome>(
        name: requestAskMethodName,
        summary:
            "Wait beside the connection reader for an app submission to one native provider callback. The pane ask limits apply; answered is delivery to this callback, not native acceptance. EOF withdraws; withdrawn, stale, expired and unavailable never mean allow.",
        modelCalls: [], correlationPolicy: .required, agentEligibility: .providerSession,
        makeDescriptor: { entryName, entrySummary, _, entryEligibility, inputs in
            let examples = inputs.examples
            return try IPCMethodDescriptor(
                name: entryName, description: entrySummary, callIntent: .message,
                examples: [
                    .init(
                        description: "Ask for one native permission decision",
                        parameters: IPCNativeRequestAskParams(
                            requestId: examples.commandId,
                            provider: IPCSessionProviderIdentity(
                                identifier: IPCNativeSessionProvider.claudeCode, version: "1.0.0", mode: "cli"),
                            conversationId: "conversation-1", toolId: nil, toolSignature: nil, toolName: "Bash",
                            body: "Bash wants to run a command.", reason: .approval, form: .approval,
                            deadline: Date(timeIntervalSinceReferenceDate: 60),
                            correlationId: examples.correlationId),
                        result: .expired)
                ],
                exposure: .allChannels,
                requiredPrivileges: [.sessionReportWrite],
                dataScope: .sessionReport,
                allowedTargetKinds: [],
                commandRelationship: .noInteractiveIdentity,
                executionOwner: .paneContextService,
                principalAvailability: .authenticated,
                resultSemantics: .discriminated,
                documentedErrors: Self.errors(waitsBesideReader: true),
                isMutating: true,
                correlationPolicy: .required,
                agentEligibility: entryEligibility
            )
        })

    /// Reuses the documented pane context and authorization refusal values.
    private static func errors(waitsBesideReader: Bool) -> [IPCMethodErrorCase] {
        var errors: [IPCMethodErrorCase] = [
            IPCBuiltInDescriptorSupport.invalidParams,
            .init(
                reason: "unauthorized",
                description:
                    "The caller has no single known-provider session claim matching this provider and conversation, or its native process was not verified."
            ),
            .init(reason: "invalidField", description: "A field names an unknown provider or an invalid value."),
            .init(reason: "tooLarge", description: "The body or form exceeds the pane ask limits."),
            .init(
                reason: "unavailable",
                description: "Native request handling is unavailable in this app; nothing was recorded or allowed."),
            .init(reason: "internalError", description: "Typed pane context refusal: internalError."),
        ]
        if waitsBesideReader {
            errors.append(.init(reason: "connectionBusy", description: "Typed pane context refusal: connectionBusy."))
        }
        return errors
    }

    var descriptorRepresentations: [any IPCMethodDescriptorRepresentation] {
        get throws {
            let representations: [any IPCMethodDescriptorRepresentation] = try [
                IPCMethodDescriptorRepresentations(typedDescriptor: sessionEvent),
                IPCMethodDescriptorRepresentations(typedDescriptor: requestAsk),
            ]
            return representations
        }
    }

    var erased: [IPCAnyMethodDescriptor] {
        get throws { try descriptorRepresentations.map(\.erasedDescriptor) }
    }
}
