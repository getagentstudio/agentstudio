import Foundation
import SwiftUI

/// A display lexer. It never evaluates shell syntax, expands variables or interprets escape sequences.
package enum ApprovalShellHighlight {
    package enum Kind: Equatable { case command, flag, quoted, shellOperator, plain }

    package struct Token: Equatable {
        package let text: String
        package let kind: Kind
    }

    package static func tokens(_ source: String) -> [Token] {
        var tokens: [Token] = []
        var cursor = source.startIndex
        var expectsCommand = true
        while cursor < source.endIndex {
            let start = cursor
            let first = source[cursor]
            source.formIndex(after: &cursor)
            let kind: Kind
            if first.isWhitespace {
                kind = .plain
                if first.isNewline { expectsCommand = true }
            } else if "|&;<>".contains(first) {
                kind = .shellOperator
                if cursor < source.endIndex, source[cursor] == first { source.formIndex(after: &cursor) }
                if "|&;".contains(first) { expectsCommand = true }
            } else {
                var quote: Character? = first == "'" || first == "\"" ? first : nil
                var escaped = first == "\\"
                while cursor < source.endIndex {
                    let character = source[cursor]
                    if !escaped, quote == nil, character.isWhitespace || "|&;<>".contains(character) { break }
                    source.formIndex(after: &cursor)
                    if escaped {
                        escaped = false
                    } else if character == "\\", quote != "'" {
                        escaped = true
                    } else if character == quote {
                        quote = nil
                    } else if quote == nil, character == "'" || character == "\"" {
                        quote = character
                    }
                }
                kind =
                    if first == "'" || first == "\"" {
                        .quoted
                    } else if first == "-" {
                        .flag
                    } else if expectsCommand {
                        .command
                    } else {
                        .plain
                    }
                expectsCommand = false
            }
            tokens.append(.init(text: String(source[start..<cursor]), kind: kind))
        }
        return tokens
    }

    static func highlight(_ source: String) -> AttributedString {
        var rendered = AttributedString()
        for token in tokens(source) {
            var run = AttributedString(token.text)
            run.foregroundColor =
                switch token.kind {
                case .command: .mint
                case .flag: .cyan
                case .quoted: .orange
                case .shellOperator: .pink
                case .plain: .white
                }
            rendered += run
        }
        return rendered
    }

    /// Remove the outer preview's quote escaping while keeping literal
    /// backslashes distinct from escaped control characters.
    static func unescapePreview(_ input: Substring) -> String {
        var result = ""
        var cursor = input.startIndex
        while cursor < input.endIndex {
            let character = input[cursor]
            input.formIndex(after: &cursor)
            if character == "\\", cursor < input.endIndex {
                let next = input[cursor]
                if next == "\\" {
                    result.append(character)
                    result.append(next)
                    input.formIndex(after: &cursor)
                    continue
                }
                if next == "\"" {
                    result.append(next)
                    input.formIndex(after: &cursor)
                    continue
                }
            }
            result.append(character)
        }
        return result
    }
}
