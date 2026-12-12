import AgentStudioInfrastructure
import AgentStudioSharedComponents
import Foundation

package struct ApprovalsPopoverModel: Sendable, Equatable {
    package enum Selection: Hashable, Sendable {
        case request(UUID)
        case grant(UUID)
        case resolved(UUID)
    }

    package struct Action: Sendable, Equatable, Identifiable {
        package let id: Int
        package let title: String
        package let target: String
        /// Compact row label for `target`: no `Pane ` prefix or pane-code suffix, long paths as `…/<parent>/<leaf>`.
        package let targetPath: String
        /// Uppercase 8-character pane code shown beside the terminal glyph, when the target names a pane.
        package let targetPaneCode: String?
        package let targetPaneId: UUID?
        package let method: String
        package let explanation: String?
        package let code: AttributedString?
        package let inlineCode: AttributedString?
        package let fullPreviewLabel: String?
        package let stopsLiveDaemon: Bool
    }

    package struct Request: Sendable, Equatable, Identifiable {
        package let id: UUID
        package let caller: String
        /// Agent name from `caller` without the `Claimed ` prefix or `· pid` suffix.
        package let callerAgent: String
        package let callerPid: String?
        package let callerSessionId: String?
        package let originPaneId: UUID?
        package let originPaneCode: String?
        package let workspaceName: String?
        package let scope: SidebarApprovalScope
        package let offersWholeAppScope: Bool
        package let actions: [Action]
        package let waitLabel: String
    }

    package struct Grant: Sendable, Equatable, Identifiable {
        package let id: UUID
        package let title: String
        /// Compact card heading (`"Default Workspace"` or `"All workspaces"`), keeping `title` for details/tests.
        package let displayTitle: String
        package let scopeLabel: String
        package let scopeShortLabel: String
        package let isWholeAppScope: Bool
        package let caller: String
        package let callerAgent: String
        package let callerPid: String?
    }

    package struct ResolvedItem: Sendable, Equatable, Identifiable {
        package let id: UUID
        package let title: String
        package let outcome: SidebarActionNotice.Outcome
        /// Compact trailing pill label (`"Denied"`, `"Allowed · 5m"`, `"Allowed"`, `"Revoked"`, etc.).
        package let outcomeBadge: String
        package let caller: String?
        package let callerAgent: String?
        package let target: String?
        package let targetPath: String?
        package let targetPaneCode: String?
        package let method: String?
        package let targetPaneId: UUID?
        package let entries: [String]
        package let outcomeText: String?
        package let code: AttributedString?
        package let inlineCode: AttributedString?
        package let fullPreviewLabel: String?
    }

    package struct Timing: Sendable, Hashable {
        package let deadlines: [UUID: Date]
        package let ages: [UUID: Date]

        @concurrent
        package nonisolated func publish(
            clock: (any Clock<Duration>)?, wallNow: @Sendable () -> Date = Date.init,
            apply: @MainActor @Sendable (ApprovalsTimeLabels) -> Void
        ) async {
            let baseDate = wallNow()
            let schedule = ApprovalDisplayClock(clock)
            var previous: ApprovalsTimeLabels?
            while !Task.isCancelled {
                let elapsed = schedule.offset().components
                let now = baseDate.addingTimeInterval(
                    Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18)
                let compactAges = ages.mapValues { Self.duration(now.timeIntervalSince($0)) }
                let labels = ApprovalsTimeLabels(
                    remaining: deadlines.mapValues { Self.duration($0.timeIntervalSince(now)) },
                    ages: compactAges.mapValues { $0 + " ago" }, compactAges: compactAges)
                if previous != labels {
                    previous = labels
                    await apply(labels)
                }
                guard
                    let next = deadlines.values.filter({ $0 > now }).map({ expiry in
                        let remaining = expiry.timeIntervalSince(now)
                        return remaining - max(0, ceil(remaining) - 1)
                    }).min()
                else { return }
                let deadline = Duration.seconds(now.timeIntervalSince(baseDate) + next)
                guard (try? await schedule.sleep(until: deadline)) != nil else { return }
            }
        }

        private nonisolated static func duration(_ seconds: TimeInterval) -> String {
            let remaining = max(0, Int(ceil(seconds)))
            if remaining < 60 { return "\(remaining)s" }
            return "\(remaining / 60)m \(remaining % 60)s"
        }
    }

    package let requests: [Request]
    package let requestByID: [UUID: Request]
    package let firstTargetPaneId: UUID?
    package let grants: [Grant]
    package let grantByID: [UUID: Grant]
    package let resolved: [ResolvedItem]
    package let resolvedByID: [UUID: ResolvedItem]
    package let orderedSelections: [Selection]
    package let orderedSelectionSet: Set<Selection>
    package let keyboardItems: [SelectablePopoverKeyboardItem<Selection>]
    package let hasContent: Bool
    package let badge: String?
    package let count: Int
    package let timing: Timing
    package var nativeRequests: [NativeRequestRowModel] = []

    package static let empty = Self(
        requests: [], requestByID: [:], firstTargetPaneId: nil, grants: [], grantByID: [:], resolved: [],
        resolvedByID: [:], orderedSelections: [], orderedSelectionSet: [], keyboardItems: [], hasContent: false,
        badge: nil, count: 0,
        timing: .init(deadlines: [:], ages: [:]))

    @concurrent
    package nonisolated static func prepare(_ snapshot: SidebarApprovalAttentionSnapshot) async -> Self {
        var deadlines: [UUID: Date] = [:]
        var ages: [UUID: Date] = [:]
        let requests: [Request] = snapshot.pendingApprovals.map { request in
            deadlines[request.requestId] = request.expiresAt
            ages[request.requestId] = request.createdAt
            let caller = callerLabels(request.requesterLabel)
            return Request(
                id: request.requestId, caller: request.requesterLabel, callerAgent: caller.agent,
                callerPid: caller.pid, callerSessionId: request.callerSessionId,
                originPaneId: request.originPaneId,
                originPaneCode: request.originPaneId.map { String($0.uuidString.suffix(8)).uppercased() },
                workspaceName: request.actions.lazy.compactMap(\.workspaceName).first,
                scope: request.defaultScope,
                offersWholeAppScope: request.offersWholeAppScope,
                actions: request.actions.enumerated().map { prepareAction($0.element, index: $0.offset) },
                waitLabel: "\(Int(request.expiresAt.timeIntervalSince(request.createdAt).rounded()))s")
        }
        let grants: [Grant] = snapshot.activeGrants.map { grant in
            deadlines[grant.grantId] = grant.expiresAt
            let scope = scopeLabel(grant)
            let caller = callerLabels(grant.requesterLabel)
            let isWholeAppScope: Bool
            let scopeShortLabel: String
            let displayTitle: String
            switch grant.scope {
            case .app:
                isWholeAppScope = true
                scopeShortLabel = "All"
                displayTitle = "All workspaces"
            case .workspace:
                isWholeAppScope = false
                scopeShortLabel = grant.workspaceName ?? "Workspace"
                displayTitle = grant.workspaceName ?? "Workspace"
            }
            let duration = grantDurationLabels(for: grant.expiresAt.timeIntervalSince(grant.grantedAt))
            return Grant(
                id: grant.grantId, title: "\(duration.prefix) grant · \(scope)", displayTitle: displayTitle,
                scopeLabel: scope, scopeShortLabel: scopeShortLabel, isWholeAppScope: isWholeAppScope,
                caller: grant.requesterLabel, callerAgent: caller.agent, callerPid: caller.pid)
        }
        let resolved: [ResolvedItem] = snapshot.recentNotices.map { notice in
            ages[notice.id] = notice.createdAt
            return prepareResolved(notice)
        }
        let selections: [Selection] =
            requests.map { .request($0.id) } + grants.map { .grant($0.id) } + resolved.map { .resolved($0.id) }
        let count = requests.count + grants.count + snapshot.nativeRequests.count
        let grantBadge = snapshot.activeGrants
            .map { $0.expiresAt.timeIntervalSince($0.grantedAt) }
            .max()
            .map { grantDurationLabels(for: $0).short }
        let pendingCount = requests.count + snapshot.nativeRequests.count
        let badge = pendingCount == 0 ? grantBadge : String(pendingCount)
        let firstPane = requests.first?.actions.first?.targetPaneId ?? resolved.first?.targetPaneId
        return .init(
            requests: requests, requestByID: Dictionary(uniqueKeysWithValues: requests.map { ($0.id, $0) }),
            firstTargetPaneId: firstPane, grants: grants,
            grantByID: Dictionary(uniqueKeysWithValues: grants.map { ($0.id, $0) }), resolved: resolved,
            resolvedByID: Dictionary(uniqueKeysWithValues: resolved.map { ($0.id, $0) }),
            orderedSelections: selections, orderedSelectionSet: Set(selections),
            keyboardItems: selections.map { SelectablePopoverKeyboardItem(id: $0) },
            hasContent: !selections.isEmpty || !snapshot.nativeRequests.isEmpty, badge: badge, count: count,
            timing: .init(deadlines: deadlines, ages: ages), nativeRequests: snapshot.nativeRequests
        )
    }

    private static func scopeLabel(_ grant: SidebarActiveGrantPresentation) -> String {
        switch grant.scope {
        case .app: "All workspaces"
        case .workspace(let id): "Workspace: \(grant.workspaceName ?? String(id.uuidString.suffix(8)))"
        }
    }

    package static func resolvedActionTitle(_ preview: SidebarApprovalActionPreview) -> String {
        switch preview.method {
        case "terminal.send": "Send terminal input"
        case "pane.start":
            preview.workspaceName.map { "Start new pane in \"\($0)\"" } ?? "Start new pane"
        case "pane.restore": "Restore pane"
        default: preview.method
        }
    }

    package static func resolvedTitle(_ preview: SidebarApprovalActionPreview) -> String {
        "\(resolvedActionTitle(preview)) · \(preview.destination)"
    }

    private static func prepareResolved(_ notice: SidebarActionNotice) -> ResolvedItem {
        let extracted = extractCode(method: notice.method, summary: notice.commandSummary)
        let target = notice.target.map { targetLabels($0, targetPaneId: notice.targetPaneId) }
        let outcomeText = notice.entries.isEmpty ? nil : notice.entries.joined(separator: " · ")
        let outcomeBadge = resolvedOutcomeBadge(
            notice.outcome, grantedWindowDurationSeconds: notice.grantedWindowDurationSeconds)
        return ResolvedItem(
            id: notice.id, title: notice.title, outcome: notice.outcome, outcomeBadge: outcomeBadge,
            caller: notice.caller,
            callerAgent: notice.caller.map { callerLabels($0).agent }, target: notice.target,
            targetPath: target?.path, targetPaneCode: target?.paneCode, method: extracted.method ?? notice.method,
            targetPaneId: notice.targetPaneId,
            entries: notice.entries, outcomeText: outcomeText, code: extracted.code,
            inlineCode: extracted.code.map(inlinePreview),
            fullPreviewLabel: extracted.code.map { String($0.characters) })
    }

    private static func grantDurationLabels(for interval: TimeInterval) -> (short: String, prefix: String) {
        let seconds = Int(interval.rounded())
        if seconds >= 3000 { return ("1h", "1-hr") }
        if seconds >= 1500 { return ("30m", "30-min") }
        if seconds >= 600 { return ("15m", "15-min") }
        return ("5m", "5-min")
    }

    private static func resolvedOutcomeBadge(
        _ outcome: SidebarActionNotice.Outcome, grantedWindowDurationSeconds: Int?
    ) -> String {
        switch outcome {
        case .approved:
            guard let seconds = grantedWindowDurationSeconds, seconds > 0 else { return "Allowed" }
            if seconds.isMultiple(of: 3600) { return "Allowed · \(seconds / 3600)h" }
            if seconds.isMultiple(of: 60) { return "Allowed · \(seconds / 60)m" }
            return "Allowed · \(seconds)s"
        case .denied: return "Denied"
        case .failed: return "Failed"
        case .cancelled: return "Cancelled"
        case .revoked: return "Revoked"
        case .other: return "Resolved"
        }
    }

    private static func extractCode(method: String?, summary: String?) -> (code: AttributedString?, method: String?) {
        guard let method, let summary else { return (nil, method) }
        switch method {
        case "terminal.send":
            let prefix = "Send terminal input \""
            let suffix = summary.hasSuffix(" · Ends with Enter") ? "\" · Ends with Enter" : "\""
            let highlighted: AttributedString
            if summary.hasPrefix(prefix), summary.hasSuffix(suffix) {
                let input = summary.dropFirst(prefix.count).dropLast(suffix.count)
                highlighted = ApprovalShellHighlight.highlight(ApprovalShellHighlight.unescapePreview(input))
            } else {
                highlighted = ApprovalShellHighlight.highlight(summary)
            }
            return (highlighted, suffix.count > 1 ? "\(method) · Ends with Enter" : method)
        case "pane.start":
            let lines = summary.split(separator: "\n", maxSplits: 2)
            if lines.count == 3 {
                return (ApprovalShellHighlight.highlight(String(lines[1])), method)
            }
            return (nil, method)
        default:
            return (nil, method)
        }
    }

    private static func prepareAction(_ preview: SidebarApprovalActionPreview, index: Int) -> Action {
        var title = preview.summary
        var explanation: String?
        let extracted = extractCode(method: preview.method, summary: preview.summary)
        let code = extracted.code
        let method = extracted.method ?? preview.method
        switch preview.method {
        case "terminal.send":
            title = "Send terminal input"
        case "pane.start":
            title = preview.workspaceName.map { "Start new pane in workspace \"\($0)\"" } ?? "Start new pane"
            let lines = preview.summary.split(separator: "\n", maxSplits: 2)
            explanation = lines.count == 3 ? String(lines[2]) : preview.summary
        case "pane.restore":
            title = "Restore pane"
            explanation = preview.summary
        default:
            break
        }
        let target = targetLabels(preview.destination, targetPaneId: preview.targetPaneId)
        return Action(
            id: index, title: title, target: preview.destination, targetPath: target.path,
            targetPaneCode: target.paneCode, targetPaneId: preview.targetPaneId,
            method: method, explanation: explanation, code: code, inlineCode: code.map(inlinePreview),
            fullPreviewLabel: code.map { String($0.characters) }, stopsLiveDaemon: preview.stopsLiveDaemon)
    }

    /// Splits a destination such as `Pane /Users/me/code/app · 8f40f16c` into a compact row path
    /// (`…/code/app`) and its uppercase pane code. Short non-path labels stay intact.
    private static func targetLabels(_ destination: String, targetPaneId: UUID?) -> (path: String, paneCode: String?) {
        var label = destination
        if label.hasPrefix("Pane ") { label.removeFirst("Pane ".count) }
        var paneCode: String?
        if let separator = label.range(of: " · ", options: .backwards) {
            let suffix = label[separator.upperBound...]
            if suffix.count == 8, suffix.allSatisfy(\.isHexDigit) {
                paneCode = suffix.uppercased()
                label = String(label[..<separator.lowerBound])
            }
        }
        if paneCode == nil, label.hasSuffix(")"), let openParen = label.range(of: " (", options: .backwards) {
            let inner = label[openParen.upperBound..<label.index(before: label.endIndex)]
            if inner.count == 8, inner.allSatisfy(\.isHexDigit) {
                paneCode = inner.uppercased()
                label = String(label[..<openParen.lowerBound])
            }
        }
        let components = label.split(separator: "/", omittingEmptySubsequences: true)
        let path =
            components.count > 2 ? "…/\(components[components.count - 2])/\(components[components.count - 1])" : label
        return (path, paneCode ?? targetPaneId.map { String($0.uuidString.suffix(8)).uppercased() })
    }

    /// Splits a requester label such as `Claimed codex · pid 87463` into agent name and PID.
    private static func callerLabels(_ requesterLabel: String) -> (agent: String, pid: String?) {
        var agent = Substring(requesterLabel)
        if agent.hasPrefix("Claimed ") { agent = agent.dropFirst("Claimed ".count) }
        var pid: String?
        if let pidSeparator = agent.range(of: " · pid ") {
            let digits = agent[pidSeparator.upperBound...].prefix(while: \.isNumber)
            if !digits.isEmpty { pid = String(digits) }
            agent = agent[..<pidSeparator.lowerBound]
        } else if agent.hasPrefix("pid ") {
            let digits = agent.dropFirst("pid ".count).prefix(while: \.isNumber)
            if !digits.isEmpty { pid = String(digits) }
        }
        return (String(agent), pid)
    }

    private static func inlinePreview(_ code: AttributedString) -> AttributedString {
        let limit = AppPolicies.PaneContext.approvalInlineCodeCharacterLimit
        let prefix = code.characters.prefix(limit)
        guard prefix.endIndex < code.endIndex else { return code }
        var result = AttributedString(code[..<prefix.endIndex])
        result.append(AttributedString("…"))
        return result
    }
}

package struct ApprovalsTimeLabels: Sendable, Equatable {
    package let remaining: [UUID: String]
    /// Reading-pane ages (`"9s ago"`).
    package let ages: [UUID: String]
    /// Row ages beside the clock glyph (`"9s"`).
    package let compactAges: [UUID: String]
    package static let empty = Self(remaining: [:], ages: [:], compactAges: [:])
}

/// Projects an injected clock's concrete instant into a relative offset. The
/// production sleep path uses the app's cancellation-safe delay.
private struct ApprovalDisplayClock: Sendable {
    let offset: @Sendable () -> Duration
    private let sleepUntilOffset: @Sendable (Duration) async throws -> Void

    init(_ clock: (any Clock<Duration>)?) {
        if let clock {
            self.init(source: clock)
        } else {
            let clock = ContinuousClock()
            let origin = clock.now
            self.init(
                offset: { origin.duration(to: clock.now) },
                sleepUntilOffset: { deadline in
                    try await AsyncDelay.taskSleep.wait(max(.zero, deadline - origin.duration(to: clock.now)))
                })
        }
    }

    private init(
        offset: @escaping @Sendable () -> Duration,
        sleepUntilOffset: @escaping @Sendable (Duration) async throws -> Void
    ) {
        self.offset = offset
        self.sleepUntilOffset = sleepUntilOffset
    }

    private init<Source: Clock>(source: Source) where Source.Duration == Duration {
        let origin = source.now
        self.offset = { origin.duration(to: source.now) }
        self.sleepUntilOffset = { deadline in
            try await source.sleep(until: origin.advanced(by: deadline), tolerance: nil)
        }
    }

    func sleep(until deadline: Duration) async throws {
        try await sleepUntilOffset(deadline)
    }
}
