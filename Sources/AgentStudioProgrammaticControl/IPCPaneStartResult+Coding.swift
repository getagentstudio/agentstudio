import Foundation

extension IPCPaneStartResult: Codable {
    private enum Keys: String, CodingKey {
        case kind, paneId, tabId, workspaceId, launchLabel, reason
    }

    enum Kind: String, Codable {
        case started, failed, refused, uncertain
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: Keys.self)
        switch try fields.decode(Kind.self, forKey: .kind) {
        case .started:
            self = .started(
                paneId: try fields.decode(UUID.self, forKey: .paneId),
                tabId: try fields.decode(UUID.self, forKey: .tabId),
                workspaceId: try fields.decode(UUID.self, forKey: .workspaceId),
                launchLabel: try fields.decode(String.self, forKey: .launchLabel))
        case .failed:
            self = .failed(reason: try fields.decode(IPCActionFailureReason.self, forKey: .reason))
        case .refused:
            self = .refused(reason: try fields.decode(IPCActionFailureReason.self, forKey: .reason))
        case .uncertain:
            self = .uncertain(paneId: try fields.decode(UUID.self, forKey: .paneId))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: Keys.self)
        switch self {
        case .started(let paneId, let tabId, let workspaceId, let launchLabel):
            try fields.encode(Kind.started, forKey: .kind)
            try fields.encode(paneId, forKey: .paneId)
            try fields.encode(tabId, forKey: .tabId)
            try fields.encode(workspaceId, forKey: .workspaceId)
            try fields.encode(launchLabel, forKey: .launchLabel)
        case .failed(let reason):
            try fields.encode(Kind.failed, forKey: .kind)
            try fields.encode(reason, forKey: .reason)
        case .refused(let reason):
            try fields.encode(Kind.refused, forKey: .kind)
            try fields.encode(reason, forKey: .reason)
        case .uncertain(let paneId):
            try fields.encode(Kind.uncertain, forKey: .kind)
            try fields.encode(paneId, forKey: .paneId)
        }
    }
}
