import AgentStudioIPCTransport
import AgentStudioProgrammaticControl
import Foundation

package struct AgentStudioAppIPCRequestError: Error, Equatable, Sendable {
    package let code: Int
    package let message: String
    package let data: JSONValue?

    package init(code: Int, message: String, data: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }

    package static func invalidCommandArguments(_ correction: IPCSchemaValidationError) -> Self {
        .init(
            code: -32_602, message: "invalid arguments",
            data: .object([
                "reason": .string("invalidArguments"), "fieldPath": .string(correction.fieldPath),
                "expected": .string(correction.expected),
            ]))
    }

    package static func unknownCommand(commandId: String, closestMatches: [String]) -> Self {
        .init(
            code: -32_003, message: "unsupported capability",
            data: .object([
                "reason": .string("unknownCommand"), "commandId": .string(commandId),
                "closestMatches": .array(closestMatches.prefix(5).map(JSONValue.string)),
            ]))
    }

    static let unauthenticated = Self(code: -32_001, message: "unauthenticated")
    static let unauthorized = Self(
        code: -32_002, message: "unauthorized", data: .object(["reason": .string("unauthorized")])
    )
    static let connectionBusy = Self(
        code: -32_005, message: "unavailable",
        data: .object(["reason": .string("connectionBusy")])
    )
    static let methodNotFound = Self(
        code: -32_601,
        message: "method not found",
        data: .object([
            "reason": .string("unknownMethod"),
            "fieldPath": .string("$.method"),
            "catalogMethod": .string("system.capabilities"),
        ])
    )
    static let invalidParams = Self(code: -32_602, message: "invalid params")
    static let responseEncodingFailed = Self(code: -32_603, message: "response encoding failed")
}

extension AgentStudioAppIPCRequestError {
    package init(_ error: Error) {
        switch error {
        case let requestError as Self:
            self = requestError
        case let authorizationError as AuthorizationError:
            self.init(authorizationError)
        case let refusal as AppIPCPaneClaimError:
            self.init(
                code: -32_001, message: "unauthenticated",
                data: .object(["reason": .string(refusal.reason.rawValue)]))
        case let renderError as AppIPCWindowRenderError:
            self.init(renderError)
        case let queryError as AppIPCQueryError:
            self.init(queryError.reason)
        case let layoutError as AppIPCLayoutError:
            self.init(layoutError.reason)
        case let runtimeError as AppIPCRuntimeError:
            self.init(runtimeError.reason)
        case let commandError as AppIPCCommandError:
            self.init(commandError.reason)
        case let bridgeError as AppIPCBridgeError:
            self.init(bridgeError.reason)
        case let sessionsError as AppIPCSessionsError:
            self.init(sessionsError.reason)
        case let paneContextError as AppIPCPaneContextError:
            self.init(paneContextError)
        case is IPCPaneNumericEncodingError:
            self = Self(code: -32_603, message: "internal error", data: .object(["reason": .string("internalError")]))
        case let uiPresentationError as AppIPCUIPresentationError:
            self.init(uiPresentationError.reason)
        case let authError as AgentStudioIPCAuthenticationError:
            self.init(authError.reason)
        case let refusal as ActionApprovalBroker.Refusal:
            self.init(
                code: -32_013, message: "action approval did not authorize execution",
                data: .object(["reason": .string(refusal.rawValue)]))
        case let registrationError as AppIPCTypedMethodRegistrationError:
            switch registrationError {
            case .authenticationRequired: self = .unauthenticated
            case .methodNotExposed: self = .methodNotFound
            default: self = .invalidParams
            }
        case let schemaError as IPCSchemaValidationError:
            self.init(
                code: -32_602, message: "invalid params",
                data: .object([
                    "fieldPath": .string(schemaError.fieldPath),
                    "reason": .string(schemaError.reason.rawValue),
                    "expected": .string(schemaError.expected),
                ]))
        case is IPCTargetSelectorError:
            self = .invalidParams
        case is PermissionBrokerError, is IPCEventBrokerError:
            self = .unauthorized
        case is IPCHandleError:
            self = Self(code: -32_004, message: "target not found")
        case let frameError as NDJSONFrameError:
            self.init(frameError)
        default:
            self = Self(code: -32_603, message: "internal error")
        }
    }

    private init(_ error: AppIPCPaneContextError) {
        var details: [String: JSONValue] = ["reason": .string(error.reason.rawValue)]
        if let field = error.field { details["field"] = .string(field) }
        if let staleness = error.staleness {
            do {
                details["staleness"] = try JSONRPCCodec.encodeJSONValue(staleness)
            } catch {
                self = Self(
                    code: -32_603, message: "internal error", data: .object(["reason": .string("internalError")]))
                return
            }
        }
        let code: Int
        switch error.reason {
        case .invalidField: code = -32_602
        case .tooLarge: code = -32_008
        case .notOwnPane, .remotePaneRequired: code = -32_002
        case .unavailable: code = -32_005
        case .paneGone, .sourceNotInView: code = -32_004
        case .internalError: code = -32_603
        case .bindingRequired, .conflict, .notSender, .noticeAlreadyRead, .stale: code = -32_007
        }
        let message =
            error.reason == .remotePaneRequired
            ? "Cannot identify a live remote Codex pane. Pass --pane <pane-id>."
            : error.reason.rawValue
        self.init(code: code, message: message, data: .object(details))
    }

    private init(_ error: AppIPCWindowRenderError) {
        let code: Int
        switch error {
        case .targetNotFound: code = -32_004
        case .invalidSize: code = -32_602
        case .noContentView, .bitmapCreationFailed, .imageCreationFailed, .untrustedRenderDirectory,
            .encodingFailed, .writeFailed:
            code = -32_005
        }
        self.init(code: code, message: error.rawValue, data: .object(["reason": .string(error.rawValue)]))
    }

    /// A frame this process composed itself overflowed the outbound bound.
    /// Without this arm the throw reached the `default` arm and a finite,
    /// measurable size condition reported as an opaque internal error.
    private init(_ error: NDJSONFrameError) {
        switch error.reason {
        case .frameTooLarge:
            self = Self(
                code: -32_008,
                message: "response too large",
                data: .object([
                    "reason": .string("responseTooLarge"),
                    "frameByteCount": .number(Double(error.frameByteCount)),
                    "maximumFrameBytes": .number(Double(error.maximumFrameBytes)),
                ])
            )
        case .embeddedNewline, .invalidUTF8:
            self = .responseEncodingFailed
        }
    }

    private init(_ error: AuthorizationError) {
        switch error.reason {
        case .methodNotFound:
            self = .methodNotFound
        case .unauthorized, .noBoundPane:
            self = .unauthorized
        case .missingGrant:
            guard let requiredScope = error.requiredScope,
                let scopeValue = try? JSONRPCCodec.encodeJSONValue(requiredScope)
            else {
                self = .unauthorized
                return
            }
            self = Self(
                code: -32_002,
                message: "missing grant",
                data: .object([
                    "reason": .string("missingGrant"),
                    "fieldPath": .string("$.authorization"),
                    "requiredScope": scopeValue,
                ])
            )
        case .notYetAllowed:
            self = Self.agentRefusal(
                code: -32_011, message: "not yet allowed", reason: "notYetAllowed", name: error.refusedName)
        case .refusedForAgent:
            self = Self.agentRefusal(
                code: -32_012, message: "refused for agent", reason: "refusedForAgent", name: error.refusedName)
        }
    }

    /// The agent outcomes name the refused method or command so an agent can
    /// tell them apart from authentication and missing-target failures.
    private static func agentRefusal(code: Int, message: String, reason: String, name: String?) -> Self {
        var data: [String: JSONValue] = ["reason": .string(reason)]
        if let name { data["name"] = .string(name) }
        return Self(code: code, message: message, data: .object(data))
    }

    private init(_ reason: AppIPCQueryError.Reason) {
        switch reason {
        case .noActiveWindow:
            self = Self(code: -32_006, message: "no active window")
        case .targetNotFound:
            self = Self(code: -32_004, message: "target not found")
        }
    }

    private init(_ reason: AppIPCLayoutError.Reason) {
        switch reason {
        case .noActiveWindow:
            self = Self(code: -32_006, message: "no active window")
        case .targetNotFound:
            self = Self(code: -32_004, message: "target not found")
        case .validationRejected:
            self = Self(code: -32_007, message: "validation rejected")
        case .unsupportedPage:
            self = Self(
                code: -32_602, message: "unsupported page",
                data: .object(["reason": .string(AppIPCLayoutError.Reason.unsupportedPage.rawValue)]))
        case .fileNotFound:
            self = Self(
                code: -32_004, message: "file not found",
                data: .object(["reason": .string(AppIPCLayoutError.Reason.fileNotFound.rawValue)]))
        case .notMainPane:
            self = Self(
                code: -32_007, message: "not a main pane",
                data: .object(["reason": .string(AppIPCLayoutError.Reason.notMainPane.rawValue)]))
        }
    }

    private init(_ reason: AppIPCRuntimeError.Reason) {
        switch reason {
        case .targetNotFound:
            self = Self(
                code: -32_004,
                message: "target not found",
                data: .object(["reason": .string(AppIPCRuntimeError.Reason.targetNotFound.rawValue)])
            )
        case .noRuntime, .runtimeNotReady:
            self = Self(
                code: -32_005,
                message: "runtime not ready",
                data: .object(["reason": .string(AppIPCRuntimeError.Reason.runtimeNotReady.rawValue)])
            )
        case .unsupportedCommand:
            self = Self(code: -32_003, message: "unsupported capability")
        case .backendUnavailable:
            self = Self(
                code: -32_005,
                message: "backend unavailable",
                data: .object(["reason": .string(AppIPCRuntimeError.Reason.runtimeNotReady.rawValue)])
            )
        case .validationRejected:
            self = Self(
                code: -32_007,
                message: "validation rejected",
                data: .object(["reason": .string("invalidParams")])
            )
        case .timeout:
            self = Self(
                code: -32_009,
                message: "timeout",
                data: .object(["reason": .string(AppIPCRuntimeError.Reason.timeout.rawValue)])
            )
        case .replayGap:
            self = Self(
                code: -32_010,
                message: "replay gap",
                data: .object(["reason": .string(AppIPCRuntimeError.Reason.replayGap.rawValue)])
            )
        }
    }

    private init(_ reason: AppIPCSessionsError.Reason) {
        switch reason {
        case .targetNotFound:
            self = Self(code: -32_004, message: "target not found")
        case .bindingRequired:
            self = Self(
                code: -32_003, message: "no bound conversation",
                data: .object([
                    "reason": .string(IPCSessionFailureReason.bindingRequired),
                    "fieldPath": .string("$.handle"),
                ]))
        case .correlationConflict:
            self = Self(
                code: -32_007, message: "correlation conflict",
                data: .object([
                    "reason": .string(IPCSessionFailureReason.correlationConflict),
                    "fieldPath": .string("$.correlationId"),
                ]))
        case .ingestionUnavailable:
            self = Self(code: -32_005, message: "sessions ingestion unavailable")
        case .queueFull:
            self = Self(
                code: -32_005, message: "sessions queue full",
                data: .object(["reason": .string(IPCAgentConnectionRefusalReason.queueFull.rawValue)]))
        case .validationRejected:
            self = Self(code: -32_007, message: "validation rejected")
        }
    }

    private init(_ reason: AppIPCCommandError.Reason) {
        switch reason {
        case .noActiveWindow:
            self = Self(code: -32_006, message: "no active window")
        case .targetNotFound:
            self = Self(
                code: -32_004, message: "target not found",
                data: .object(["reason": .string("targetNotFound"), "fieldPath": .string("$.arguments")]))
        case .unknownCommand:
            self = Self(
                code: -32_003,
                message: "unsupported capability",
                data: .object([
                    "reason": .string("unknownCommand"),
                    "fieldPath": .string("$.commandId"),
                    "catalogMethod": .string("command.list"),
                ])
            )
        case .unsupportedCommand:
            self = Self(
                code: -32_003, message: "unsupported capability",
                data: .object([
                    "reason": .string("unsupportedCommand"), "fieldPath": .string("$.commandId"),
                    "catalogMethod": .string("command.list"),
                ]))
        case .requiresPresentation:
            self = Self(code: -32_003, message: "requires presentation")
        case .requiresTarget:
            self = Self(code: -32_004, message: "target required")
        case .requiresParameters:
            self = Self(code: -32_007, message: "parameters required")
        case .validationRejected:
            self = Self(code: -32_007, message: "validation rejected")
        case .stateUnavailable:
            self = Self(
                code: -32_005,
                message: "state unavailable",
                data: .object([
                    "reason": .string("stateUnavailable"),
                    "fieldPath": .string("$.commandId"),
                ])
            )
        }
    }

    private init(_ reason: AppIPCBridgeError.Reason) {
        switch reason {
        case .noActiveWindow:
            self = Self(code: -32_006, message: "no active window")
        case .targetNotFound:
            self = Self(code: -32_004, message: "target not found")
        case .unsupportedTarget:
            self = Self(code: -32_003, message: "unsupported target")
        case .packageUnavailable:
            self = Self(code: -32_005, message: "package unavailable")
        case .itemNotFound:
            self = Self(code: -32_004, message: "item not found")
        case .contentUnavailable:
            self = Self(code: -32_005, message: "content unavailable")
        case .payloadTooLarge:
            self = Self(code: -32_008, message: "payload too large")
        case .validationRejected:
            self = Self(code: -32_007, message: "validation rejected")
        }
    }

    private init(_ reason: AppIPCUIPresentationError.Reason) {
        switch reason {
        case .noActiveWindow:
            self = Self(code: -32_006, message: "no active window")
        case .targetNotFound:
            self = Self(code: -32_004, message: "target not found")
        case .validationRejected:
            self = Self(code: -32_007, message: "validation rejected")
        }
    }

    private init(_ reason: AgentStudioIPCAuthenticationError.Reason) {
        switch reason {
        case .unauthenticated, .peerUserMismatch:
            self = .unauthenticated
        }
    }
}
