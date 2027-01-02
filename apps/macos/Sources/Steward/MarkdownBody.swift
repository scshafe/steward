import AppKit
import SwiftUI
import StewardCore

@MainActor
func copyText(_ source: String) {
    let board = NSPasteboard.general
    board.clearContents()
    board.setString(source, forType: .string)
}

struct CopyButton: View {
    let source: () -> String?
    @State private var copied = false
    var body: some View {
        Button {
            guard let text = source() else { return }
            copyText(text)
            copied = true
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(.plain).help("Copy source").accessibilityLabel(copied ? "Copied" : "Copy source")
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            guard !Task.isCancelled else { return }
            copied = false
        }
    }
}

struct MarkdownBody: View {
    let blocks: [Block]
    let size: CGFloat
    let copyCode: (Int) -> String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks.indices, id: \.self) { index in
                switch blocks[index] {
                case let .heading(level, text):
                    inline(text)
                        .font(.system(size: size + (level == 1 ? 9 : level == 2 ? 5 : 2), weight: .semibold))
                        .padding(.top, index == 0 ? 0 : 6)
                        .accessibilityAddTraits(.isHeader)
                case let .paragraph(text):
                    inline(text).lineSpacing(4)
                case let .item(marker, text):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(marker).monospacedDigit().foregroundStyle(Color.tide).frame(minWidth: 16)
                        inline(text).lineSpacing(3)
                    }
                case let .code(language, body):
                    CodeBlock(language: language, source: body, size: size, copy: { copyCode(index) })
                case let .table(rows):
                    table(rows)
                }
            }
        }
        .font(.system(size: size)).textSelection(.enabled)
    }

    private func inline(_ text: String) -> some View {
        InlineMarkdown(source: text).equatable()
    }

    private func table(_ rows: [[String]]) -> some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 9) {
                ForEach(rows.indices, id: \.self) { row in
                    GridRow {
                        ForEach(rows[row].indices, id: \.self) { col in
                            inline(rows[row][col]).fontWeight(row == 0 ? .semibold : .regular)
                        }
                    }
                    if row == 0 { Divider().gridCellUnsizedAxes(.horizontal) }
                }
            }
            .font(.system(size: size - 1)).monospacedDigit().padding(14)
        }.background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
    }
}

// Only the display leaves skip redundant parsing. Copy callbacks always come
// from the latest render and still have to resolve a current disclosure.
private struct InlineMarkdown: View, Equatable {
    let source: String

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.source.utf8.elementsEqual(rhs.source.utf8)
    }

    var body: some View {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard var styled = try? AttributedString(markdown: source, options: options) else { return Text(verbatim: source) }
        styled.link = nil
        return Text(styled)
    }
}

private struct CodeBlock: View {
    let language: String
    let source: String
    let size: CGFloat
    let copy: () -> String?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(verbatim: language.isEmpty ? "CODE" : language.uppercased())
                    .font(.caption.bold()).tracking(1).lineLimit(1)
                Spacer()
                CopyButton(source: copy)
            }.foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 9)
            Divider()
            ScrollView(.horizontal) {
                CodeText(language: language, source: source, dark: scheme == .dark, highContrast: contrast == .increased)
                    .equatable().font(.system(size: max(13, size - 2), design: .monospaced))
                    .lineSpacing(4).fixedSize().textSelection(.enabled).padding(14)
            }
        }.background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct CodeText: View, Equatable {
    let language, source: String
    let dark, highContrast: Bool

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.dark == rhs.dark && lhs.highContrast == rhs.highContrast &&
            lhs.language == rhs.language && lhs.source.utf8.elementsEqual(rhs.source.utf8)
    }

    var body: some View {
        if highContrast || source.utf8.count >= 16_384 || language.lowercased() != "swift" {
            Text(verbatim: source)
        } else { Text(styled) }
    }

    private var styled: AttributedString {
        var text = AttributedString()
        for token in Token.highlight(source, language: language) {
            var fragment = AttributedString(token.text)
            switch token.style {
            case .plain: break
            case .keyword: fragment.foregroundColor = dark ? Color.pink : Color.purple
            case .comment: fragment.foregroundColor = Color.secondary
            case .number: fragment.foregroundColor = Color.blue
            case .string: fragment.foregroundColor = dark ? Color.orange : Color.brown
            case .type: fragment.foregroundColor = Color.tide
            }
            text.append(fragment)
        }
        return text
    }
}
