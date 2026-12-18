import Foundation

enum HolyCodexNotifyConfigurationError: Error, Equatable, LocalizedError {
    case foreignNotify
    case ambiguousNotify

    var errorDescription: String? {
        switch self {
        case .foreignNotify:
            "Codex has a notify setting that Holy cannot safely preserve"
        case .ambiguousNotify:
            "Codex's user-level notify setting is multiline or ambiguous; Holy cannot update it safely"
        }
    }
}

extension HolyAgentStateBridge {
    static func codexNotifyConfigurationLine(adapterURL: URL) -> String {
        "notify = [\(tomlBasicString(adapterURL.path))]"
    }

    static func mergingCodexConfiguration(
        _ contents: String,
        adapterURL: URL
    ) throws -> String {
        guard !contents.unicodeScalars.contains(where: { $0.value == 0xFEFF }) else {
            throw HolyCodexNotifyConfigurationError.ambiguousNotify
        }
        let block = codexNotifyConfigurationBlock(adapterURL: adapterURL)
        if let remainder = ownedCodexNotifyRemainder(
            contents,
            adapterURL: adapterURL
        ) {
            switch topLevelNotifyState(in: remainder) {
            case .absent:
                return contents
            case .multiline:
                throw HolyCodexNotifyConfigurationError.ambiguousNotify
            case .singleLine:
                throw HolyCodexNotifyConfigurationError.foreignNotify
            }
        }

        switch topLevelNotifyState(in: contents) {
        case .absent:
            return contents.isEmpty ? block + "\n" : block + "\n\n" + contents
        case .multiline:
            throw HolyCodexNotifyConfigurationError.ambiguousNotify
        case let .singleLine(line, range):
            if try wrappedCodexNotifyOriginal(contents, line: line, range: range, adapterURL: adapterURL) != nil {
                return contents
            }
            if let command = skyNotifyCommand(line), command.arguments.count == 2 {
                var chained = line
                chained.insert(contentsOf: try codexNotifyDelegation(adapterURL: adapterURL), at: command.ends[1])
                return contents.replacingCharacters(in: range, with: codexNotifyDelegationMarker + "\n" + chained)
            }
            // A foreign notifier that itself references Holy's adapter (Codex
            // Computer Use chains it via --previous-notify) is a delegation,
            // not a conflict: committed-turn events still reach the register
            // through the chain. Leave the delegated line untouched so an
            // unrelated conflict elsewhere cannot block the whole install.
            if notifyLineDelegatesToHolyAdapter(line) {
                return contents
            }
            guard let command = notifyCommand(line),
                  !command.arguments.contains(where: { $0.contains(codexNotifyAdapterFileName) }) else {
                throw HolyCodexNotifyConfigurationError.foreignNotify
            }
            let marker = codexNotifyWrapMarker + Data(line.utf8).base64EncodedString() + ")"
            return contents.replacingCharacters(in: range, with: marker + "\n"
                + (try wrappedCodexNotifyLine(command.arguments, adapterURL: adapterURL)))
        }
    }

    static func removingCodexConfiguration(
        _ contents: String,
        adapterURL: URL
    ) throws -> String {
        guard !contents.unicodeScalars.contains(where: { $0.value == 0xFEFF }) else {
            throw HolyCodexNotifyConfigurationError.ambiguousNotify
        }
        if let remainder = ownedCodexNotifyRemainder(
            contents,
            adapterURL: adapterURL
        ) {
            switch topLevelNotifyState(in: remainder) {
            case .absent:
                return remainder
            case .multiline:
                throw HolyCodexNotifyConfigurationError.ambiguousNotify
            case .singleLine:
                throw HolyCodexNotifyConfigurationError.foreignNotify
            }
        }
        switch topLevelNotifyState(in: contents) {
        case .absent:
            return contents
        case .multiline:
            throw HolyCodexNotifyConfigurationError.ambiguousNotify
        case let .singleLine(line, range):
            if let restored = try wrappedCodexNotifyOriginal(contents, line: line, range: range, adapterURL: adapterURL) {
                return restored
            }
            let prefix = contents[..<range.lowerBound]
            if prefix.hasSuffix(codexNotifyDelegationMarker + "\n") {
                guard let command = skyNotifyCommand(line), command.arguments.count == 4,
                      line[command.ends[1]..<command.ends[3]] == (try codexNotifyDelegation(adapterURL: adapterURL)) else {
                    throw HolyCodexNotifyConfigurationError.foreignNotify
                }
                var unchained = line
                unchained.removeSubrange(command.ends[1]..<command.ends[3])
                return String(prefix.dropLast(codexNotifyDelegationMarker.count + 1))
                    + unchained + contents[range.upperBound...]
            }
            // Uninstall cannot unchain a delegated notifier it does not own;
            // leaving the line is the reversible, non-destructive choice.
            if notifyLineDelegatesToHolyAdapter(line) {
                return contents
            }
            throw HolyCodexNotifyConfigurationError.foreignNotify
        }
    }

    private enum TopLevelNotifyState: Equatable {
        case absent
        case singleLine(String, Range<String.Index>)
        case multiline
    }

    private static let codexNotifyWrapMarker =
        "# Generated by Holy Ghostty. Owner: com.holyghostty.codex-notify-wrap.v1 ("

    private static func wrappedCodexNotifyLine(_ arguments: [String], adapterURL: URL) throws -> String {
        let json = try JSONSerialization.data(withJSONObject: arguments, options: [.withoutEscapingSlashes])
        guard let value = String(data: json, encoding: .utf8) else {
            throw HolyCodexNotifyConfigurationError.ambiguousNotify
        }
        return "notify = [" + [adapterURL.path, "--previous-notify", value].map(tomlBasicString).joined(separator: ", ") + "]"
    }

    private static func wrappedCodexNotifyOriginal(
        _ contents: String, line: String, range: Range<String.Index>, adapterURL: URL
    ) throws -> String? {
        let prefix = contents[..<range.lowerBound]
        guard prefix.hasSuffix("\n"), let marker = prefix.dropLast().split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }).last,
              marker.hasPrefix(codexNotifyWrapMarker) else { return nil }
        guard marker.hasSuffix(")"),
              let data = Data(base64Encoded: String(marker.dropFirst(codexNotifyWrapMarker.count).dropLast())),
              let original = String(data: data, encoding: .utf8),
              !original.contains("\n"), !original.contains("\r"),
              let command = notifyCommand(original),
              !command.arguments.contains(where: { $0.contains(codexNotifyAdapterFileName) }),
              line == (try wrappedCodexNotifyLine(command.arguments, adapterURL: adapterURL)) else {
            throw HolyCodexNotifyConfigurationError.foreignNotify
        }
        return String(prefix.dropLast(marker.count + 1)) + original + contents[range.upperBound...]
    }

    private static let codexNotifyDelegationMarker =
        "# Generated by Holy Ghostty. Owner: com.holyghostty.codex-notify-delegation.v1"

    private static func codexNotifyDelegation(adapterURL: URL) throws -> String {
        let json = try JSONSerialization.data(withJSONObject: [adapterURL.path], options: [.withoutEscapingSlashes])
        guard let value = String(data: json, encoding: .utf8) else {
            throw HolyCodexNotifyConfigurationError.ambiguousNotify
        }
        return ", \"--previous-notify\", " + tomlBasicString(value)
    }

    /// Recognize the actual delegation arguments, never an adapter name in a
    /// comment or an unrelated command. Existing Computer Use-owned chains stay owned by it.
    private static func notifyLineDelegatesToHolyAdapter(_ line: String) -> Bool {
        guard let command = skyNotifyCommand(line), command.arguments.count == 4,
              command.arguments[2] == "--previous-notify",
              let previous = try? JSONSerialization.jsonObject(with: Data(command.arguments[3].utf8)) as? [String],
              previous.count == 1 else { return false }
        return URL(fileURLWithPath: previous[0]).lastPathComponent == codexNotifyAdapterFileName
    }

    private struct NotifyCommand {
        var arguments: [String] = []
        var ends: [String.Index] = []
    }

    /// Only single-line TOML string arrays are eligible. Preserve the original
    /// tokens, trailing comma and comment so removing our insertion restores every byte.
    private static func skyNotifyCommand(_ line: String) -> NotifyCommand? {
        guard let command = notifyCommand(line), command.arguments.count >= 2,
              command.arguments[0].hasSuffix("/SkyComputerUseClient"),
              command.arguments[1] == "turn-ended" else { return nil }
        return command
    }

    private static func notifyCommand(_ line: String) -> NotifyCommand? {
        guard let equals = line.firstIndex(of: "="),
              ["notify", "\"notify\"", "'notify'"].contains(line[..<equals].trimmingCharacters(in: .whitespaces)) else {
            return nil
        }
        var rest = line[line.index(after: equals)...].drop(while: { $0 == " " || $0 == "\t" })
        guard rest.first == "[" else { return nil }
        rest.removeFirst()
        var command = NotifyCommand()
        while true {
            rest = rest.drop(while: { $0 == " " || $0 == "\t" })
            if rest.first == "]" { break }
            guard let argument = consumeTomlString(&rest) else { return nil }
            command.arguments.append(argument)
            command.ends.append(rest.startIndex)
            rest = rest.drop(while: { $0 == " " || $0 == "\t" })
            if rest.first == "]" { break }
            guard rest.first == "," else { return nil }
            rest.removeFirst()
        }
        rest.removeFirst()
        rest = rest.drop(while: { $0 == " " || $0 == "\t" })
        guard rest.isEmpty || rest.first == "#",
              !command.arguments.isEmpty, !command.arguments[0].isEmpty else { return nil }
        return command
    }

    private static func consumeTomlString(_ rest: inout Substring) -> String? {
        guard let quote = rest.first, quote == "\"" || quote == "'" else { return nil }
        rest.removeFirst()
        var value = ""
        while !rest.isEmpty {
            let character = rest.removeFirst()
            if character == quote { return value }
            guard !character.unicodeScalars.contains(where: { ($0.value < 0x20 && $0.value != 0x09) || $0.value == 0x7F }) else {
                return nil
            }
            if character != "\\" || quote == "'" {
                value.append(character)
                continue
            }
            guard !rest.isEmpty else { return nil }
            let escape = rest.removeFirst()
            let escapes: [Character: String] = ["\"": "\"", "\\": "\\", "b": "\u{08}", "t": "\t", "n": "\n", "f": "\u{0C}", "r": "\r"]
            if let decoded = escapes[escape] {
                value += decoded
            } else if escape == "u" || escape == "U" {
                let count = escape == "u" ? 4 : 8
                let digits = rest.prefix(count)
                guard digits.count == count, digits.allSatisfy({ $0.isASCII && $0.isHexDigit }),
                      let number = UInt32(digits, radix: 16), let scalar = UnicodeScalar(number) else { return nil }
                value.unicodeScalars.append(scalar)
                rest = rest.dropFirst(count)
            } else {
                return nil
            }
        }
        return nil
    }

    private static func codexNotifyConfigurationBlock(adapterURL: URL) -> String {
        codexNotifyConfigurationMarker + "\n" + codexNotifyConfigurationLine(adapterURL: adapterURL)
    }

    /// Holy inserts its exact-owned block before all user content. Keeping the
    /// ownership boundary byte-exact makes uninstall reversible without a TOML
    /// reserializer that would destroy comments and formatting.
    private static func ownedCodexNotifyRemainder(
        _ contents: String,
        adapterURL: URL
    ) -> String? {
        let block = codexNotifyConfigurationBlock(adapterURL: adapterURL)
        if contents == block || contents == block + "\n" {
            return ""
        }
        let separated = block + "\n\n"
        if contents.hasPrefix(separated) {
            return String(contents.dropFirst(separated.count))
        }
        let continued = block + "\n"
        guard contents.hasPrefix(continued) else { return nil }
        return String(contents.dropFirst(continued.count))
    }

    /// This is intentionally a narrow recognizer, not a general TOML parser.
    /// It follows strings and container depth closely enough to distinguish a
    /// real top-level assignment from text in comments, multiline strings,
    /// arrays, and tables. Any notify shape other than one physical assignment
    /// is classified as ambiguous and blocks mutation.
    private static func topLevelNotifyState(in contents: String) -> TopLevelNotifyState {
        var multiline: Character?
        var squareDepth = 0
        var braceDepth = 0
        var enteredTable = false
        var result: TopLevelNotifyState = .absent

        for rawLine in contents.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
            let line = String(rawLine)
            let startsAtTopLevel = multiline == nil && squareDepth == 0 && braceDepth == 0
            if startsAtTopLevel && !enteredTable {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty && !trimmed.hasPrefix("#") {
                    if trimmed.hasPrefix("[") {
                        if tableHeaderTargetsNotify(trimmed) {
                            return .singleLine(line, rawLine.startIndex..<rawLine.endIndex)
                        }
                        enteredTable = true
                    } else if isNotifyAssignmentPrefix(trimmed) {
                        if result != .absent {
                            return .multiline
                        }
                        result = notifyAssignmentIsSingleLine(trimmed)
                            ? .singleLine(line, rawLine.startIndex..<rawLine.endIndex) : .multiline
                    }
                }
            }

            scanTomlLine(
                line,
                multiline: &multiline,
                squareDepth: &squareDepth,
                braceDepth: &braceDepth
            )
        }
        return result
    }

    private static func isNotifyAssignmentPrefix(_ line: String) -> Bool {
        for key in ["notify", "\"notify\"", "'notify'"] where line.hasPrefix(key) {
            let remainder = line.dropFirst(key.count)
            guard let first = remainder.first else { continue }
            if first == "." { return true }
            if first == "=" || first == " " || first == "\t" {
                let trimmed = remainder.drop(while: { $0 == " " || $0 == "\t" })
                if trimmed.first == "=" { return true }
            }
        }
        return false
    }

    private static func tableHeaderTargetsNotify(_ line: String) -> Bool {
        var body = line.dropFirst()
        if body.first == "[" { body = body.dropFirst() }
        body = body.drop(while: { $0 == " " || $0 == "\t" })
        for key in ["notify", "\"notify\"", "'notify'"] where body.hasPrefix(key) {
            let remainder = body.dropFirst(key.count)
            guard let first = remainder.first else { continue }
            if first == "." || first == "]" || first == " " || first == "\t" {
                return true
            }
        }
        return false
    }

    private static func notifyAssignmentIsSingleLine(_ line: String) -> Bool {
        guard let equals = line.firstIndex(of: "=") else { return false }
        let rhs = line[line.index(after: equals)...]
            .trimmingCharacters(in: .whitespaces)
        guard rhs.hasPrefix("[") else { return true }

        var quote: Character?
        var escaped = false
        var depth = 0
        for character in rhs {
            if let active = quote {
                if active == "\"" && character == "\\" && !escaped {
                    escaped = true
                } else if character == active && !escaped {
                    quote = nil
                } else {
                    escaped = false
                }
                continue
            }
            if character == "#" { break }
            if character == "\"" || character == "'" {
                quote = character
            } else if character == "[" {
                depth += 1
            } else if character == "]" {
                depth -= 1
            }
        }
        return quote == nil && depth == 0
    }

    private static func scanTomlLine(
        _ line: String,
        multiline: inout Character?,
        squareDepth: inout Int,
        braceDepth: inout Int
    ) {
        let characters = Array(line)
        var index = 0
        var quote: Character?
        var escaped = false

        while index < characters.count {
            if let active = multiline {
                if index + 2 < characters.count,
                   characters[index] == active,
                   characters[index + 1] == active,
                   characters[index + 2] == active {
                    multiline = nil
                    index += 3
                } else {
                    index += 1
                }
                continue
            }
            if let active = quote {
                let character = characters[index]
                if active == "\"" && character == "\\" && !escaped {
                    escaped = true
                } else if character == active && !escaped {
                    quote = nil
                } else {
                    escaped = false
                }
                index += 1
                continue
            }

            let character = characters[index]
            if character == "#" { break }
            if character == "\"" || character == "'",
               index + 2 < characters.count,
               characters[index + 1] == character,
               characters[index + 2] == character {
                multiline = character
                index += 3
            } else if character == "\"" || character == "'" {
                quote = character
                index += 1
            } else {
                if character == "[" { squareDepth += 1 }
                if character == "]" { squareDepth = max(0, squareDepth - 1) }
                if character == "{" { braceDepth += 1 }
                if character == "}" { braceDepth = max(0, braceDepth - 1) }
                index += 1
            }
        }
    }

    private static func tomlBasicString(_ value: String) -> String {
        var escaped = "\""
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x08: escaped += "\\b"
            case 0x09: escaped += "\\t"
            case 0x0A: escaped += "\\n"
            case 0x0C: escaped += "\\f"
            case 0x0D: escaped += "\\r"
            case 0x22: escaped += "\\\""
            case 0x5C: escaped += "\\\\"
            case 0x00 ... 0x07, 0x0B, 0x0E ... 0x1F, 0x7F:
                escaped += String(format: "\\u%04X", scalar.value)
            default:
                escaped.unicodeScalars.append(scalar)
            }
        }
        escaped += "\""
        return escaped
    }
}
