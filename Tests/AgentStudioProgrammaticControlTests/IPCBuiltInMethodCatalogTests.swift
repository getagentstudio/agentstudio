import AgentStudioPrimitives
import AgentStudioProgrammaticControl
import Foundation
import Testing

@Suite("IPC built-in typed method catalog")
struct IPCBuiltInMethodCatalogTests {
    @Test("catalog exposes unique static methods in name order")
    func catalogHasExactStaticSurface() throws {
        let catalog = try makeCatalog(waitMaximum: 9)
        let names = catalog.erasedDescriptors.map(\.metadata.name)

        #expect(names == expectedStaticMethodNames)
        #expect(Set(names).count == 66)
        #expect(names == names.sorted())
    }

    @Test("every static descriptor carries at least one validated typed example")
    func everyDescriptorHasTypedExamples() throws {
        let catalog = try makeCatalog(waitMaximum: 9)

        for descriptor in catalog.erasedDescriptors {
            #expect(!descriptor.metadata.examples.isEmpty)
            _ = try descriptor.catalogEntrySchema.decode(
                IPCMethodCatalogEntry.self,
                from: JSONEncoder().encode(descriptor.metadata)
            )
        }
    }

    @Test("All guarded terminal and layout methods describe approval failures")
    func guardedMethodsDocumentApprovalFailures() throws {
        let catalog = try makeCatalog(waitMaximum: 9)
        let command = try IPCCommandMethodComposition.compiledExecute()
        let methods = catalog.erasedDescriptors.map(\.metadata)
        let errorsByMethod = Dictionary(
            uniqueKeysWithValues: methods.map { ($0.name, $0.documentedErrors) }
                + [(command.name, command.documentedErrors)])
        let guardedMethods = [
            "terminal.send", "terminal.status", "terminal.snapshot", "terminal.wait",
            "pane.focus", "pane.split", "pane.close", "drawer.toggle", "drawer.addPane", "command.execute",
        ]
        let approvalReasons: Set<String> = ["approvalDenied", "approvalExpired", "outsideGrantScope"]

        for method in guardedMethods {
            let errors = try #require(errorsByMethod[method])
            #expect(approvalReasons.isSubset(of: Set(errors.map(\.reason))), "\(method) drops a structured refusal")
        }
    }

    @Test("debug-only methods stay separate from established and agent-eligible all-channel methods")
    func exposureMatchesSettledChannelBoundary() throws {
        let catalog = try makeCatalog(waitMaximum: 9)
        let ordinaryNames = Set(
            catalog.erasedDescriptors
                .filter { $0.metadata.exposure == .allChannels }
                .map(\.metadata.name)
        )

        #expect(ordinaryNames == ordinaryMethodNames)
        #expect(
            catalog.erasedDescriptors
                .filter { !ordinaryMethodNames.contains($0.metadata.name) }
                .allSatisfy { $0.metadata.exposure == .debugTesting }
        )
        #expect(catalog.systemAndAuth.systemPing.principalAvailability == .preAuthentication)
        #expect(catalog.systemAndAuth.authLogin.principalAvailability == .preAuthentication)
        #expect(catalog.systemAndAuth.authStatus.principalAvailability == .preAuthentication)
        #expect(
            catalog.erasedDescriptors.filter { $0.metadata.principalAvailability == .preAuthentication }
                .map(\.metadata.name).sorted() == [
                    "auth.claimLocalSession", "auth.login", "auth.status", "system.ping",
                ])
        #expect(
            catalog.erasedDescriptors.filter { $0.metadata.responseDelivery == .subscription }
                .map(\.metadata.name) == ["events.subscribe"]
        )
    }

    @Test("every built-in method declares the A1 agent eligibility inventory")
    func everyMethodDeclaresAgentEligibility() throws {
        let catalog = try makeCatalog(waitMaximum: 9)
        let declared = Dictionary(
            uniqueKeysWithValues: catalog.erasedDescriptors.map { ($0.metadata.name, $0.metadata.agentEligibility) }
        )

        #expect(declared == expectedAgentEligibility)
        #expect(
            catalog.erasedDescriptors
                .filter { $0.metadata.agentEligibility?.requiresAllChannelExposure == true }
                .allSatisfy { $0.metadata.exposure == .allChannels }
        )
        #expect(
            catalog.erasedDescriptors
                .filter { $0.metadata.name.hasPrefix("bridge.") || $0.metadata.name.hasPrefix("sidebar.") }
                .allSatisfy { $0.metadata.agentEligibility == .notYetAllowed }
        )
    }

    @Test("Pane and native request methods declare their exact privileges, scope and shared service owner")
    func paneContextMethodsDeclareExactOwnership() throws {
        let catalog = try makeCatalog(waitMaximum: 9)
        let descriptors = catalog.erasedDescriptors.map(\.metadata)
            .filter { $0.executionOwner == .paneContextService }
        let expectedPrivileges: [String: [IPCPrivilegeClass]] = [
            "native.request.ask": [.sessionReportWrite],
            "native.session.event": [.sessionReportWrite],
            "pane.context.get": [.paneContextRead],
            "pane.line.set": [.paneContextWrite],
            "pane.message.ask": [.paneContextWrite],
            "pane.message.changes": [.paneContextWrite],
            "pane.message.send": [.paneContextWrite],
            "pane.message.withdraw": [.paneContextWrite],
            "pane.title.set": [.paneContextWrite],
            "pane.writer.claimEpoch": [.paneContextWrite],
        ]
        let actualPrivileges = Dictionary(uniqueKeysWithValues: descriptors.map { ($0.name, $0.requiredPrivileges) })
        #expect(actualPrivileges == expectedPrivileges)
        for descriptor in descriptors {
            let native = ["native.request.ask", "native.session.event"].contains(descriptor.name)
            #expect(descriptor.agentEligibility == (native ? .providerSession : .ownPane))
            #expect(descriptor.exposure == .allChannels)
            #expect(descriptor.allowedTargetKinds == (native ? [] : [.pane]))
            #expect(descriptor.dataScope == (native ? .sessionReport : .paneContext))
            #expect(descriptor.principalAvailability == .authenticated)
            let mutates = descriptor.name != "pane.context.get"
            #expect(descriptor.isMutating == mutates)
            #expect(descriptor.correlationPolicy == (mutates ? .required : .notAccepted))
        }
    }

    @Test("discovery reports eligibility and omits it for established v2 methods")
    func discoveryEncodesEligibility() throws {
        let catalog = try makeCatalog(waitMaximum: 9)
        let byName = Dictionary(uniqueKeysWithValues: catalog.erasedDescriptors.map { ($0.metadata.name, $0) })
        let drawerAddPane = try #require(byName["drawer.addPane"])
        let sessionEvent = try #require(byName["session.event"])

        let eligibleFields = try encodedFields(drawerAddPane.metadata)
        let establishedFields = try encodedFields(sessionEvent.metadata)

        #expect(eligibleFields["agentEligibility"] as? String == "ownPane")
        #expect(establishedFields["agentEligibility"] == nil)
        for descriptor in [drawerAddPane, sessionEvent] {
            let decoded = try descriptor.catalogEntrySchema.decode(
                IPCMethodCatalogEntry.self, from: JSONEncoder().encode(descriptor.metadata))
            #expect(decoded.agentEligibility == descriptor.metadata.agentEligibility)
        }
    }

    private func encodedFields(_ entry: IPCMethodCatalogEntry) throws -> [String: Any] {
        try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any]
        )
    }

    @Test("excluded and dynamic methods do not enter the static catalog")
    func deferredAndDynamicMethodsAreAbsent() throws {
        let names = Set(try makeCatalog(waitMaximum: 9).erasedDescriptors.map(\.metadata.name))
        let excludedNames: Set<String> = [
            "system.capabilities",
            "command.list",
            "command.execute",
            "permission.request",
            "permission.requestStatus",
            "permission.grantStatus",
            "permission.pendingApprovals",
            "permission.resolveRequest",
            "session.bind",
            "file.open",
        ]

        #expect(names.isDisjoint(with: excludedNames))
    }

    @Test("the advertised wait intake admits finite nonnegative values without an upper bound")
    func terminalWaitLeavesLimitToServer() throws {
        let descriptor = try makeCatalog(waitMaximum: 9).terminal.terminalWait
        let decoded = try descriptor.decodeParameters(
            from: Data(#"{"handle":"self","condition":"titleChanged","timeoutSeconds":10}"#.utf8))
        #expect(decoded.timeoutSeconds == 10)
        #expect(throws: IPCSchemaValidationError.self) {
            try descriptor.decodeParameters(
                from: Data(#"{"handle":"self","condition":"titleChanged","timeoutSeconds":-1}"#.utf8))
        }
    }

    @Test("the advertised wait schema pins the S5 clamp and report contract")
    func advertisedWaitSchemaPinsClampContract() throws {
        let descriptor = try makeCatalog(waitMaximum: 9).terminal.terminalWait
        guard case .object(let selectorFields) = try IPCPaneSelectorParams.ipcSchema() else {
            Issue.record("pane selector contract must be an object")
            return
        }
        let paneField = try #require(selectorFields.first { $0.name == "handle" })
        let schema = IPCJSONSchema.object(fields: [
            paneField,
            .init(
                name: "condition", description: "Terminal condition to observe",
                schema: try IPCTerminalWaitCondition.ipcSchema()),
            .init(
                name: "timeoutSeconds",
                description:
                    "Finite nonnegative wait duration in seconds; the server clamps to its policy maximum and reports the effective timeout",
                schema: .number(minimum: 0)),
            .optional(
                "afterSequence", description: "Observe only events after this terminal sequence",
                schema: IPCSchemaScalars.unsignedInteger),
        ])
        #expect(try descriptor.contract.parameterSchema.jsonSchemaData() == schema.jsonSchemaData())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        #expect(try encoder.encode(descriptor.contract.parameterSchema) == encoder.encode(schema))
        guard case .object(let resultFields) = descriptor.contract.resultSchema else {
            Issue.record("wait response must be a flat object")
            return
        }
        #expect(resultFields.first { $0.name == "timeoutSeconds" }?.schema == .number(minimum: 0))
        #expect(resultFields.first { $0.name == "timeoutSeconds" }?.presence == .required)
        #expect(resultFields.first { $0.name == "wasClamped" }?.schema == .boolean)
        #expect(resultFields.first { $0.name == "wasClamped" }?.presence == .required)
    }

    @Test("local wait validation matches the advertised finite nonnegative intake")
    func localWaitValidationMatchesAdvertisedIntake() throws {
        let entry = try #require(IPCBuiltInMethodIndex().entry(named: "terminal.wait"))
        let local = try entry.makeRepresentation(inputs: .init(examples: fixtureContext)).erasedDescriptor
        let abovePolicy = Data(#"{"handle":"self","condition":"titleChanged","timeoutSeconds":10}"#.utf8)
        _ = try local.normalizeParameters(abovePolicy)
        _ = try makeCatalog(waitMaximum: 9).terminal.terminalWait.decodeParameters(from: abovePolicy)
        #expect(throws: IPCSchemaValidationError.self) {
            try local.normalizeParameters(
                Data(#"{"handle":"self","condition":"titleChanged","timeoutSeconds":-1}"#.utf8))
        }
        guard case .object(let fields) = local.metadata.parameterSchema else {
            Issue.record("local wait parameters must be an object")
            return
        }
        #expect(fields.first { $0.name == "timeoutSeconds" }?.schema == .number(minimum: 0))
    }

    @Test("terminal wait documents timeout and replay-gap runtime failures")
    func terminalWaitDocumentsTimeoutAndReplayGap() throws {
        let catalog = try makeCatalog(waitMaximum: 9)
        let documentedErrors = Dictionary(
            uniqueKeysWithValues: catalog.terminal.terminalWait.documentedErrors.map {
                ($0.reason, $0.description)
            }
        )

        #expect(documentedErrors["timeout"] == "The condition was not observed before the bounded timeout")
        #expect(documentedErrors["replayGap"] == "Events after `afterSequence` are no longer retained")
    }

    @Test("Bridge search retains text default and the 4096 UTF-16-unit limit")
    func bridgeSearchPreservesExistingWireRules() throws {
        let catalog = try makeCatalog(waitMaximum: 9)
        let descriptor = catalog.bridge.control.bridgeFileTreeSearch
        let correlationId = fixtureContext.correlationId
        let maximumText = String(repeating: "👋", count: 2048)
        let valid = try descriptor.decodeParameters(
            from: encodedObject([
                "handle": "self",
                "searchText": maximumText,
                "correlationId": correlationId.uuidString,
            ])
        )

        #expect(valid.searchMode == .text)
        #expect(valid.searchText.utf16.count == 4096)
        #expect(throws: IPCSchemaValidationError.self) {
            try descriptor.decodeParameters(
                from: encodedObject([
                    "handle": "self",
                    "searchText": maximumText + "x",
                    "correlationId": correlationId.uuidString,
                ])
            )
        }
    }

    @Test("curated relationship inputs are retained without a command identity table")
    func curatedRelationshipsComeFromInputs() throws {
        let catalog = try makeCatalog(waitMaximum: 9)

        #expect(catalog.layout.paneFocus.commandRelationship == relationships.paneFocus)
        #expect(catalog.layout.paneClose.commandRelationship == relationships.paneClose)
        #expect(catalog.layout.drawerToggle.commandRelationship == relationships.drawerToggle)
        #expect(catalog.layout.drawerAddPane.commandRelationship == relationships.drawerAddPane)
        #expect(catalog.bridge.review.bridgeDiffLoad.commandRelationship == relationships.bridgeDiffLoad)
        #expect(catalog.bridge.review.bridgeFileViewOpen.commandRelationship == relationships.bridgeFileViewOpen)
        #expect(catalog.layout.paneSplit.commandRelationship == .noInteractiveIdentity)
        #expect(catalog.terminal.terminalSend.commandRelationship == .noInteractiveIdentity)
        #expect(catalog.presentationAndSidebar.uiCommandBarOpen.commandRelationship == .noInteractiveIdentity)
    }

    @Test("mutating descriptors enforce their declared correlation contract")
    func mutationsRequireDeclaredCorrelation() throws {
        let catalog = try makeCatalog(waitMaximum: 9)
        let mutatingDescriptors = catalog.erasedDescriptors.filter(\.metadata.isMutating)

        #expect(Set(mutatingDescriptors.map(\.metadata.name)) == mutatingMethodNames)
        for descriptor in mutatingDescriptors {
            #expect(descriptor.metadata.correlationPolicy == .required)
            let metadataObject = try #require(
                JSONSerialization.jsonObject(
                    with: JSONEncoder().encode(descriptor.metadata)
                ) as? [String: Any]
            )
            let examples = try #require(metadataObject["examples"] as? [[String: Any]])
            var parameters = try #require(examples.first?["parameters"] as? [String: Any])
            parameters.removeValue(forKey: "correlationId")
            #expect(throws: IPCSchemaValidationError.self) {
                try descriptor.metadata.parameterSchema.normalize(
                    JSONSerialization.data(withJSONObject: parameters)
                )
            }
        }
    }

    @Test("selected result boundaries distinguish reads admission presentation and applied layout")
    func resultBoundariesMatchOwners() throws {
        let catalog = try makeCatalog(waitMaximum: 9)

        #expect(catalog.terminal.terminalSend.resultSemantics == .accepted)
        #expect(catalog.terminal.terminalWait.resultSemantics == .accepted)
        #expect(catalog.bridge.control.bridgeDiffScrollToFile.resultSemantics == .accepted)
        #expect(catalog.bridge.control.bridgeFileTreeSearch.resultSemantics == .accepted)
        #expect(catalog.presentationAndSidebar.uiCommandBarOpen.resultSemantics == .presented)
        #expect(catalog.presentationAndSidebar.uiArrangementsOpen.resultSemantics == .presented)
        #expect(catalog.layout.paneSplit.resultSemantics == .applied)
        #expect(catalog.bridge.telemetry.bridgeTelemetrySnapshot.resultSemantics == .applied)
    }

    private var relationships: IPCBuiltInMethodRelationshipInputs {
        IPCBuiltInMethodCatalogTestFixture.relationships
    }

    private var fixtureContext: IPCBuiltInMethodExampleContext {
        IPCBuiltInMethodCatalogTestFixture.makeExampleContext()
    }

    private func makeCatalog(waitMaximum: Double) throws -> IPCBuiltInMethodCatalog {
        try IPCBuiltInMethodCatalog(inputs: IPCBuiltInMethodCatalogTestFixture.makeInputs())
    }

    private func encodedObject(_ value: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    }

    /// Established Agent IPC v2 methods plus every method a pane agent may
    /// run in A1: agents reach eligible methods on every channel.
    private var ordinaryMethodNames: Set<String> {
        [
            "actions.run",
            "actions.status",
            "auth.claimLocalSession",
            "auth.login",
            "auth.status",
            "drawer.addPane",
            "drawer.browse",
            "events.subscribe",
            "events.unsubscribe",
            "native.request.ask",
            "native.session.event",
            "pane.close",
            "pane.context.get",
            "pane.current",
            "pane.line.set",
            "pane.list",
            "pane.message.ask",
            "pane.message.changes",
            "pane.message.send",
            "pane.message.withdraw",
            "pane.restore",
            "pane.snapshot",
            "pane.start",
            "pane.title.set",
            "pane.writer.claimEpoch",
            "session.event",
            "session.query",
            "session.refusal",
            "session.status",
            "system.identify",
            "system.ping",
            "system.version",
            "tab.list",
            "terminal.send",
            "terminal.snapshot",
            "terminal.status",
            "terminal.wait",
            "window.current",
            "window.list",
            "workspace.current",
            "workspace.list",
        ]
    }

    /// The Program Design's A1 eligibility inventory. `nil` marks an
    /// established v2 method whose admission is unchanged.
    private var expectedAgentEligibility: [String: IPCAgentEligibility?] {
        let ownPane: [String] = [
            "drawer.addPane", "pane.close", "pane.snapshot",
            "pane.context.get", "pane.line.set", "pane.message.ask", "pane.message.changes",
            "pane.message.send", "pane.message.withdraw", "pane.title.set", "pane.writer.claimEpoch",
            "terminal.send", "terminal.snapshot", "terminal.status", "terminal.wait",
        ]
        let anyTarget: [String] = [
            "actions.run", "actions.status", "pane.restore", "pane.start",
            "drawer.browse", "pane.current", "pane.list", "system.identify", "system.ping", "system.version",
            "tab.list", "window.current", "window.list", "workspace.current", "workspace.list",
        ]
        let established: [String] = [
            "auth.claimLocalSession", "auth.login", "auth.status", "events.subscribe", "events.unsubscribe",
            "session.event", "session.query", "session.refusal",
            "session.status",
        ]
        var inventory: [String: IPCAgentEligibility?] = [:]
        for name in expectedStaticMethodNames { inventory[name] = .some(.notYetAllowed) }
        for name in ownPane { inventory[name] = .some(.ownPane) }
        for name in anyTarget { inventory[name] = .some(.anyTarget) }
        for name in established { inventory[name] = .some(nil) }
        for name in ["native.request.ask", "native.session.event"] { inventory[name] = .some(.providerSession) }
        return inventory
    }

    private var mutatingMethodNames: Set<String> {
        [
            "actions.run",
            "pane.restore",
            "pane.start",
            "bridge.diff.collapseFile",
            "bridge.diff.expandFile",
            "bridge.diff.load",
            "bridge.diff.refresh",
            "bridge.diff.scrollToFile",
            "bridge.diff.selectFile",
            "bridge.fileTree.revealPath",
            "bridge.fileTree.search",
            "bridge.fileTree.setFilter",
            "bridge.fileView.open",
            "bridge.fileView.showMarkdownPreview",
            "bridge.telemetry.flush",
            "drawer.addPane",
            "drawer.browse",
            "drawer.toggle",
            "events.subscribe",
            "events.unsubscribe",
            "native.request.ask",
            "native.session.event",
            "pane.close",
            "pane.focus",
            "pane.line.set",
            "pane.message.ask",
            "pane.message.changes",
            "pane.message.send",
            "pane.message.withdraw",
            "pane.split",
            "pane.title.set",
            "pane.writer.claimEpoch",
            "session.event",
            "session.refusal",
            "session.status",
            "terminal.send",
            "ui.arrangements.open",
            "ui.commandBar.open",
            "window.resize",
        ]
    }

    private var expectedStaticMethodNames: [String] {
        [
            "actions.run",
            "actions.status",
            "auth.claimLocalSession",
            "auth.login",
            "auth.status",
            "bridge.diff.collapseFile",
            "bridge.diff.expandFile",
            "bridge.diff.getPackage",
            "bridge.diff.load",
            "bridge.diff.refresh",
            "bridge.diff.renderState",
            "bridge.diff.scrollToFile",
            "bridge.diff.selectFile",
            "bridge.fileTree.revealPath",
            "bridge.fileTree.search",
            "bridge.fileTree.setFilter",
            "bridge.fileView.getContent",
            "bridge.fileView.open",
            "bridge.fileView.showMarkdownPreview",
            "bridge.telemetry.flush",
            "bridge.telemetry.snapshot",
            "drawer.addPane",
            "drawer.browse",
            "drawer.toggle",
            "events.subscribe",
            "events.unsubscribe",
            "native.request.ask",
            "native.session.event",
            "pane.close",
            "pane.context.get",
            "pane.current",
            "pane.focus",
            "pane.line.set",
            "pane.list",
            "pane.message.ask",
            "pane.message.changes",
            "pane.message.send",
            "pane.message.withdraw",
            "pane.restore",
            "pane.snapshot",
            "pane.split",
            "pane.start",
            "pane.title.set",
            "pane.writer.claimEpoch",
            "session.event",
            "session.query",
            "session.refusal",
            "session.status",
            "sidebar.grouping.get",
            "sidebar.surface.get",
            "system.identify",
            "system.ping",
            "system.version",
            "tab.list",
            "terminal.send",
            "terminal.snapshot",
            "terminal.status",
            "terminal.wait",
            "ui.arrangements.open",
            "ui.commandBar.open",
            "window.current",
            "window.list",
            "window.render",
            "window.resize",
            "workspace.current",
            "workspace.list",
        ]
    }
}
