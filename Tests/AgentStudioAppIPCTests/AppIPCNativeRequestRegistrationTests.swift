import AgentStudioAppIPC
import AgentStudioIPCTransport
import AgentStudioInfrastructure
import AgentStudioProgrammaticControl
import Foundation
import Testing

@Suite("Native request methods: catalog, claim registration and provider-session authorization")
struct AppIPCNativeRequestRegistrationTests {
    private static let methodNames = ["native.session.event", "native.request.ask"]
    private static let conversationId = "6f31f520-d7fa-4e37-90e4-16c5e296caa0"
    private static let claude = IPCSessionProviderIdentity(
        identifier: IPCNativeSessionProvider.claudeCode, version: "2.1.286", mode: "cli")

    // MARK: Descriptor, schema and index

    @Test("both methods are compiled app-target provider-session entries with the declared metadata")
    func catalogMetadata() throws {
        let fixture = BuiltInMethodRegistrationsFixture()
        let index = IPCBuiltInMethodIndex()
        let catalog = try fixture.catalog
        for name in Self.methodNames {
            let entry = try #require(index.entry(named: name))
            #expect(entry.agentEligibility == .providerSession)
            #expect(entry.correlationPolicy == .required)
            let metadata = try #require(catalog.erasedDescriptors.first { $0.metadata.name == name }?.metadata)
            #expect(metadata.exposure == .allChannels)
            #expect(metadata.requiredPrivileges == [.sessionReportWrite])
            #expect(metadata.dataScope == .sessionReport)
            #expect(metadata.allowedTargetKinds.isEmpty)
            #expect(metadata.commandRelationship == .noInteractiveIdentity)
            #expect(metadata.executionOwner == .paneContextService)
            #expect(metadata.principalAvailability == .authenticated)
            #expect(metadata.isMutating)
            #expect(metadata.correlationPolicy == .required)
            #expect(metadata.agentEligibility == .providerSession)
            #expect(metadata.documentedErrors.contains { $0.reason == "unavailable" })
            #expect(metadata.documentedErrors.contains { $0.reason == "unauthorized" })
            #expect(!metadata.documentedErrors.contains { $0.reason == "notOwnPane" })
        }
        #expect(catalog.nativeRequests.sessionEvent.name == "native.session.event")
        #expect(catalog.nativeRequests.requestAsk.name == "native.request.ask")
        #expect(IPCAgentEligibility.providerSession.requiresAllChannelExposure)
    }

    @Test("typed parameters and results round-trip through the compiled contracts")
    func schemaRoundTrip() throws {
        let catalog = try BuiltInMethodRegistrationsFixture().catalog
        let event = eventParams(toolSignature: String(repeating: "a", count: 64))
        let eventContract = catalog.nativeRequests.sessionEvent.contract
        let validatedEvent = try eventContract.validatedParameters(from: JSONEncoder().encode(event))
        #expect(validatedEvent.value == event)
        let eventResult = IPCNativeSessionEventResult(disposition: .ignored, correlationId: event.correlationId)
        #expect(
            try JSONDecoder().decode(
                IPCNativeSessionEventResult.self,
                from: catalog.nativeRequests.sessionEvent.encodeResult(eventResult)) == eventResult)

        let ask = askParams(form: .choice(options: [.init(id: "0", label: "Option A")], allowsMultiple: false))
        let askContract = catalog.nativeRequests.requestAsk.contract
        #expect(try askContract.validatedParameters(from: JSONEncoder().encode(ask)).value == ask)
        let answered = IPCPaneAskOutcome.answered(value: .choices(ids: ["0"]))
        #expect(
            try JSONDecoder().decode(
                IPCPaneAskOutcome.self, from: catalog.nativeRequests.requestAsk.encodeResult(answered)) == answered)

        let malformed = eventParams(toolSignature: "not-a-signature")
        #expect(throws: IPCSchemaValidationError.self) {
            _ = try eventContract.validatedParameters(from: JSONEncoder().encode(malformed))
        }

        let codexEvent = IPCNativeSessionEventParams(
            provider: IPCSessionProviderIdentity(
                identifier: IPCNativeSessionProvider.codex, version: "0.170.0", mode: "cli"),
            event: event.event, codexSocketPath: "/custom/codex-home/app-server-control/app-server-control.sock",
            correlationId: UUIDv7.generate())
        #expect(try eventContract.validatedParameters(from: JSONEncoder().encode(codexEvent)).value == codexEvent)
        let emptySocket = IPCNativeSessionEventParams(
            provider: codexEvent.provider, event: event.event, codexSocketPath: "", correlationId: UUIDv7.generate())
        #expect(throws: IPCSchemaValidationError.self) {
            _ = try eventContract.validatedParameters(from: JSONEncoder().encode(emptySocket))
        }
    }

    @Test("the native turn identity crosses the ask contract unchanged, and stays absent when not supplied")
    func askTurnIdentityRoundTrips() throws {
        let askContract = try BuiltInMethodRegistrationsFixture().catalog.nativeRequests.requestAsk.contract
        let withTurn = askParams(form: .approval, turnId: "prompt-1")
        let validated = try askContract.validatedParameters(from: JSONEncoder().encode(withTurn)).value
        #expect(validated == withTurn)
        #expect(validated.turnId == "prompt-1")

        let withoutTurn = askParams(form: .approval)
        let encoded = try JSONEncoder().encode(withoutTurn)
        let encodedObject = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(encodedObject["turnId"] == nil)
        #expect(try askContract.validatedParameters(from: encoded).value.turnId == nil)

        #expect(throws: IPCSchemaValidationError.self) {
            _ = try askContract.validatedParameters(from: JSONEncoder().encode(askParams(form: .approval, turnId: "")))
        }
    }

    @Test("the tool signature is canonical over key order, whitespace and integral number spelling")
    func toolSignatureIsCanonical() throws {
        let first = try IPCNativeToolSignature.signature(
            toolInputJSON: Data(#"{"b":[1.0,true,null],"a":"x\ny","c":{"z":2,"y":"/p"}}"#.utf8))
        let second = try IPCNativeToolSignature.signature(
            toolInputJSON: Data(#"{ "c" : { "y" : "\/p", "z" : 2.0 }, "a" : "x\ny", "b" : [ 1, true, null ] }"#.utf8))
        #expect(first == second)
        #expect(first.count == 64)
        #expect(
            try IPCNativeToolSignature.canonicalJSON(
                JSONSerialization.jsonObject(with: Data(#"{"b":[1.0,true,null],"a":"x\ny"}"#.utf8)))
                == #"{"a":"x\ny","b":[1,true,null]}"#)
        let different = try IPCNativeToolSignature.signature(toolInputJSON: Data(#"{"a":"x"}"#.utf8))
        #expect(different != first)
    }

    // MARK: Registration claim checks

    @Test(
        "registration refuses missing, blank, other-provider and other-conversation claims before authorization",
        arguments: ClaimCase.allCases)
    func registrationRefusesMismatchedClaims(claimCase: ClaimCase) async throws {
        let fixture = BuiltInMethodRegistrationsFixture()
        let port = RecordingNativeRequestsPort()
        let registrations = try fixture.registrations(nativeRequestsPort: port)
        let principal = localPrincipal(runtimeId: fixture.runtimeId, claim: claimCase.claim)
        for name in Self.methodNames {
            let registration = try fixture.registration(named: name, in: registrations)
            await #expect(throws: AuthorizationError(reason: .unauthorized)) {
                _ = try await registration.invoke(
                    parameters: try parameters(for: name, fixture: fixture),
                    connectionContext: fixture.connectionContext(principal: principal),
                    targetResolutionTools: fixture.targetResolutionTools(),
                    authorize: { _, _ in Issue.record("a mismatched claim must not reach authorization") })
            }
        }
        #expect(await port.eventCount() == 0)
        #expect(await port.askCount() == 0)
    }

    @Test("registration refuses an unknown provider even when the claim names it")
    func registrationRefusesUnknownProvider() async throws {
        let fixture = BuiltInMethodRegistrationsFixture()
        let registrations = try fixture.registrations(nativeRequestsPort: RecordingNativeRequestsPort())
        let cursor = IPCSessionProviderIdentity(identifier: "cursor", version: "1", mode: "cli")
        let principal = localPrincipal(
            runtimeId: fixture.runtimeId, claim: .init(provider: "cursor", sessionId: Self.conversationId))
        let registration = try fixture.registration(named: "native.session.event", in: registrations)
        await #expect(throws: AppIPCPaneContextError(reason: .invalidField, field: "provider.identifier")) {
            _ = try await registration.invoke(
                parameters: try fixture.jsonValue(eventParams(provider: cursor)),
                connectionContext: fixture.connectionContext(principal: principal),
                targetResolutionTools: fixture.targetResolutionTools(),
                authorize: { _, _ in Issue.record("an unknown provider must not reach authorization") })
        }
    }

    @Test("an anonymous or pane-claim caller never reaches a native method")
    func anonymousCallerIsRefused() async throws {
        let fixture = BuiltInMethodRegistrationsFixture()
        let registrations = try fixture.registrations(nativeRequestsPort: RecordingNativeRequestsPort())
        let admission = AppIPCPaneClaimAdmission(membershipRefusal: { _ in nil })
        for name in Self.methodNames {
            let registration = try fixture.registration(named: name, in: registrations)
            await #expect(throws: AppIPCTypedMethodRegistrationError.authenticationRequired) {
                _ = try await registration.invoke(
                    parameters: try parameters(for: name, fixture: fixture),
                    connectionContext: fixture.connectionContext(principal: nil),
                    targetResolutionTools: fixture.targetResolutionTools(),
                    authorize: { _, _ in Issue.record("anonymous must not reach authorization") })
            }
            await #expect(throws: AppIPCPaneClaimError(reason: .intentRequiresToken)) {
                _ = try await registration.invoke(
                    parameters: try parameters(for: name, fixture: fixture),
                    connectionContext: fixture.connectionContext(principal: nil, paneClaimAdmission: admission),
                    targetResolutionTools: fixture.targetResolutionTools(),
                    authorize: { _, _ in Issue.record("a pane claim must not reach authorization") })
            }
        }
    }

    @Test("the default port is a documented unavailable refusal, never accepted or answered")
    func unavailablePortRefuses() async throws {
        let fixture = BuiltInMethodRegistrationsFixture()
        let registrations = try fixture.registrations()
        let service = try authorizationService(fixture: fixture, registrations: registrations, channel: .stable)
        let principal = localPrincipal(runtimeId: fixture.runtimeId, claim: Self.matchingClaim)
        for name in Self.methodNames {
            let registration = try fixture.registration(named: name, in: registrations)
            await #expect(throws: AppIPCPaneContextError(reason: .unavailable)) {
                _ = try await registration.invoke(
                    parameters: try parameters(for: name, fixture: fixture),
                    connectionContext: fixture.connectionContext(principal: principal, channel: .stable),
                    targetResolutionTools: fixture.targetResolutionTools(),
                    authorize: { try await service.authorize(principal: $0, request: $1) })
            }
        }
        let wire = AgentStudioAppIPCRequestError(AppIPCPaneContextError(reason: .unavailable))
        #expect(wire.code == -32_005)
        #expect(wire.data == .object(["reason": .string("unavailable")]))
    }

    @Test("a matching claim reaches the port with the principal, peer and app target; correlation is checked")
    func matchingClaimReachesPort() async throws {
        let fixture = BuiltInMethodRegistrationsFixture()
        let port = RecordingNativeRequestsPort()
        let registrations = try fixture.registrations(nativeRequestsPort: port)
        let peer = AppIPCPeerProcess(pid: 4242, pidVersion: 7)
        let principal = localPrincipal(runtimeId: fixture.runtimeId, claim: Self.matchingClaim)
        let recorder = BuiltInAuthorizationRecorder()
        let registration = try fixture.registration(named: "native.session.event", in: registrations)
        let params = eventParams()
        let result = try await registration.invoke(
            parameters: try fixture.jsonValue(params),
            connectionContext: fixture.connectionContext(principal: principal, channel: .stable, peerProcess: peer),
            targetResolutionTools: fixture.targetResolutionTools(),
            authorize: { _, request in await recorder.record(request.target) })
        guard case .value(let value) = result else {
            Issue.record("expected a typed value result")
            return
        }
        #expect(
            try JSONDecoder().decode(IPCNativeSessionEventResult.self, from: JSONEncoder().encode(value))
                == IPCNativeSessionEventResult(disposition: .accepted, correlationId: params.correlationId))
        #expect(await recorder.snapshot() == [.app])
        let recorded = try #require(await port.lastEvent())
        #expect(recorded.params == params)
        #expect(recorded.principal == principal)
        #expect(recorded.peer == peer)

        let mismatched = RecordingNativeRequestsPort(correlationOverride: UUIDv7.generate())
        let mismatchedRegistration = try fixture.registration(
            named: "native.session.event", in: try fixture.registrations(nativeRequestsPort: mismatched))
        await #expect(throws: AppIPCPaneContextError(reason: .internalError)) {
            _ = try await mismatchedRegistration.invoke(
                parameters: try fixture.jsonValue(params),
                connectionContext: fixture.connectionContext(principal: principal, channel: .stable),
                targetResolutionTools: fixture.targetResolutionTools(),
                authorize: { _, _ in })
        }
    }

    @Test("the ask waits beside the reader, passes the connection end cause and returns outcomes unchanged")
    func askPassesOutcomeAndEndCause() async throws {
        let fixture = BuiltInMethodRegistrationsFixture()
        let port = RecordingNativeRequestsPort(outcome: .withdrawn)
        let registrations = try fixture.registrations(nativeRequestsPort: port)
        let registration = try fixture.registration(named: "native.request.ask", in: registrations)
        #expect(registration.execution == .waitsBesideReader)
        let principal = panePrincipal(runtimeId: fixture.runtimeId, claim: Self.matchingClaim)
        let result = try await registration.invoke(
            parameters: try parameters(for: "native.request.ask", fixture: fixture),
            connectionContext: fixture.connectionContext(principal: principal, channel: .stable),
            targetResolutionTools: fixture.targetResolutionTools(),
            authorize: { _, _ in })
        guard case .value(let value) = result else {
            Issue.record("expected a typed value result")
            return
        }
        #expect(try JSONDecoder().decode(IPCPaneAskOutcome.self, from: JSONEncoder().encode(value)) == .withdrawn)
        #expect(await port.observedEndCauses() == [.eof])
    }

    @Test("an ask whose request identity is not a UUIDv7 is refused before authorization")
    func askRequiresCallbackUUIDv7() async throws {
        let fixture = BuiltInMethodRegistrationsFixture()
        let registrations = try fixture.registrations(nativeRequestsPort: RecordingNativeRequestsPort())
        let registration = try fixture.registration(named: "native.request.ask", in: registrations)
        let principal = localPrincipal(runtimeId: fixture.runtimeId, claim: Self.matchingClaim)
        let version4 = try #require(UUID(uuidString: "00000000-0000-4000-8000-000000000001"))
        await #expect(throws: AppIPCPaneContextError(reason: .invalidField, field: "requestId")) {
            _ = try await registration.invoke(
                parameters: try fixture.jsonValue(askParams(form: .approval, requestId: version4)),
                connectionContext: fixture.connectionContext(principal: principal),
                targetResolutionTools: fixture.targetResolutionTools(),
                authorize: { _, _ in Issue.record("an invalid callback identity must not reach authorization") })
        }
    }

    // MARK: Provider-session authorization

    @Test(
        "provider-session admits pane agents and same-UID callers with one known claim, at the app target only",
        arguments: [AgentStudioIPCChannel.stable, .beta, .debug])
    func providerSessionAdmission(channel: AgentStudioIPCChannel) async throws {
        let fixture = BuiltInMethodRegistrationsFixture()
        let service = try authorizationService(
            fixture: fixture, registrations: fixture.registrations(), channel: channel)
        for principal in [
            localPrincipal(runtimeId: fixture.runtimeId, claim: Self.matchingClaim),
            panePrincipal(runtimeId: fixture.runtimeId, claim: Self.matchingClaim),
        ] {
            for name in Self.methodNames {
                try await service.authorize(principal: principal, request: request(name, target: .app))
                await #expect(throws: AuthorizationError(reason: .unauthorized)) {
                    try await service.authorize(principal: principal, request: request(name, target: .pane("pane-1")))
                }
            }
        }
        for claim in [
            nil, IPCSessionClaim(provider: "cursor", sessionId: "s"), .init(provider: "codex", sessionId: " "),
        ] {
            for principal in [
                localPrincipal(runtimeId: fixture.runtimeId, claim: claim),
                panePrincipal(runtimeId: fixture.runtimeId, claim: claim),
            ] {
                await #expect(throws: AuthorizationError(reason: .unauthorized)) {
                    try await service.authorize(
                        principal: principal, request: request("native.session.event", target: .app))
                }
            }
        }
    }

    @Test("a provider-session claim authorizes no unrelated method")
    func providerSessionDoesNotWidenOtherMethods() async throws {
        let fixture = BuiltInMethodRegistrationsFixture()
        let service = try authorizationService(
            fixture: fixture, registrations: fixture.registrations(), channel: .stable)
        let local = localPrincipal(runtimeId: fixture.runtimeId, claim: Self.matchingClaim)
        await #expect(throws: AuthorizationError.self) {
            try await service.authorize(
                principal: local,
                request: AppIPCMethodAuthorizationRequest(
                    methodName: "session.event", requiredPrivileges: [.sessionReportWrite],
                    dataScope: .sessionReport, target: .pane(fixture.paneId.uuidString)))
        }
        await #expect(throws: AuthorizationError.self) {
            try await service.authorize(
                principal: local,
                request: AppIPCMethodAuthorizationRequest(
                    methodName: "events.subscribe", requiredPrivileges: [.eventsRead], dataScope: .permissionState,
                    target: .app))
        }
        let pane = panePrincipal(runtimeId: fixture.runtimeId, claim: Self.matchingClaim)
        await #expect(throws: AuthorizationError.self) {
            try await service.authorize(
                principal: pane,
                request: AppIPCMethodAuthorizationRequest(
                    methodName: "terminal.send", requiredPrivileges: [.terminalInputWrite],
                    dataScope: .terminalInput, target: .pane(UUIDv7.generate().uuidString)))
        }
    }

    @Test("other principal kinds keep the normal diagnostic and automation rules")
    func otherPrincipalKindsKeepNormalRules() async throws {
        let fixture = BuiltInMethodRegistrationsFixture()
        let registrations = try fixture.registrations()
        let automation = IPCPrincipal(
            principalId: UUIDv7.generate(), runtimeId: fixture.runtimeId, accessMode: .automationSameUser,
            kind: .automationClient, approvalAuthority: .noApprovalAuthority,
            sessionClaim: Self.matchingClaim, sessionGrant: nil)
        let stable = try authorizationService(fixture: fixture, registrations: registrations, channel: .stable)
        await #expect(throws: AuthorizationError.self) {
            try await stable.authorize(principal: automation, request: request("native.session.event", target: .app))
        }
        let debug = try authorizationService(fixture: fixture, registrations: registrations, channel: .debug)
        try await debug.authorize(principal: automation, request: request("native.session.event", target: .app))
        let paneClaim = IPCPrincipal(
            principalId: UUIDv7.generate(), runtimeId: fixture.runtimeId, accessMode: .agentStudioOnly,
            kind: .paneClaim(paneId: fixture.paneId, workspaceId: fixture.workspaceId),
            approvalAuthority: .noApprovalAuthority, sessionClaim: Self.matchingClaim, sessionGrant: nil)
        await #expect(throws: AppIPCPaneClaimError(reason: .intentRequiresToken)) {
            try await stable.authorize(principal: paneClaim, request: request("native.session.event", target: .app))
        }
    }

    @Test("pane-agent routing admits the provider-session methods by name without a pane target")
    func paneAgentRoutingAdmitsProviderSession() throws {
        let fixture = BuiltInMethodRegistrationsFixture()
        let registry = try makeTestAppIPCMethodRegistry(
            registrations: fixture.registrations(), recognizedCommands: [], channel: .stable)
        for name in Self.methodNames {
            #expect(registry.paneAgentRoutingRefusal(methodName: name, parameters: nil) == nil)
        }
    }

    // MARK: Fixtures

    enum ClaimCase: String, CaseIterable, Sendable {
        case missing, blankSession, otherProvider, otherConversation

        var claim: IPCSessionClaim? {
            switch self {
            case .missing: nil
            case .blankSession: .init(provider: IPCNativeSessionProvider.claudeCode, sessionId: " ")
            case .otherProvider:
                .init(
                    provider: IPCNativeSessionProvider.codex,
                    sessionId: AppIPCNativeRequestRegistrationTests.conversationId)
            case .otherConversation: .init(provider: IPCNativeSessionProvider.claudeCode, sessionId: "other")
            }
        }
    }

    private static let matchingClaim = IPCSessionClaim(
        provider: IPCNativeSessionProvider.claudeCode, sessionId: conversationId)

    private func eventParams(
        provider: IPCSessionProviderIdentity = Self.claude,
        toolSignature: String? = nil
    ) -> IPCNativeSessionEventParams {
        IPCNativeSessionEventParams(
            provider: provider,
            event: IPCSessionEventIdentity(
                name: .permission, conversationId: Self.conversationId, turnId: "turn-1", requestId: nil,
                toolId: nil, subagentId: nil, occurrenceId: UUIDv7.generate()),
            toolSignature: toolSignature, correlationId: UUIDv7.generate())
    }

    private func askParams(
        form: IPCPaneAskForm, requestId: UUID = UUIDv7.generate(), turnId: String? = nil
    ) -> IPCNativeRequestAskParams {
        IPCNativeRequestAskParams(
            requestId: requestId, provider: Self.claude, conversationId: Self.conversationId, turnId: turnId,
            toolId: nil,
            toolSignature: nil, toolName: "Read", body: "Read /tmp/file", reason: .approval, form: form,
            deadline: Date(timeIntervalSinceReferenceDate: 1000), correlationId: UUIDv7.generate())
    }

    private func parameters(for name: String, fixture: BuiltInMethodRegistrationsFixture) throws -> JSONValue {
        name == "native.request.ask"
            ? try fixture.jsonValue(askParams(form: .approval)) : try fixture.jsonValue(eventParams())
    }

    private func request(_ name: String, target: IPCTargetScope) -> AppIPCMethodAuthorizationRequest {
        AppIPCMethodAuthorizationRequest(
            methodName: name, requiredPrivileges: [.sessionReportWrite], dataScope: .sessionReport, target: target)
    }

    private func authorizationService(
        fixture: BuiltInMethodRegistrationsFixture, registrations: [AnyAppIPCMethodRegistration],
        channel: AgentStudioIPCChannel
    ) throws -> AuthorizationService {
        AuthorizationService(
            methodRegistry: try makeTestAppIPCMethodRegistry(
                registrations: registrations, recognizedCommands: [], channel: channel),
            grantLedger: GrantLedger(), canonicalizer: PermissionScopeCanonicalizer(),
            ownPaneScopePort: StaticOwnPaneScopePort(),
            agentAuthorizationTelemetry: RecordingAgentAuthorizationTelemetry())
    }

    private func localPrincipal(runtimeId: UUID, claim: IPCSessionClaim?) -> IPCPrincipal {
        IPCPrincipal(
            principalId: UUIDv7.generate(), runtimeId: runtimeId, accessMode: .agentStudioOnly, kind: .sameUIDLocal,
            approvalAuthority: .noApprovalAuthority, sessionClaim: claim, sessionGrant: nil)
    }

    private func panePrincipal(runtimeId: UUID, claim: IPCSessionClaim?) -> IPCPrincipal {
        IPCPrincipal(
            principalId: UUIDv7.generate(), runtimeId: runtimeId, accessMode: .agentStudioOnly,
            kind: .spawnedPaneAgent(boundPaneId: UUIDv7.generate().uuidString, boundWorkspaceId: UUIDv7.generate()),
            approvalAuthority: .noApprovalAuthority, sessionClaim: claim, sessionGrant: nil)
    }
}

/// Records what reached the port. It answers immediately: the live waiting,
/// lease and native settlement belong to the parent's port and its tests.
actor RecordingNativeRequestsPort: AppIPCNativeRequestsPort {
    struct Event: Sendable {
        let params: IPCNativeSessionEventParams
        let principal: IPCPrincipal
        let peer: AppIPCPeerProcess?
    }

    private let correlationOverride: UUID?
    private let outcome: IPCPaneAskOutcome
    private var events: [Event] = []
    private var asks: [IPCNativeRequestAskParams] = []
    private var endCauses: [AppIPCConnectionEndCause] = []

    init(correlationOverride: UUID? = nil, outcome: IPCPaneAskOutcome = .expired) {
        self.correlationOverride = correlationOverride
        self.outcome = outcome
    }

    func reportSessionEvent(
        _ params: IPCNativeSessionEventParams, principal: IPCPrincipal, peerProcess: AppIPCPeerProcess?
    ) async throws -> IPCNativeSessionEventResult {
        events.append(Event(params: params, principal: principal, peer: peerProcess))
        return IPCNativeSessionEventResult(
            disposition: .accepted, correlationId: correlationOverride ?? params.correlationId)
    }

    func askRequest(
        _ params: IPCNativeRequestAskParams, principal: IPCPrincipal, peerProcess: AppIPCPeerProcess?,
        connectionEndCause: @escaping @Sendable () -> AppIPCConnectionEndCause
    ) async throws -> IPCPaneAskOutcome {
        asks.append(params)
        endCauses.append(connectionEndCause())
        return outcome
    }

    func eventCount() -> Int { events.count }
    func askCount() -> Int { asks.count }
    func lastEvent() -> Event? { events.last }
    func observedEndCauses() -> [AppIPCConnectionEndCause] { endCauses }
}
