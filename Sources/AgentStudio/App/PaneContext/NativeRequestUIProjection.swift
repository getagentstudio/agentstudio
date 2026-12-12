import AgentStudioCore
import AgentStudioSharedComponents
import Foundation

enum NativeRequestUIProjection {
    @concurrent
    nonisolated static func rows(_ snapshot: NativeRequestsSnapshot) async -> [NativeRequestRowModel] {
        rows(snapshot.pending)
    }

    nonisolated static func rows(_ requests: [NativeRequestRecord]) -> [NativeRequestRowModel] {
        let controls = PaneContextPopoverControlProjection.controls()
        return requests.map { request in
            let provider: String
            switch request.key.provider {
            case "claude-code": provider = "Claude"
            case "codex": provider = "Codex"
            case "agy": provider = "Antigravity"
            default: provider = request.key.provider
            }
            let waiting: String?
            switch request.state {
            case .open: waiting = nil
            case .submitted: waiting = "Answer sent; waiting for the agent."
            case .resolved, .interrupted: waiting = "Resolved"
            }
            return .init(
                id: request.id.uuid, provider: provider, conversation: request.key.conversationId,
                body: request.body, form: PaneContextPopoverShapingKernel.form(request.form),
                submit: controls.submit, chooseOption: controls.chooseOption,
                requiredField: controls.requiredField, waitingLabel: waiting,
                paneId: request.paneAssociation?.paneId.uuid)
        }
    }

    @concurrent
    nonisolated static func submit(
        service: PaneContextService, id: UUID, draft: AskFormDraft
    ) async -> NativeRequestMutationResult {
        let snapshot = await service.nativeRequestsSnapshot()
        switch snapshot {
        case .unavailable(let failure): return .unavailable(failure)
        case .available(let current):
            guard let request = current.pending.first(where: { $0.id.uuid == id }) else { return .refused(.notFound) }
            switch PaneContextPopoverAnswerParsing.answer(form: request.form, draft: draft) {
            case .failure(.invalidAnswer(let invalid)): return .refused(.invalidAnswer(invalid))
            case .failure: return .refused(.invalidInput)
            case .success(let answer): return await service.submitNativeRequestAnswer(id: request.id, value: answer)
            }
        }
    }
}
