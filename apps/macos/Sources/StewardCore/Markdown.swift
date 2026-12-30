import Foundation

// Deliberately small block grammar for the prototype. Preserve the original
// source on the event. Inline emphasis and code use Foundation on Apple OSes.
public enum Block: Equatable {
    case heading(Int, String)
    case paragraph(String)
    case item(String, String)
    case table([[String]])
    case code(String, String)

    public static func parse(_ source: String) -> [Block] {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var result: [Block] = []
        var index = 0
        while index < lines.count {
            let line = lines[index]
            index += 1
            if line.isEmpty { continue }
            if line.hasPrefix("```") {
                let start = index
                while index < lines.count && lines[index] != "```" { index += 1 }
                result.append(.code(String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces),
                                    lines[start..<index].joined(separator: "\n")))
                if index < lines.count { index += 1 }
            } else if let header = cells(line), index < lines.count,
                      let rules = cells(lines[index]), rules.count == header.count,
                      rules.allSatisfy({ $0.count >= 3 && $0.allSatisfy { $0 == "-" } }) {
                var rows = [header]
                index += 1
                while index < lines.count, let row = cells(lines[index]), row.count == header.count {
                    rows.append(row)
                    index += 1
                }
                result.append(.table(rows))
            } else if let split = line.firstIndex(of: " ") {
                let prefix = line[..<split]
                let text = String(line[line.index(after: split)...])
                if ["#", "##", "###"].contains(String(prefix)) {
                    result.append(.heading(prefix.count, text))
                } else if prefix == "-" || prefix == "*" {
                    result.append(.item("•", text))
                } else if prefix.last == ".", Int(prefix.dropLast()) != nil {
                    result.append(.item(String(prefix), text))
                } else {
                    result.append(.paragraph(line))
                }
            } else {
                result.append(.paragraph(line))
            }
        }
        return result
    }

    private static func cells(_ line: String) -> [String]? {
        guard line.count > 2, line.first == "|", line.last == "|" else { return nil }
        return line.dropFirst().dropLast().split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }
}

// Presentation only. Unknown languages and large snippets are shown verbatim.
public struct Token: Equatable {
    public enum Style { case plain, keyword, string, comment, number, type }
    public let text: String
    public let style: Style

    public static func highlight(_ source: String, language: String) -> [Token] {
        guard language.lowercased() == "swift", source.utf8.count < 16_384 else {
            return [Token(text: source, style: .plain)]
        }
        let keywords: Set<String> = ["func", "let", "var", "if", "else", "return", "guard", "import",
                                     "struct", "enum", "class", "case", "switch", "in", "for", "true", "false"]
        var tail = source[...]
        var result: [Token] = []
        while let first = tail.first {
            let start = tail.startIndex
            tail.removeFirst()
            var style = Style.plain
            if first == "/", tail.first == "/" {
                tail = tail.drop(while: { !$0.isNewline })
                style = .comment
            } else if first == "\"" {
                while let next = tail.popFirst() {
                    if next == "\\" { _ = tail.popFirst() }
                    else if next == "\"" || next.isNewline { break }
                }
                style = .string
            } else if first.isNumber {
                tail = tail.drop(while: { $0.isNumber || $0 == "." })
                style = .number
            } else if first.isLetter || first == "_" {
                tail = tail.drop(while: { $0.isLetter || $0.isNumber || $0 == "_" })
                if keywords.contains(String(source[start..<tail.startIndex])) { style = .keyword }
                else if first.isUppercase { style = .type }
            }
            result.append(Token(text: String(source[start..<tail.startIndex]), style: style))
        }
        return result
    }
}
