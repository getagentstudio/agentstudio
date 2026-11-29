import Foundation

package struct IPCLayoutMethodDescriptors: Sendable {
    package let paneFocus: IPCMethodDescriptor<IPCPaneControlParams, IPCPaneFocusResult>
    package let paneSplit: IPCMethodDescriptor<IPCPaneSplitParams, IPCPaneSplitResult>
    package let paneClose: IPCMethodDescriptor<IPCPaneCloseParams, IPCPaneCloseResult>
    package let drawerToggle: IPCMethodDescriptor<IPCDrawerToggleParams, IPCDrawerToggleResult>
    package let drawerAddPane: IPCMethodDescriptor<IPCDrawerAddPaneParams, IPCDrawerAddPaneResult>
    package let drawerBrowse: IPCMethodDescriptor<IPCDrawerBrowseParams, IPCDrawerBrowseResult>

    init(inputs: IPCBuiltInMethodCatalogInputs) throws {
        paneFocus = try Self.paneFocusEntry.makeDescriptor(inputs: inputs)
        paneSplit = try Self.paneSplitEntry.makeDescriptor(inputs: inputs)
        paneClose = try Self.paneCloseEntry.makeDescriptor(inputs: inputs)
        drawerToggle = try Self.drawerToggleEntry.makeDescriptor(inputs: inputs)
        drawerAddPane = try Self.drawerAddPaneEntry.makeDescriptor(inputs: inputs)
        drawerBrowse = try Self.drawerBrowseEntry.makeDescriptor(inputs: inputs)
    }

    init(representations: [String: any IPCMethodDescriptorRepresentation]) throws {
        paneFocus = try Self.paneFocusEntry.typedDescriptor(in: representations)
        paneSplit = try Self.paneSplitEntry.typedDescriptor(in: representations)
        paneClose = try Self.paneCloseEntry.typedDescriptor(in: representations)
        drawerToggle = try Self.drawerToggleEntry.typedDescriptor(in: representations)
        drawerAddPane = try Self.drawerAddPaneEntry.typedDescriptor(in: representations)
        drawerBrowse = try Self.drawerBrowseEntry.typedDescriptor(in: representations)
    }

    static let paneFocusEntry = IPCBuiltInMethodEntry<IPCPaneControlParams, IPCPaneFocusResult>(
        name: "pane.focus", summary: "Focus one explicit pane in an explicit workspace window context.",
        modelCalls: [],
        correlationPolicy: .required,
        agentEligibility: .notYetAllowed,
        makeDescriptor: { entryName, entrySummary, _, entryEligibility, inputs in
            let example = inputs.examples
            let relationship = inputs.relationships
            return try IPCBuiltInDescriptorSupport.mutation(
                name: entryName,
                description: entrySummary,
                parameters: IPCPaneControlParams(handle: "self", correlationId: example.correlationId),
                result: IPCPaneFocusResult(paneId: example.paneId, focused: true),
                metadata: .init(
                    privilege: .layoutMutate,
                    dataScope: .paneContext,
                    targetKinds: [.pane],
                    relationship: relationship.paneFocus,
                    owner: .workspaceAction,
                    errors: Self.guardedLayoutErrors,
                    agentEligibility: entryEligibility)
            )
        })

    static let paneSplitEntry = IPCBuiltInMethodEntry<IPCPaneSplitParams, IPCPaneSplitResult>(
        name: "pane.split", summary: "Split one explicit pane in the requested direction.",
        modelCalls: [],
        correlationPolicy: .required,
        agentEligibility: .notYetAllowed,
        makeDescriptor: { entryName, entrySummary, _, entryEligibility, inputs in
            let example = inputs.examples
            return try IPCBuiltInDescriptorSupport.mutation(
                name: entryName,
                description: entrySummary,
                parameters: IPCPaneSplitParams(
                    handle: "self",
                    direction: .right,
                    correlationId: example.correlationId
                ),
                result: IPCPaneSplitResult(
                    targetPaneId: example.paneId,
                    direction: .right,
                    correlationId: example.correlationId
                ),
                metadata: .init(
                    privilege: .layoutMutate,
                    dataScope: .paneContext,
                    targetKinds: [.pane],
                    owner: .workspaceAction,
                    errors: Self.guardedLayoutErrors,
                    agentEligibility: entryEligibility)
            )
        })

    static let paneCloseEntry = IPCBuiltInMethodEntry<IPCPaneCloseParams, IPCPaneCloseResult>(
        name: "pane.close", summary: "Close one explicit pane.",
        modelCalls: [],
        correlationPolicy: .required,
        agentEligibility: .ownPane,
        makeDescriptor: { entryName, entrySummary, _, entryEligibility, inputs in
            let example = inputs.examples
            let relationship = inputs.relationships
            return try IPCBuiltInDescriptorSupport.mutation(
                name: entryName,
                description: entrySummary,
                parameters: IPCPaneCloseParams(handle: "self", correlationId: example.correlationId),
                result: IPCPaneCloseResult(paneId: example.paneId, correlationId: example.correlationId),
                metadata: .init(
                    privilege: .layoutMutate,
                    dataScope: .paneContext,
                    targetKinds: [.pane],
                    relationship: relationship.paneClose,
                    owner: .workspaceAction,
                    errors: Self.guardedLayoutErrors,
                    exposure: .allChannels,
                    agentEligibility: entryEligibility)
            )
        })

    static let drawerToggleEntry = IPCBuiltInMethodEntry<IPCDrawerToggleParams, IPCDrawerToggleResult>(
        name: "drawer.toggle", summary: "Toggle the drawer belonging to one explicit parent pane.",
        modelCalls: [],
        correlationPolicy: .required,
        agentEligibility: .notYetAllowed,
        makeDescriptor: { entryName, entrySummary, _, entryEligibility, inputs in
            let example = inputs.examples
            let relationship = inputs.relationships
            return try IPCBuiltInDescriptorSupport.mutation(
                name: entryName,
                description: entrySummary,
                parameters: IPCDrawerToggleParams(
                    parentPaneHandle: "self",
                    correlationId: example.correlationId
                ),
                result: IPCDrawerToggleResult(
                    parentPaneId: example.paneId,
                    correlationId: example.correlationId
                ),
                metadata: .init(
                    privilege: .layoutMutate,
                    dataScope: .paneContext,
                    targetKinds: [.pane],
                    relationship: relationship.drawerToggle,
                    owner: .workspaceAction,
                    errors: Self.guardedLayoutErrors,
                    agentEligibility: entryEligibility)
            )
        })

    static let drawerAddPaneEntry = IPCBuiltInMethodEntry<IPCDrawerAddPaneParams, IPCDrawerAddPaneResult>(
        name: "drawer.addPane",
        summary: "Add a terminal or browser to one explicit parent pane's drawer without expanding it or moving focus.",
        modelCalls: [],
        correlationPolicy: .required,
        agentEligibility: .ownPane,
        makeDescriptor: { entryName, entrySummary, _, entryEligibility, inputs in
            let example = inputs.examples
            let relationship = inputs.relationships
            return try IPCBuiltInDescriptorSupport.mutation(
                name: entryName,
                description:
                    entrySummary,
                parameters: IPCDrawerAddPaneParams(
                    parentPaneHandle: "self",
                    content: .browser(url: "https://example.com"),
                    correlationId: example.correlationId
                ),
                result: IPCDrawerAddPaneResult(
                    parentPaneId: example.paneId,
                    childPaneId: example.commandId,
                    correlationId: example.correlationId
                ),
                metadata: .init(
                    privilege: .layoutMutate,
                    dataScope: .paneContext,
                    targetKinds: [.pane],
                    relationship: relationship.drawerAddPane,
                    owner: .workspaceAction,
                    errors: Self.guardedLayoutErrors,
                    exposure: .allChannels,
                    agentEligibility: entryEligibility)
            )
        })

    private static let guardedLayoutErrors =
        [
            IPCBuiltInDescriptorSupport.invalidParams,
            IPCBuiltInDescriptorSupport.targetNotFound,
        ] + IPCBuiltInDescriptorSupport.guardedApprovalErrors

    static let drawerBrowseEntry = IPCBuiltInMethodEntry<IPCDrawerBrowseParams, IPCDrawerBrowseResult>(
        name: "drawer.browse",
        summary:
            "Open a web page or a local HTML file in a main pane's drawer browser, as a tab, without expanding the drawer or moving focus; posts one browser notice in that pane.",
        modelCalls: [],
        correlationPolicy: .required,
        agentEligibility: .anyTarget,
        makeDescriptor: { entryName, entrySummary, _, entryEligibility, inputs in
            let example = inputs.examples
            let relationship = inputs.relationships
            return try IPCBuiltInDescriptorSupport.mutation(
                name: entryName,
                description: entrySummary,
                parameters: IPCDrawerBrowseParams(
                    parentPaneHandle: example.paneId.uuidString,
                    page: .web(url: "https://example.com"),
                    correlationId: example.correlationId
                ),
                result: IPCDrawerBrowseResult(
                    parentPaneId: example.paneId,
                    childPaneId: example.commandId,
                    tab: .newTab,
                    notice: .posted,
                    correlationId: example.correlationId
                ),
                metadata: .init(
                    privilege: .layoutMutate,
                    dataScope: .paneContext,
                    targetKinds: [.pane],
                    relationship: relationship.drawerBrowse,
                    owner: .workspaceAction,
                    errors: [
                        IPCBuiltInDescriptorSupport.invalidParams, IPCBuiltInDescriptorSupport.targetNotFound,
                        drawerBrowseUnsupportedPage, drawerBrowseFileNotFound, drawerBrowseNoActiveWindow,
                        drawerBrowseNotMainPane,
                    ],
                    exposure: .allChannels,
                    agentEligibility: entryEligibility)
            )
        })

    /// The page refusals `drawer.browse` documents, so clients keep their reasons.
    static let drawerBrowseUnsupportedPage = IPCMethodErrorCase(
        reason: "unsupportedPage",
        description: "The page is neither an http or https URL nor an .html or .htm file."
    )
    static let drawerBrowseFileNotFound = IPCMethodErrorCase(
        reason: "fileNotFound",
        description: "The local HTML file does not exist."
    )
    static let drawerBrowseNotMainPane = IPCMethodErrorCase(
        reason: "notMainPane",
        description: "The target is a drawer child or a drawer terminal, not a main pane."
    )
    static let drawerBrowseNoActiveWindow = IPCMethodErrorCase(
        reason: "noActiveWindow",
        description: "Agent Studio has no current workspace window."
    )

    var descriptorRepresentations: [any IPCMethodDescriptorRepresentation] {
        get throws {
            let representations: [any IPCMethodDescriptorRepresentation] = try [
                IPCMethodDescriptorRepresentations(typedDescriptor: paneFocus),
                IPCMethodDescriptorRepresentations(typedDescriptor: paneSplit),
                IPCMethodDescriptorRepresentations(typedDescriptor: paneClose),
                IPCMethodDescriptorRepresentations(typedDescriptor: drawerToggle),
                IPCMethodDescriptorRepresentations(typedDescriptor: drawerAddPane),
                IPCMethodDescriptorRepresentations(typedDescriptor: drawerBrowse),
            ]
            return representations
        }
    }

    var erased: [IPCAnyMethodDescriptor] {
        get throws { try descriptorRepresentations.map(\.erasedDescriptor) }
    }
}
