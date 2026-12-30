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
            if copied {
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        }
    }
}

struct MarkdownBody: View {
    let blocks: [Block]
    let size: CGFloat
    let canCopy: () -> Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks.indices, id: \.self) { index in
                switch blocks[index] {
                case let .heading(level, text):
                    inline(text)
                        .font(.system(size: size + (level == 1 ? 10 : 3), weight: .semibold,
                                      design: level == 1 ? .serif : .default))
                        .accessibilityAddTraits(.isHeader)
                case let .paragraph(text):
                    inline(text).lineSpacing(4)
                case let .item(marker, text):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(marker).monospacedDigit().foregroundStyle(Color.tide).frame(minWidth: 16)
                        inline(text)
                    }
                case let .code(language, body):
                    CodeBlock(language: language, source: body, size: size, canCopy: canCopy)
                case let .table(rows):
                    table(rows)
                }
            }
        }
        .font(.system(size: size)).textSelection(.enabled)
    }

    private func inline(_ text: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard let styled = try? AttributedString(markdown: text, options: options) else { return Text(verbatim: text) }
        return Text(styled)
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

private struct CodeBlock: View {
    let language: String
    let source: String
    let size: CGFloat
    let canCopy: () -> Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(language.isEmpty ? "CODE" : language.uppercased()).font(.caption.bold()).tracking(1)
                Spacer()
                CopyButton(source: { canCopy() ? source : nil })
            }.foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 9)
            Divider()
            ScrollView(.horizontal) {
                Text(styled).font(.system(size: size - 2, design: .monospaced))
                    .lineSpacing(4).fixedSize().padding(14)
            }
        }.background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
    }

    private var styled: AttributedString {
        var text = AttributedString()
        for token in Token.highlight(source, language: language) {
            var fragment = AttributedString(token.text)
            switch token.style {
            case .plain: break
            case .keyword: fragment.foregroundColor = scheme == .dark ? Color.pink : Color.purple
            case .comment: fragment.foregroundColor = Color.secondary
            case .number: fragment.foregroundColor = Color.blue
            case .string: fragment.foregroundColor = scheme == .dark ? Color.orange : Color.brown
            case .type: fragment.foregroundColor = Color.tide
            }
            text.append(fragment)
        }
        return text
    }
}
