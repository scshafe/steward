import SwiftUI
import StewardCore

struct ChatRow: View {
    let event: StewardCore.Event
    @Binding var session: Conversation
    let size: CGFloat
    let edit: (StewardCore.Event, Bool) -> Void

    var body: some View {
        switch event.kind {
        case .tool:
            DisclosureGroup(isExpanded: membership($session.expanded)) {
                Text(verbatim: event.source)
                    .font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                    .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: session.exercise?.provisional.contains(event.id) == true
                          ? "clock" : "checkmark.circle").foregroundStyle(Color.tide)
                    Text(event.title)
                    Spacer()
                    Text(event.time).font(.caption.monospacedDigit())
                }.font(.callout).foregroundStyle(.secondary)
            }
        case .proposal:
            VStack(alignment: .leading, spacing: 8) {
                Label("Suggestion · \(event.title)", systemImage: "lightbulb").font(.headline)
                Text(verbatim: event.source).font(.system(size: size - 1)).textSelection(.enabled)
                Button("Draft a reply") { edit(event, true) }
                    .disabled(!session.draft.isEmpty).controlSize(.small)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        case .owner, .answer:
            message
        }
    }

    private var message: some View {
        let owner = event.kind == .owner
        let source = session.raw.contains(event.id)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                if !owner { Brand().frame(width: 23, height: 23) }
                Text(session.label(for: event))
                    .font(.headline).foregroundStyle(owner ? Color.primary : Color.tide)
                Text(event.time).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                if session.exercise?.provisional.contains(event.id) == true { Text("Streaming…").font(.caption) }
                Spacer()
                Button { membership($session.raw).wrappedValue = !source } label: {
                    Image(systemName: source ? "text.alignleft" : "chevron.left.forwardslash.chevron.right")
                }
                .help(source ? "Rendered view" : "Show Markdown source")
                .accessibilityLabel(source ? "Rendered view" : "Show Markdown source")
                Button { edit(event, false) } label: { Image(systemName: "square.and.pencil") }
                    .disabled(!session.draft.isEmpty)
                    .help(session.draft.isEmpty ? "Edit as new draft" : "Finish the current draft first")
                    .accessibilityLabel("Edit as new draft")
                CopyButton(source: { session.source(for: event) })
            }.buttonStyle(.plain).foregroundStyle(.secondary)
            if source {
                Text(verbatim: event.source).font(.system(size: size - 2, design: .monospaced)).textSelection(.enabled)
            } else {
                MarkdownBody(blocks: event.blocks, size: size, copyCode: { session.code(for: event, block: $0) })
                if event.hasMap { WalkCard(route: $session.route).padding(.top, 4) }
            }
        }
        .padding(owner ? 15 : 0)
        .background(Color.tide.opacity(owner ? 0.065 : 0), in: RoundedRectangle(cornerRadius: 14))
    }

    private func membership(_ ids: Binding<Set<Int>>) -> Binding<Bool> {
        Binding(get: { ids.wrappedValue.contains(event.id) }, set: { value in
            guard session.source(for: event) != nil else { return }
            if value { ids.wrappedValue.insert(event.id) } else { ids.wrappedValue.remove(event.id) }
        })
    }
}

struct TerminalRow: View {
    let event: StewardCore.Event
    @Binding var session: Conversation
    let mono: CGFloat
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 10) {
                Text(event.time).foregroundStyle(.secondary)
                Text(session.label(for: event).uppercased()).bold()
                    .foregroundStyle(event.kind == .proposal ? Color.orange : Color.tide)
                if let status = session.outputStatus(event) { Text(status).font(.caption) }
                if !event.title.isEmpty { Text(event.title).bold() }
                Spacer()
                CopyButton(source: { session.source(for: event) })
            }
            Text(verbatim: event.source).textSelection(.enabled)
            if event.hasMap {
                Text(verbatim: "[\(session.route.rawValue)] \(session.route.stops) · \(session.route.timing)").foregroundStyle(.secondary)
            }
        }.font(.system(size: mono, design: .monospaced))
    }
}

struct ExecutionFeed: View {
    @Binding var session: Conversation
    let mono: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("Execution", systemImage: "waveform.path.ecg").font(.headline)
                Spacer()
                Text("Sample").font(.caption).foregroundStyle(.secondary)
            }.padding(16)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    ForEach(session.activity) { event in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Button { session.reveal(event) } label: {
                                    Label(event.title, systemImage: "arrow.up.left.circle")
                                        .multilineTextAlignment(.leading)
                                }.buttonStyle(.plain).foregroundStyle(Color.tide).help("Reveal in conversation")
                                Spacer(minLength: 4)
                                Text(event.time).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            if let status = session.outputStatus(event) { Text(status).font(.caption) }
                            Text(verbatim: event.source).font(.system(size: mono, design: .monospaced))
                                .textSelection(.enabled).lineSpacing(3)
                        }
                    }
                }.padding(16)
            }
        }
    }
}
