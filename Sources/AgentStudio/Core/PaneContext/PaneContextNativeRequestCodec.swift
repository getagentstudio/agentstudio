import Foundation

/// Private, versioned storage encoding for native request forms and answers. It mirrors the canonical
/// `AskForm`/`AskAnswerValue` types without changing their public or legacy serialization.
enum PaneContextNativeRequestCodec {
    static let currentVersion: Int64 = 1

    static func encode(_ form: AskForm) throws -> String {
        try text(StoredForm(form))
    }

    static func form(_ text: String, version: Int64) throws -> AskForm {
        guard version == currentVersion else { throw PaneContextStorageFailure.decode("form_encoding_version") }
        return try value(StoredForm.self, from: text, field: "form_encoding").canonical()
    }

    static func encode(_ answer: AskAnswerValue) throws -> String {
        try text(StoredAnswer(answer))
    }

    static func answer(_ text: String, version: Int64) throws -> AskAnswerValue {
        guard version == currentVersion else { throw PaneContextStorageFailure.decode("answer_encoding_version") }
        return try value(StoredAnswer.self, from: text, field: "answer_encoding").canonical()
    }

    private static func text<Value: Encodable>(_ value: Value) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let encoded = String(bytes: try encoder.encode(value), encoding: .utf8) else {
            throw PaneContextStorageFailure.decode("nativeRequestEncoding")
        }
        return encoded
    }

    private static func value<Value: Decodable>(_ type: Value.Type, from text: String, field: String) throws -> Value {
        do { return try JSONDecoder().decode(type, from: Data(text.utf8)) } catch {
            throw PaneContextStorageFailure.decode(field)
        }
    }
}

private func decodeFailure(_ field: String) -> PaneContextStorageFailure {
    .decode(field)
}

/// Doubles are stored as Swift's shortest round-tripping text, as the legacy ask tables do.
private func storedNumber(_ number: Double?) -> String? {
    number.map { String($0) }
}

private func canonicalNumber(_ text: String?, field: String) throws -> Double? {
    guard let text else { return nil }
    guard let number = Double(text), number.isFinite else { throw decodeFailure(field) }
    return number
}

private struct StoredForm: Codable {
    var kind: String
    var placeholder: String?
    var allowsMultiple: Bool?
    var choices: [StoredChoice]?
    var properties: [StoredProperty]?
    var required: [String]?

    init(_ form: AskForm) {
        switch form {
        case .approval: kind = "approval"
        case .freeText(let placeholder):
            kind = "freeText"
            self.placeholder = placeholder
        case .choice(let options, let multiple):
            kind = "choice"
            allowsMultiple = multiple
            choices = options.map { StoredChoice(id: $0.id.value, label: $0.label) }
        case .elicitation(let schema):
            kind = "elicitation"
            properties = schema.properties.map(StoredProperty.init)
            required = schema.required
        }
    }

    func canonical() throws -> AskForm {
        switch kind {
        case "approval": return .approval
        case "freeText": return .freeText(placeholder: placeholder)
        case "choice":
            guard let allowsMultiple, let choices else { throw decodeFailure("form_choice") }
            let options = try choices.map { choice in
                do { return AskChoice(id: try AskChoiceId(choice.id), label: choice.label) } catch {
                    throw decodeFailure("form_choice")
                }
            }
            return .choice(options: options, allowsMultiple: allowsMultiple)
        case "elicitation":
            guard let properties, let required else { throw decodeFailure("form_schema") }
            return .elicitation(
                ElicitationSchema(properties: try properties.map { try $0.canonical() }, required: required))
        default: throw decodeFailure("form_kind")
        }
    }
}

private struct StoredChoice: Codable {
    var id: String
    var label: String
}

private struct StoredProperty: Codable {
    var name: String
    var title: String?
    var description: String?
    var kind: String
    var minimum: String?
    var maximum: String?
    var choices: [String]?
    var minLength: Int?
    var maxLength: Int?
    var format: String?

    init(_ property: ElicitationProperty) {
        name = property.name
        title = property.title
        description = property.description
        switch property.type {
        case .boolean: kind = "boolean"
        case .number(let constraints), .integer(let constraints):
            if case .number = property.type { kind = "number" } else { kind = "integer" }
            minimum = storedNumber(constraints.minimum)
            maximum = storedNumber(constraints.maximum)
        case .string(let constraints):
            kind = "string"
            choices = constraints.choices
            minLength = constraints.minLength
            maxLength = constraints.maxLength
            format = constraints.format.map(Self.formatName)
        }
    }

    func canonical() throws -> ElicitationProperty {
        let type: ElicitationPropertyType
        switch kind {
        case "boolean": type = .boolean
        case "number", "integer":
            let constraints = ElicitationNumberConstraints(
                minimum: try canonicalNumber(minimum, field: "form_minimum"),
                maximum: try canonicalNumber(maximum, field: "form_maximum"))
            type = kind == "number" ? .number(constraints) : .integer(constraints)
        case "string":
            type = .string(
                ElicitationStringConstraints(
                    choices: choices, minLength: minLength, maxLength: maxLength,
                    format: try format.map(Self.parseFormat)))
        default: throw decodeFailure("form_property_kind")
        }
        return ElicitationProperty(name: name, title: title, description: description, type: type)
    }

    private static func formatName(_ format: ElicitationStringFormat) -> String {
        switch format {
        case .email: "email"
        case .uri: "uri"
        case .date: "date"
        }
    }

    private static func parseFormat(_ name: String) throws -> ElicitationStringFormat {
        switch name {
        case "email": return .email
        case "uri": return .uri
        case "date": return .date
        default: throw decodeFailure("form_format")
        }
    }
}

private struct StoredAnswer: Codable {
    var kind: String
    var decision: String?
    var reason: String?
    var text: String?
    var choices: [String]?
    var values: [StoredValue]?

    init(_ answer: AskAnswerValue) {
        switch answer {
        case .decision(let decision, let reason):
            kind = "decision"
            self.decision = decision.rawValue
            self.reason = reason
        case .text(let text):
            kind = "text"
            self.text = text
        case .choices(let ids):
            kind = "choices"
            choices = ids.map(\.value)
        case .form(let values):
            kind = "form"
            self.values = values.properties.keys.sorted().compactMap { name in
                values.properties[name].map { StoredValue(name: name, value: $0) }
            }
        }
    }

    func canonical() throws -> AskAnswerValue {
        switch kind {
        case "decision":
            guard let decision, let value = PaneMessageApprovalDecision(rawValue: decision) else {
                throw decodeFailure("answer_decision")
            }
            return .decision(value, reason: reason)
        case "text":
            guard let text else { throw decodeFailure("answer_text") }
            return .text(text)
        case "choices":
            guard let choices else { throw decodeFailure("answer_choice") }
            do { return .choices(try choices.map { try AskChoiceId($0) }) } catch {
                throw decodeFailure("answer_choice")
            }
        case "form":
            guard let values else { throw decodeFailure("answer_form") }
            var properties: [String: ElicitationValue] = [:]
            for value in values {
                guard properties[value.name] == nil else { throw decodeFailure("answer_field") }
                properties[value.name] = try value.canonical()
            }
            return .form(ElicitationValues(properties: properties))
        default: throw decodeFailure("answer_kind")
        }
    }
}

private struct StoredValue: Codable {
    var name: String
    var kind: String
    var text: String?
    var integer: Int64?
    var boolean: Bool?

    init(name: String, value: ElicitationValue) {
        self.name = name
        switch value {
        case .string(let text):
            kind = "string"
            self.text = text
        case .number(let number):
            kind = "number"
            text = storedNumber(number)
        case .integer(let number):
            kind = "integer"
            integer = number
        case .boolean(let value):
            kind = "boolean"
            boolean = value
        }
    }

    func canonical() throws -> ElicitationValue {
        switch kind {
        case "string":
            guard let text else { throw decodeFailure("answer_string") }
            return .string(text)
        case "number":
            guard let number = try canonicalNumber(text, field: "answer_number") else {
                throw decodeFailure("answer_number")
            }
            return .number(number)
        case "integer":
            guard let integer else { throw decodeFailure("answer_integer") }
            return .integer(integer)
        case "boolean":
            guard let boolean else { throw decodeFailure("answer_boolean") }
            return .boolean(boolean)
        default: throw decodeFailure("answer_value_kind")
        }
    }
}
