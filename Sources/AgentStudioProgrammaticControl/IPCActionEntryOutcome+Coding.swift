import Foundation

extension IPCActionEntryOutcome: Codable {
    private enum Keys: String, CodingKey {
        case kind, summary, createdPaneId, paneId, scrollbackReplayed, resumedTool, targetId, reason, detail,
            dependsOnStep
    }

    enum Kind: String, Codable {
        case applied, restored, restarted, alreadyHealthy, skippedStale, dependencySkipped, refused, failed, uncertain
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: Keys.self)
        switch try fields.decode(Kind.self, forKey: .kind) {
        case .applied:
            self = .applied(
                summary: try fields.decode(String.self, forKey: .summary),
                createdPaneId: try fields.decodeIfPresent(UUID.self, forKey: .createdPaneId))
        case .restored:
            self = .restored(
                paneId: try fields.decode(UUID.self, forKey: .paneId),
                scrollbackReplayed: try fields.decode(Bool.self, forKey: .scrollbackReplayed),
                resumedTool: try fields.decodeIfPresent(String.self, forKey: .resumedTool))
        case .restarted:
            self = .restarted(
                paneId: try fields.decode(UUID.self, forKey: .paneId),
                scrollbackReplayed: try fields.decode(Bool.self, forKey: .scrollbackReplayed),
                resumedTool: try fields.decodeIfPresent(String.self, forKey: .resumedTool))
        case .alreadyHealthy:
            self = .alreadyHealthy(paneId: try fields.decode(UUID.self, forKey: .paneId))
        case .skippedStale:
            self = .skippedStale(
                targetId: try fields.decode(String.self, forKey: .targetId),
                reason: try fields.decode(IPCActionFailureReason.self, forKey: .reason))
        case .dependencySkipped:
            self = .dependencySkipped(dependsOnStep: try fields.decode(Int.self, forKey: .dependsOnStep))
        case .refused:
            self = .refused(reason: try fields.decode(IPCActionFailureReason.self, forKey: .reason))
        case .failed:
            self = .failed(
                reason: try fields.decode(IPCActionFailureReason.self, forKey: .reason),
                detail: try fields.decodeIfPresent(String.self, forKey: .detail),
                paneId: try fields.decodeIfPresent(UUID.self, forKey: .paneId))
        case .uncertain:
            self = .uncertain(
                reason: try fields.decode(IPCActionFailureReason.self, forKey: .reason),
                detail: try fields.decodeIfPresent(String.self, forKey: .detail),
                paneId: try fields.decodeIfPresent(UUID.self, forKey: .paneId))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: Keys.self)
        try fields.encode(kind, forKey: .kind)
        switch self {
        case .applied(let summary, let createdPaneId):
            try fields.encode(summary, forKey: .summary)
            try fields.encodeIfPresent(createdPaneId, forKey: .createdPaneId)
        case .restored(let paneId, let scrollbackReplayed, let resumedTool),
            .restarted(let paneId, let scrollbackReplayed, let resumedTool):
            try fields.encode(paneId, forKey: .paneId)
            try fields.encode(scrollbackReplayed, forKey: .scrollbackReplayed)
            try fields.encodeIfPresent(resumedTool, forKey: .resumedTool)
        case .alreadyHealthy(let paneId):
            try fields.encode(paneId, forKey: .paneId)
        case .skippedStale(let targetId, let reason):
            try fields.encode(targetId, forKey: .targetId)
            try fields.encode(reason, forKey: .reason)
        case .dependencySkipped(let dependsOnStep):
            try fields.encode(dependsOnStep, forKey: .dependsOnStep)
        case .refused(let reason):
            try fields.encode(reason, forKey: .reason)
        case .failed(let reason, let detail, let paneId), .uncertain(let reason, let detail, let paneId):
            try fields.encode(reason, forKey: .reason)
            try fields.encodeIfPresent(detail, forKey: .detail)
            try fields.encodeIfPresent(paneId, forKey: .paneId)
        }
    }

    private var kind: Kind {
        switch self {
        case .applied: .applied
        case .restored: .restored
        case .restarted: .restarted
        case .alreadyHealthy: .alreadyHealthy
        case .skippedStale: .skippedStale
        case .dependencySkipped: .dependencySkipped
        case .refused: .refused
        case .failed: .failed
        case .uncertain: .uncertain
        }
    }
}
