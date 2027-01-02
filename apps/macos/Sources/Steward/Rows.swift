import AppKit
import Combine
import SwiftUI
import StewardCore

private struct RowBounds: PreferenceKey {
    var rows: [Int: Anchor<CGRect>] = [:]
    var headings: [Anchor<CGRect>] = []

    static var defaultValue: RowBounds { RowBounds() }
    static func reduce(value: inout RowBounds, nextValue: () -> RowBounds) {
        let next = nextValue()
        value.rows.merge(next.rows, uniquingKeysWith: { _, new in new })
        value.headings.append(contentsOf: next.headings)
    }
}

// Locate this stack's native clip view without installing an event monitor or
// retaining a reader, its sources or its actions in an AppKit coordinator.
private struct StackProbe: NSViewRepresentable {
    final class Handle {
        weak var view: NSView?
        var shift: (id: Int, offset: CGFloat)?
        var change: UInt64 = 0
    }
    final class Marker: NSView { override var isFlipped: Bool { true } }
    let handle: Handle
    func makeNSView(context: Context) -> NSView { Marker(frame: .zero) }
    func updateNSView(_ view: NSView, context: Context) { handle.view = view }
}

private struct ReadingLayout: Equatable {
    let start: Int
    let destination: ReadingLocation.Destination?
    let viewport: CGSize
    let dragging: Bool
    let row: CGRect?
}

private struct LiveReadingInput: ViewModifier {
    let destination: ReadingLocation.Destination?
    let start: Int
    let viewport: CGSize
    let dragging: Bool
    let recover: (ReadingLocation.Destination) -> Void
    let moved: (Int) -> Bool
    @State private var handle = StackProbe.Handle()

    private func exposedClip(_ clip: CGRect, headings: [CGRect]) -> CGRect {
        var visible = clip
        // Only the contiguous band covering the top edge is pinned. A heading
        // being pushed offscreen covers just the part below that edge.
        for heading in headings {
            if heading.minY > visible.minY { break }
            guard heading.maxY > visible.minY, heading.minX < clip.maxX, heading.maxX > clip.minX else { continue }
            visible.origin.y = heading.maxY
            visible.size.height = max(0, clip.maxY - heading.maxY)
        }
        return visible
    }

    private func layout(_ frames: [Int: CGRect]) -> ReadingLayout {
        let row: CGRect?
        if case let .row(id)? = destination { row = frames[id] } else { row = nil }
        return ReadingLayout(start: start, destination: destination, viewport: viewport, dragging: dragging, row: row)
    }

    // Recover only a completely clipped bookmark after reflow. Don't snap a
    // partially exposed tall row back to its start, or pin a layout as input.
    private func reflow(_ old: ReadingLayout, _ new: ReadingLayout, headings: [CGRect]) {
        guard let destination, new.destination == destination,
              !new.dragging, let view = handle.view, view.window != nil,
              let scroll = view.enclosingScrollView else { return }
        let clip = scroll.contentView
        handle.change &+= 1
        // During a live window shift the leading row may be very tall, or
        // partially under a pinned heading. Restore the exact exposed portion
        // once the lazy stack has materialized that row in its new layout.
        if let shift = handle.shift, destination == .row(shift.id) {
            guard let row = new.row else {
                if old.start != new.start { recover(destination) }
                return
            }
            handle.shift = nil
            // SwiftUI finishes its own scrollTo adjustment after onChange.
            // Apply only the residual, unless new input or layout superseded it.
            let marker = handle, change = marker.change
            DispatchQueue.main.async { [weak marker, weak view] in
                guard let marker, marker.change == change, let view, marker.view === view,
                      view.window != nil, let scroll = view.enclosingScrollView else { return }
                let clip = scroll.contentView
                let delta = row.minY - view.convert(clip.bounds, from: clip).minY - shift.offset
                if abs(delta) > 0.5 {
                    clip.scroll(to: CGPoint(x: clip.bounds.minX, y: clip.bounds.minY + delta))
                    scroll.reflectScrolledClipView(clip)
                }
            }
            return
        }
        handle.shift = nil
        if old.start != new.start { recover(destination); return }
        guard old.destination == destination else { return }
        let resized = old.dragging || old.viewport != new.viewport
        if case .tail = destination {
            if resized { recover(destination) }
            return
        }
        let visible = exposedClip(view.convert(clip.bounds, from: clip), headings: headings)
        guard visible.width > 0, visible.height > 0 else { return }
        if let row = new.row, row.intersects(visible) { return }
        // A disclosure can push the bookmark entirely out of the lazy stack.
        // Test its old frame against the *current* clip: scrolling the clip
        // away from that frame must not pull the reader back.
        if !resized {
            guard let before = old.row, before.intersects(visible),
                  new.row?.minY != before.minY else { return }
        }
        recover(destination)
    }

    func body(content: Content) -> some View {
        content.backgroundPreferenceValue(RowBounds.self) { anchors in
            GeometryReader { space in
                let frames = anchors.rows.mapValues { space[$0] }
                let headings = anchors.headings.map { space[$0] }.sorted { $0.minY < $1.minY }
                StackProbe(handle: handle).allowsHitTesting(false).accessibilityHidden(true)
                    .onChange(of: layout(frames)) { old, new in reflow(old, new, headings: headings) }
                    .onReceive(NotificationCenter.default.publisher(for: NSScrollView.didLiveScrollNotification)) { note in
                        // Layout and scrollTo can move the clip, but aren't live
                        // input. Ignore the other pane and nested code scrollers.
                        guard let view = handle.view, view.window != nil,
                              let scroll = note.object as? NSScrollView, view.enclosingScrollView === scroll else { return }
                        handle.change &+= 1
                        let clip = scroll.contentView
                        let visible = exposedClip(view.convert(clip.bounds, from: clip), headings: headings)
                        if let id = ReadingLocation.leadingRow(frames, visible: visible), let frame = frames[id] {
                            let offset = frame.minY - view.convert(clip.bounds, from: clip).minY
                            if moved(id) { handle.shift = (id, offset) }
                        }
                    }
            }
        }
    }
}

extension View {
    func readingRow(_ position: Int) -> some View {
        anchorPreference(key: RowBounds.self, value: .bounds) { RowBounds(rows: [position: $0]) }.id(position)
    }

    func readingHeading() -> some View {
        anchorPreference(key: RowBounds.self, value: .bounds) { RowBounds(headings: [$0]) }
    }

    func onReadingScroll(keeping destination: ReadingLocation.Destination?, start: Int, viewport: CGSize, dragging: Bool,
                          recover: @escaping (ReadingLocation.Destination) -> Void,
                          moved: @escaping (Int) -> Bool) -> some View {
        modifier(LiveReadingInput(destination: destination, start: start, viewport: viewport, dragging: dragging,
                                  recover: recover, moved: moved))
    }
}

// Never style a string supplied by the speaker as an execution result.
private struct StatusLine: View {
    let status: ReadingTranscript.Status
    let sample: Bool
    let font: Font
    @Environment(\.colorSchemeContrast) private var contrast

    private var marker: (String, Color) {
        switch status.tone {
        case .neutral: return ("doc.text", .secondary)
        case .pending: return ("clock", .tide)
        case .attention: return ("exclamationmark.triangle.fill", .orange)
        case .failure: return ("xmark.octagon.fill", .red)
        case .success: return ("checkmark.circle", .tide)
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: marker.0)
                .foregroundStyle(contrast == .increased ? Color.primary : marker.1)
                .accessibilityHidden(true)
            Text(verbatim: (sample ? "Sample · " : "") + status.title)
                .fontWeight(status.needsAttention ? .semibold : .medium)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(font).accessibilityElement(children: .combine)
    }
}

private struct Literal: View {
    let label: String
    let entry: ReadingTranscript.Entry
    let mono: CGFloat
    let resolve: (ReadingTranscript.Entry) -> String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("\(label) #\(entry.id)").monospacedDigit()
                if !entry.time.isEmpty { Text(verbatim: entry.time) }
                Spacer(minLength: 4)
                CopyButton(source: { resolve(entry) })
            }.foregroundStyle(.secondary)
            if !entry.title.isEmpty { Text(verbatim: entry.title).fontWeight(.medium) }
            Text(verbatim: entry.source).lineSpacing(3).textSelection(.enabled)
        }.font(.system(size: mono, design: .monospaced))
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Identical receipt semantics in both panes and all modes. The two sources
/// have independent identities and copy guards, even in a single disclosure.
struct ReceiptLine: View {
    let row: ReadingTranscript.Row
    let sample: Bool
    let mono: CGFloat
    let terminal: Bool
    let visit: ReadingLocation.Visit?
    let resolve: (ReadingTranscript.Entry) -> String?
    @State private var disclosure = ReadingDisclosure()

    var body: some View {
        if let status = row.status {
            let open = Binding(get: {
                disclosure.isOpen(row, visit: visit, terminal: terminal)
            }, set: { disclosure.set($0, for: row, visit: visit, resolve: resolve) })
            DisclosureGroup(isExpanded: open) {
                VStack(alignment: .leading, spacing: 8) {
                    if !status.detail.isEmpty {
                        Text(verbatim: status.detail).textSelection(.enabled).monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if row.entry.role == .tool {
                        Literal(label: row.result == nil ? "Activity" : "Reservation", entry: row.entry,
                                mono: mono, resolve: resolve)
                        if let result = row.result {
                            Literal(label: "Result", entry: result, mono: mono, resolve: resolve)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    StatusLine(status: status, sample: sample,
                               font: terminal ? .system(size: mono, design: .monospaced) : .callout)
                    Spacer(minLength: 0)
                    if let label = row.entry.eventLabel {
                        Text(verbatim: label).foregroundStyle(.secondary)
                    }
                    Text("#\(row.id)").monospacedDigit().foregroundStyle(.secondary)
                        .accessibilityLabel("Event \(row.id)")
                }
            }
            .font(terminal ? .system(size: mono, design: .monospaced) : .callout)
        }
    }
}

struct ReceiptJump: View {
    let position: Int
    let toExecution: Bool
    let jump: () -> Void

    var body: some View {
        let label = toExecution ? "Show receipt in execution, event \(position)" : "Inspect event \(position) in conversation"
        Button(action: jump) {
            Image(systemName: toExecution ? "arrow.right.circle" : "arrow.left.circle")
                .font(.body).frame(width: 22, height: 22)
        }.buttonStyle(.plain).foregroundStyle(Color.tide).help(label).accessibilityLabel(label)
    }
}

struct TranscriptRow<Attachment: View>: View {
    typealias Entry = ReadingTranscript.Entry
    let row: ReadingTranscript.Row
    let mode: Mode
    let style: ReadingStyle
    let sample: Bool
    let visit: ReadingLocation.Visit?
    let resolve: (Entry) -> String?
    let edit: ((Entry, Bool) -> Void)?
    let link: Int?
    let jump: () -> Void
    let attachment: Attachment
    let markdown: ReadingBlockCache
    let generation: [UUID]
    @State private var raw = false
    @Environment(\.colorSchemeContrast) private var contrast

    private var entry: Entry { row.entry }
    private var inspecting: Bool { visit?.position == row.id }

    private func startDraft(reply: Bool = false) {
        guard resolve(entry) != nil else { return }
        edit?(entry, reply)
    }
    private var owner: Bool { entry.role == .owner }
    private var terminal: Bool { mode == .terminal }
    private var mono: Font { .system(size: style.mono, design: .monospaced) }
    private var speaker: String {
        switch entry.role {
        case .owner: return "You"
        case .answer: return entry.speaker.isEmpty ? "Steward" : entry.speaker
        case .notice: return "Notice"
        case .proposal: return "Suggestion"
        case .tool: return "Activity"
        }
    }
    private var canEdit: Bool { entry.role != .tool && entry.role != .notice && !entry.source.isEmpty }

    var body: some View {
        Group {
            if entry.role == .tool {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    receipt
                    linkButton
                }
            } else {
                VStack(alignment: .leading, spacing: terminal ? 4 : 10) {
                    header
                    if row.status != nil { receipt }
                    if !entry.title.isEmpty { Text(verbatim: entry.title).fontWeight(.medium) }
                    if !entry.source.isEmpty { content }
                    if !raw || terminal { attachment }
                    if entry.role == .proposal, !terminal {
                        Button("Draft a reply") { startDraft(reply: true) }.disabled(edit == nil).controlSize(.small)
                    }
                }
                .font(terminal ? mono : .system(size: style.size))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(owner && !terminal ? 15 : 0)
                .background {
                    if owner && !terminal {
                        RoundedRectangle(cornerRadius: 14)
                            .fill(Color.tide.opacity(contrast == .increased ? 0.14 : 0.075))
                    }
                }
            }
        }
        .padding(.vertical, inspecting ? 6 : 0)
        .overlay(alignment: .leading) {
            if inspecting { Capsule().fill(Color.tide).frame(width: 3).offset(x: -9).accessibilityHidden(true) }
        }
        .contextMenu {
            Button("Copy source") { if let source = resolve(entry) { copyText(source) } }
                .disabled(entry.source.isEmpty)
            if canEdit {
                Button("Edit as new draft") { startDraft() }.disabled(edit == nil)
            }
        }
    }

    private var receipt: some View {
        ReceiptLine(row: row, sample: sample, mono: style.mono, terminal: terminal,
                    visit: visit, resolve: resolve)
    }

    @ViewBuilder private var linkButton: some View {
        if let link { ReceiptJump(position: link, toExecution: true, jump: jump) }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if terminal { Text("#\(entry.id)").foregroundStyle(.secondary) }
            Text(verbatim: terminal ? speaker.uppercased() : speaker).fontWeight(.semibold)
                .foregroundStyle(owner || entry.role == .notice ? Color.primary : Color.tide)
                .accessibilityAddTraits(.isHeader)
            if !entry.time.isEmpty { Text(verbatim: entry.time).foregroundStyle(.secondary).monospacedDigit() }
            if let label = entry.eventLabel { Text(verbatim: label).foregroundStyle(.secondary) }
            Spacer(minLength: 2)
            if !terminal && (entry.role == .answer || owner) && !entry.source.isEmpty {
                Button { if resolve(entry) != nil { raw.toggle() } } label: {
                    Image(systemName: raw ? "text.alignleft" : "chevron.left.forwardslash.chevron.right")
                }.help(raw ? "Rendered view" : "Show Markdown source")
                    .accessibilityLabel(raw ? "Rendered view" : "Show Markdown source")
            }
            if !terminal && canEdit && entry.role != .proposal && edit != nil {
                Button { startDraft() } label: { Image(systemName: "square.and.pencil") }
                    .help("Edit as new draft").accessibilityLabel("Edit as new draft")
            }
            if !entry.source.isEmpty { CopyButton(source: { resolve(entry) }) }
            linkButton
        }.buttonStyle(.plain).font(terminal ? mono : .callout)
    }

    @ViewBuilder private var content: some View {
        if terminal || raw {
            Text(verbatim: entry.source).font(mono).textSelection(.enabled).lineSpacing(3)
        } else if entry.role == .notice || entry.role == .proposal || entry.provisional {
            Text(verbatim: entry.source).textSelection(.enabled).lineSpacing(4)
                .font(entry.role == .notice ? .callout : .system(size: style.size))
        } else {
            let blocks = markdown.blocks(for: entry, generation: generation)
            MarkdownBody(blocks: blocks, size: style.size) { index in
                guard let current = resolve(entry) else { return nil }
                let authorized = Block.parse(current)
                guard authorized.indices.contains(index), case let .code(_, source) = authorized[index] else { return nil }
                return source
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
