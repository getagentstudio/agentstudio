import Foundation

private enum ActionControlFields {
    static let uuid = IPCSchemaScalars.uuid
    static let text = IPCJSONSchema.string()
    static let positiveInt = IPCJSONSchema.integer(minimum: 1, maximum: IPCSchemaScalars.maximumExactInteger)
    static let correlation = IPCObjectField(
        name: "correlationId", description: "UUIDv7 identifying this request", schema: uuid)

    static func tagged(_ kind: String, _ fields: [IPCObjectField]) -> IPCJSONSchema {
        .object(fields: [.init(name: "kind", description: "Variant", schema: .string(allowedValues: [kind]))] + fields)
    }

    static func field(_ name: String, _ description: String, _ schema: IPCJSONSchema) -> IPCObjectField {
        .init(name: name, description: description, schema: schema)
    }

    static func paneID(_ name: String = "paneId") -> IPCObjectField { field(name, "Durable pane UUID", uuid) }

    static let receipt = [
        field("requestId", "Server request UUID", uuid),
        correlation,
        .optional("grantedSessionToken", description: "New session credential returned once", schema: text),
        .optional(
            "grantExpiresAt", description: "Grant expiry in Foundation reference-date seconds", schema: .number()),
    ]
}

extension IPCAgentPreset: IPCSchemaProviding {}
extension IPCActionFailureReason: IPCSchemaProviding {}
extension IPCPaneRecoveryState: IPCSchemaProviding {}
extension IPCActionStatusResult.Phase: IPCSchemaProviding {}

extension IPCPaneLaunchSpec: IPCSchemaProviding {
    package static func ipcSchema() throws -> IPCJSONSchema {
        let arguments = IPCJSONSchema.array(items: .string())
        return .oneOf([
            ActionControlFields.tagged(
                "preset",
                [
                    .init(name: "agent", description: "Agent preset", schema: try IPCAgentPreset.ipcSchema()),
                    .init(name: "extraArgs", description: "Additional argument vector", schema: arguments),
                ]),
            ActionControlFields.tagged(
                "command",
                [
                    .init(
                        name: "executable", description: "Executable name or path", schema: .string(minimumLength: 1)),
                    .init(name: "args", description: "Argument vector", schema: arguments),
                ]),
        ])
    }
}

extension IPCPanePlacement: IPCSchemaProviding {
    package static func ipcSchema() throws -> IPCJSONSchema {
        .oneOf([
            ActionControlFields.tagged(
                "newTab",
                [
                    .init(
                        name: "workspaceId", description: "Destination workspace UUID", schema: ActionControlFields.uuid
                    )
                ]),
            ActionControlFields.tagged(
                "split",
                [
                    ActionControlFields.paneID("targetPaneId"),
                    .init(name: "direction", description: "Split side", schema: try IPCPaneSplitDirection.ipcSchema()),
                ]),
            ActionControlFields.tagged("drawer", [ActionControlFields.paneID("parentPaneId")]),
        ])
    }
}

extension IPCPaneStartParams: IPCSchemaProviding {
    package static func ipcSchema() throws -> IPCJSONSchema {
        .object(fields: [
            .init(
                name: "placement", description: "Explicit pane destination", schema: try IPCPanePlacement.ipcSchema()),
            .init(name: "cwd", description: "Absolute working directory", schema: .string(minimumLength: 1)),
            .init(
                name: "launch",
                description:
                    "Agent preset (kind: preset, agent, extraArgs) or command (kind: command, executable, args)",
                schema: try IPCPaneLaunchSpec.ipcSchema()),
            .optional("label", description: "Human-readable pane label", schema: .string()),
            ActionControlFields.correlation,
        ])
    }
}

extension IPCPaneRestoreParams: IPCSchemaProviding {
    package static func ipcSchema() throws -> IPCJSONSchema {
        .object(fields: [
            .optional("workspaceId", description: "Workspace to recover", schema: ActionControlFields.uuid),
            .init(name: "paneIds", description: "Explicit pane UUIDs", schema: .array(items: ActionControlFields.uuid)),
            .init(name: "allowLiveDaemonStop", description: "Allow a confirmed live daemon stop", schema: .boolean),
            ActionControlFields.correlation,
        ])
    }
}

extension IPCActionBatchStep: IPCSchemaProviding {
    package static func ipcSchema() throws -> IPCJSONSchema {
        .object(fields: [
            .init(name: "stepIndex", description: "One-based step index", schema: ActionControlFields.positiveInt),
            .optional(
                "dependsOnStep", description: "Earlier prerequisite step index", schema: ActionControlFields.positiveInt
            ),
            .init(name: "method", description: "Guarded action method", schema: .string(minimumLength: 1)),
            .init(
                name: "parametersJSON", description: "Base64-encoded JSON parameters for this step",
                schema: .string(minimumLength: 1)),
        ])
    }
}

extension IPCActionBatchParams: IPCSchemaProviding {
    package static func ipcSchema() throws -> IPCJSONSchema {
        .object(fields: [
            ActionControlFields.correlation,
            .optional("reason", description: "Caller-supplied request rationale", schema: .string()),
            .optional(
                "waitTimeoutSeconds", description: "Approval timeout in seconds, capped at 300",
                schema: ActionControlFields.positiveInt),
            .init(
                name: "steps", description: "Actions in execution order",
                schema: .array(items: try IPCActionBatchStep.ipcSchema(), minimumCount: 1)),
        ])
    }
}

extension IPCActionStatusParams: IPCSchemaProviding {
    package static func ipcSchema() throws -> IPCJSONSchema {
        .object(fields: [ActionControlFields.correlation])
    }
}

extension IPCPaneStartResult: IPCSchemaProviding {
    package static func ipcSchema() throws -> IPCJSONSchema {
        let reason = ActionControlFields.field("reason", "Outcome reason", try IPCActionFailureReason.ipcSchema())
        return .oneOf([
            ActionControlFields.tagged(
                "started",
                [
                    ActionControlFields.paneID(),
                    .init(name: "tabId", description: "Owning tab UUID", schema: ActionControlFields.uuid),
                    .init(name: "workspaceId", description: "Owning workspace UUID", schema: ActionControlFields.uuid),
                    .init(name: "launchLabel", description: "Label of the launched invocation", schema: .string()),
                ]),
            ActionControlFields.tagged("failed", [reason]),
            ActionControlFields.tagged("refused", [reason]),
            ActionControlFields.tagged("uncertain", [ActionControlFields.paneID()]),
        ])
    }
}

extension IPCActionEntryOutcome: IPCSchemaProviding {
    package static func ipcSchema() throws -> IPCJSONSchema {
        let paneID = ActionControlFields.paneID()
        let reason = ActionControlFields.field("reason", "Outcome reason", try IPCActionFailureReason.ipcSchema())
        let recoveryFields: [IPCObjectField] = [
            paneID,
            .init(name: "scrollbackReplayed", description: "Whether scrollback replayed", schema: .boolean),
            .optional("resumedTool", description: "Trusted resume tool label", schema: .string()),
        ]
        let failureFields: [IPCObjectField] = [
            reason, .optional("detail", description: "Bounded outcome explanation", schema: .string()),
            .optional("paneId", description: "Addressed or created pane UUID", schema: ActionControlFields.uuid),
        ]
        return .oneOf([
            ActionControlFields.tagged(
                Kind.applied.rawValue,
                [
                    .init(name: "summary", description: "Effect that completed", schema: .string()),
                    .optional("createdPaneId", description: "Created pane UUID", schema: ActionControlFields.uuid),
                ]),
            ActionControlFields.tagged(Kind.restored.rawValue, recoveryFields),
            ActionControlFields.tagged(Kind.restarted.rawValue, recoveryFields),
            ActionControlFields.tagged(Kind.alreadyHealthy.rawValue, [paneID]),
            ActionControlFields.tagged(
                Kind.skippedStale.rawValue,
                [
                    .init(name: "targetId", description: "Reviewed target UUID", schema: .string()), reason,
                ]),
            ActionControlFields.tagged(
                Kind.dependencySkipped.rawValue,
                [
                    .init(
                        name: "dependsOnStep", description: "Unsuccessful prerequisite",
                        schema: ActionControlFields.positiveInt)
                ]),
            ActionControlFields.tagged(Kind.refused.rawValue, [reason]),
            ActionControlFields.tagged(Kind.failed.rawValue, failureFields),
            ActionControlFields.tagged(Kind.uncertain.rawValue, failureFields),
        ])
    }
}

extension IPCPaneStartReceipt: IPCSchemaProviding {
    package static func ipcSchema() throws -> IPCJSONSchema {
        .object(
            fields: ActionControlFields.receipt + [
                .init(
                    name: "result", description: "Settled pane launch result",
                    schema: try IPCPaneStartResult.ipcSchema())
            ])
    }
}

extension IPCActionBatchReceipt: IPCSchemaProviding {
    package static func ipcSchema() throws -> IPCJSONSchema {
        .object(
            fields: ActionControlFields.receipt + [
                .init(
                    name: "entries", description: "Action outcomes in execution order",
                    schema: .array(items: try IPCActionEntryOutcome.ipcSchema()))
            ])
    }
}

extension IPCActionStatusResult: IPCSchemaProviding {
    package static func ipcSchema() throws -> IPCJSONSchema {
        .object(fields: [
            .init(name: "phase", description: "Request phase", schema: try Phase.ipcSchema()),
            .optional("requestId", description: "Server request UUID", schema: ActionControlFields.uuid),
            ActionControlFields.correlation,
            .optional("startResult", description: "Settled start result", schema: try IPCPaneStartResult.ipcSchema()),
            .optional(
                "entries", description: "Settled restore or batch outcomes",
                schema: .array(items: try IPCActionEntryOutcome.ipcSchema())),
        ])
    }
}
