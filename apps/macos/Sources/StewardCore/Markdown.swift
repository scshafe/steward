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
        let normalized = source.utf8.contains(13) ? source.replacingOccurrences(of: "\r\n", with: "\n") : source
        let lines = normalized.components(separatedBy: "\n")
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
                let text = line[line.index(after: split)...]
                if prefix == "#" || prefix == "##" || prefix == "###" {
                    result.append(.heading(prefix.count, String(text)))
                } else if prefix == "-" || prefix == "*" {
                    result.append(.item("•", String(text)))
                } else if prefix.last == ".", Int(prefix.dropLast()) != nil {
                    result.append(.item(String(prefix), String(text)))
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
        guard line.first == "|", line.last == "|", line.count > 2 else { return nil }
        return line.dropFirst().dropLast().split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }
}

/// Owned by one visible reader, never a session store or copy authority.
/// Bound both cardinality and estimated layout payload, including dense tables.
/// The cost is a cache policy, not a measurement of resident memory.
public final class ReadingBlockCache {
    private struct Item {
        let source: String
        let blocks: [Block]
        let cost: Int
    }
    private var generation: [UUID] = []
    private var items: [Int: Item] = [:]
    private var order: [Int] = []
    private(set) var cost = 0
    private(set) var parses = 0
    var count: Int { items.count }
    static let budget = 1_048_576
    static let capacity = 64

    public init() {}

    public func reset() {
        generation.removeAll()
        items.removeAll()
        order.removeAll()
        cost = 0
    }

    public func synchronize(_ current: [UUID]) {
        if generation != current { reset(); generation = current }
    }

    public func blocks(for entry: ReadingTranscript.Entry, generation current: [UUID]) -> [Block] {
        synchronize(current)
        if let blocks = entry.blocks { return blocks }
        if let hit = items[entry.id], hit.source.utf8.elementsEqual(entry.source.utf8) { return hit.blocks }
        if let outdated = items.removeValue(forKey: entry.id) {
            cost -= outdated.cost
            order.removeAll { $0 == entry.id }
        }
        parses += 1
        let blocks = Block.parse(entry.source)
        let bytes = entry.source.utf8.count
        guard bytes <= 65_536 else { return blocks }
        var weight = bytes * 2 + 128 + blocks.count * 64
        for case let .table(rows) in blocks {
            for row in rows { weight += 32 + row.count * 32 }
        }
        guard weight <= Self.budget else { return blocks }
        while order.count >= Self.capacity || cost + weight > Self.budget {
            let oldest = order.removeFirst()
            if let item = items.removeValue(forKey: oldest) { cost -= item.cost }
        }
        order.append(entry.id)
        items[entry.id] = Item(source: entry.source, blocks: blocks, cost: weight)
        cost += weight
        return blocks
    }
}

// Presentation only. Unknown languages and large snippets are shown verbatim.
public struct Token: Equatable {
    public enum Style { case plain, keyword, string, comment, number, type }
    public let text: String
    public let style: Style

    private static let keywords: Set<String> = ["func", "let", "var", "if", "else", "return", "guard", "import",
                                                "struct", "enum", "class", "case", "switch", "in", "for", "true", "false"]

    public static func highlight(_ source: String, language: String) -> [Token] {
        guard language.lowercased() == "swift", source.utf8.count < 16_384 else {
            return [Token(text: source, style: .plain)]
        }
        var tail = source[...]
        var plainStart = source.startIndex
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
            // Emit a single attributed fragment for adjacent unstyled text,
            // rather than one allocation per space, delimiter or identifier.
            if style == .plain { continue }
            if plainStart < start { result.append(Token(text: String(source[plainStart..<start]), style: .plain)) }
            result.append(Token(text: String(source[start..<tail.startIndex]), style: style))
            plainStart = tail.startIndex
        }
        if plainStart < source.endIndex { result.append(Token(text: String(source[plainStart...]), style: .plain)) }
        return result
    }
}
