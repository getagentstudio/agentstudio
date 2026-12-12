import AgentStudioProgrammaticControl
import Foundation

/// The pane ask admission limits the app enforces (`AppPolicies.PaneContext`),
/// mirrored so an unrepresentable callback is never sent. The app remains the
/// authority; a refusal there is the same silent no-decision outcome.
enum ProviderNativeAskLimits {
    static let maximumBodyBytes = 4096
    static let maximumChoices = 12
    static let maximumChoiceLabelBytes = 200
    static let maximumFormProperties = 16
    static let maximumFormBytes = 8192
}

/// One native AskUserQuestion question as Claude Code sent it.
struct ClaudeNativeQuestion: Equatable {
    let question: String
    let header: String
    let labels: [String]
    let multiSelect: Bool
}

/// One Claude Code PermissionRequest reduced to an existing ask form and the
/// exact reply contract. A request this cannot represent produces no plan, so
/// the native terminal prompt continues alone.
struct ClaudeNativePermissionPlan {
    enum Mapping: Equatable {
        case freeText
        case singleChoice
        case multipleChoice
        /// `q<i>` string properties and `q<i>o<j>` boolean properties, by index.
        case form
    }

    enum Kind {
        case approval
        case questions([ClaudeNativeQuestion], originalInput: [String: Any], mapping: Mapping)
    }

    let body: String
    let reason: IPCPaneAskReason
    let form: IPCPaneAskForm
    let kind: Kind

    /// Tools whose distinct response contract is not verified yet.
    static let unsupportedTools: Set<String> = ["ExitPlanMode"]
    static let questionTool = "AskUserQuestion"
    /// Joins a multi-select answer in the native option order.
    static let multipleSelectionSeparator = ", "

    static func make(toolName: String, toolInput: Any) -> Self? {
        guard !unsupportedTools.contains(toolName) else { return nil }
        if toolName == questionTool { return questions(toolInput: toolInput) }
        return approval(toolName: toolName, toolInput: toolInput)
    }

    /// The body names the tool and carries the exact tool input as readable
    /// sorted-key JSON. Permission suggestions are never read.
    static func approval(toolName: String, toolInput: Any) -> Self? {
        let options: JSONSerialization.WritingOptions = [
            .prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: toolInput, options: options),
            let json = String(data: data, encoding: .utf8)
        else { return nil }
        let body = "Claude Code requests permission to use \(toolName).\n\n\(json)"
        guard body.utf8.count <= ProviderNativeAskLimits.maximumBodyBytes else { return nil }
        return Self(body: body, reason: .approval, form: .approval, kind: .approval)
    }

    static func questions(toolInput: Any) -> Self? {
        guard let input = toolInput as? [String: Any], let rawQuestions = input["questions"] as? [[String: Any]],
            !rawQuestions.isEmpty
        else { return nil }
        var questions: [ClaudeNativeQuestion] = []
        for rawQuestion in rawQuestions {
            guard let question = parseQuestion(rawQuestion) else { return nil }
            questions.append(question)
        }
        // Answers are keyed by question text, so duplicates cannot be answered apart.
        guard Set(questions.map(\.question)).count == questions.count else { return nil }
        guard let built = questionForm(questions) else { return nil }
        let (form, mapping) = built
        let body = questions.map { $0.header.isEmpty ? $0.question : "\($0.header): \($0.question)" }
            .joined(separator: "\n")
        guard body.utf8.count <= ProviderNativeAskLimits.maximumBodyBytes,
            let formBytes = try? JSONEncoder().encode(form).count,
            formBytes <= ProviderNativeAskLimits.maximumFormBytes
        else { return nil }
        return Self(
            body: body, reason: .question, form: form,
            kind: .questions(questions, originalInput: input, mapping: mapping))
    }

    private static func parseQuestion(_ raw: [String: Any]) -> ClaudeNativeQuestion? {
        guard let question = raw["question"] as? String, !isBlank(question) else { return nil }
        let header = (raw["header"] as? String) ?? ""
        let multiSelect = (raw["multiSelect"] as? Bool) ?? false
        var labels: [String] = []
        if let rawOptions = raw["options"] {
            guard let options = rawOptions as? [[String: Any]] else { return nil }
            for option in options {
                guard let label = option["label"] as? String, !isBlank(label) else { return nil }
                labels.append(label)
            }
        }
        guard Set(labels).count == labels.count, labels.count <= ProviderNativeAskLimits.maximumChoices,
            labels.allSatisfy({ $0.utf8.count <= ProviderNativeAskLimits.maximumChoiceLabelBytes }),
            !(multiSelect && labels.isEmpty)
        else { return nil }
        return ClaudeNativeQuestion(question: question, header: header, labels: labels, multiSelect: multiSelect)
    }

    private static func questionForm(_ questions: [ClaudeNativeQuestion]) -> (IPCPaneAskForm, Mapping)? {
        if questions.count == 1, let only = questions.first {
            guard !only.labels.isEmpty else { return (.freeText(placeholder: nil), .freeText) }
            let options = only.labels.enumerated().map { IPCPaneAskChoice(id: String($0.offset), label: $0.element) }
            return (
                .choice(options: options, allowsMultiple: only.multiSelect),
                only.multiSelect ? .multipleChoice : .singleChoice
            )
        }
        var properties: [IPCPaneElicitationProperty] = []
        var required: [String] = []
        for (questionIndex, question) in questions.enumerated() {
            if question.multiSelect {
                for (optionIndex, label) in question.labels.enumerated() {
                    properties.append(
                        IPCPaneElicitationProperty(
                            name: "q\(questionIndex)o\(optionIndex)",
                            title: question.header.isEmpty ? label : "\(question.header): \(label)",
                            description: question.question, type: .boolean))
                }
            } else {
                let name = "q\(questionIndex)"
                properties.append(
                    IPCPaneElicitationProperty(
                        name: name, title: question.header.isEmpty ? nil : question.header,
                        description: question.question,
                        type: .string(
                            choices: question.labels.isEmpty ? nil : question.labels,
                            minLength: question.labels.isEmpty ? 1 : nil, maxLength: nil, format: nil)))
                required.append(name)
            }
        }
        guard properties.count <= ProviderNativeAskLimits.maximumFormProperties else { return nil }
        return (.elicitation(schema: IPCPaneElicitationSchema(properties: properties, required: required)), .form)
    }

    /// The only text this hook may print. Anything but an app submission that
    /// matches this form is no decision: the native prompt stays in charge.
    func decisionOutput(for outcome: IPCPaneAskOutcome) -> String? {
        guard case .answered(let value) = outcome else { return nil }
        switch (kind, value) {
        case (.approval, .decision(.approve, _)):
            return Self.output(decision: ["behavior": "allow"])
        case (.approval, .decision(.deny, let reason)):
            var decision: [String: Any] = ["behavior": "deny"]
            if let reason, !Self.isBlank(reason) { decision["message"] = reason }
            return Self.output(decision: decision)
        case (.questions(let questions, let originalInput, let mapping), _):
            guard let answers = Self.answers(questions: questions, mapping: mapping, value: value) else { return nil }
            var updatedInput = originalInput
            updatedInput["answers"] = answers
            return Self.output(decision: ["behavior": "allow", "updatedInput": updatedInput])
        default:
            return nil
        }
    }

    static func answers(
        questions: [ClaudeNativeQuestion], mapping: Mapping, value: IPCPaneAskAnswerValue
    ) -> [String: String]? {
        switch (mapping, value) {
        case (.freeText, .text(let text)):
            guard let question = questions.first, !isBlank(text) else { return nil }
            return [question.question: text]
        case (.singleChoice, .choices(let ids)):
            guard let question = questions.first, ids.count == 1,
                let labels = selectedLabels(ids, of: question)
            else { return nil }
            return [question.question: labels[0]]
        case (.multipleChoice, .choices(let ids)):
            guard let question = questions.first, let labels = selectedLabels(ids, of: question) else { return nil }
            return [question.question: labels.joined(separator: multipleSelectionSeparator)]
        case (.form, .form(let values)):
            return formAnswers(questions: questions, values: values.properties)
        default:
            return nil
        }
    }

    private static func selectedLabels(_ ids: [String], of question: ClaudeNativeQuestion) -> [String]? {
        let indices = ids.compactMap { Int($0) }
        guard !ids.isEmpty, indices.count == ids.count, Set(indices).count == indices.count,
            indices.allSatisfy({ question.labels.indices.contains($0) })
        else { return nil }
        return indices.sorted().map { question.labels[$0] }
    }

    private static func formAnswers(
        questions: [ClaudeNativeQuestion], values: [String: IPCPaneElicitationValue]
    ) -> [String: String]? {
        var known: Set<String> = []
        var answers: [String: String] = [:]
        for (questionIndex, question) in questions.enumerated() {
            if question.multiSelect {
                var selected: [String] = []
                for (optionIndex, label) in question.labels.enumerated() {
                    let name = "q\(questionIndex)o\(optionIndex)"
                    known.insert(name)
                    switch values[name] {
                    case .boolean(true)?: selected.append(label)
                    case .boolean(false)?, nil: continue
                    default: return nil
                    }
                }
                guard !selected.isEmpty else { return nil }
                answers[question.question] = selected.joined(separator: multipleSelectionSeparator)
            } else {
                let name = "q\(questionIndex)"
                known.insert(name)
                guard case .string(let text)? = values[name], !isBlank(text),
                    question.labels.isEmpty || question.labels.contains(text)
                else { return nil }
                answers[question.question] = text
            }
        }
        guard Set(values.keys).isSubset(of: known) else { return nil }
        return answers
    }

    private static func output(decision: [String: Any]) -> String? {
        let document: [String: Any] = [
            "hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": decision]
        ]
        let options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
        guard JSONSerialization.isValidJSONObject(document),
            let data = try? JSONSerialization.data(withJSONObject: document, options: options)
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func isBlank(_ value: String) -> Bool {
        value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
