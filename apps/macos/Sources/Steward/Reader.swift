import SwiftUI
import StewardCore

struct Reader: View {
    @Binding var session: Conversation
    let style: ReadingStyle
    let composeRequest: Int
    @FocusState private var composing: Bool

    // This reader hosts only fictional sessions, including the lab. Scope
    // descendant AppStorage (notably the split divider) to those sessions.
    private static let sampleStore = UserDefaults(suiteName: "Steward.FictionalReading")

    var body: some View {
        if let store = Self.sampleStore {
            sampleReader.defaultAppStorage(store)
        } else {
            ContentUnavailableView("Sample preferences unavailable", systemImage: "slider.horizontal.3")
        }
    }

    private var sampleReader: some View {
        let snapshot = session
        let mapID = snapshot.mapID
        return VStack(spacing: 0) {
            if let exercise = session.exercise {
                LabBar(session: $session, exercise: exercise, identity: snapshot.readingIdentity)
                Divider()
            }
            if snapshot.origin == .project, let feed = snapshot.readingTranscript, !feed.activities.isEmpty {
                DisclosureGroup("Recent activity · \(feed.issues.count) needing attention") {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(feed.activities.suffix(12)) { row in
                                let record = DevelopmentRecord(row)
                                Button {
                                    guard session.readingTranscript?.revision == feed.revision,
                                          row.isCurrent(using: { session.readingEvent($0, from: snapshot)?.source }) else { return }
                                    session.anchor = row.id
                                } label: {
                                    HStack(alignment: .firstTextBaseline) {
                                        Text("#\(row.id)").monospacedDigit().foregroundStyle(Color.tide)
                                        VStack(alignment: .leading) {
                                            Text(verbatim: record.title).fontWeight(.medium)
                                            Text(verbatim: record.detail).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        if row.entry.role == .tool { Text(verbatim: record.stage.rawValue) }
                                        if let result = record.result { Text("Receipt #\(result)") }
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                }.buttonStyle(.plain)
                            }
                        }
                    }.frame(maxHeight: 154)
                }.font(.callout).padding(.horizontal, 16).padding(.vertical, 6)
            }
            TranscriptSurface(identity: snapshot.readingIdentity, transcript: snapshot.readingTranscript,
                              mode: snapshot.mode, anchor: snapshot.anchor, sample: true, style: style,
                              resolve: { session.readingEvent($0, from: snapshot)?.source },
                              pin: { entry in
                if let event = session.readingEvent(entry, from: snapshot) { session.anchor = event.id }
            }, edit: editor(from: snapshot), attachment: { entry, mode in
                if entry.id == mapID {
                    if mode == .terminal {
                        Text(verbatim: "[\(session.route.rawValue)] \(session.route.stops) · \(session.route.timing)")
                            .foregroundStyle(.secondary)
                    } else {
                        WalkCard(route: Binding(get: { snapshot.route }, set: { route in
                            if session.readingEvent(entry, from: snapshot) != nil { session.route = route }
                        })).padding(.top, 4)
                    }
                }
            }, composer: {
                Composer(session: $session, style: style, focus: $composing)
            })
        }
        .onChange(of: composeRequest) {
            guard session.acceptsEditor(snapshot) else { return }
            session.preview = false
            composing = true
        }
    }

    private func editor(from snapshot: Conversation) -> ((ReadingTranscript.Entry, Bool) -> Void)? {
        guard snapshot.draft.isEmpty else { return nil }
        return { entry, reply in
            guard session.acceptsEditor(snapshot), let event = session.readingEvent(entry, from: snapshot),
                  session.startDraft(from: event, reply: reply) else { return }
            composing = true
        }
    }
}

struct ReferenceReader: View {
    let source: Conversation
    private let current: () -> Conversation?
    @State private var anchor: Int?
    @State private var mode: Mode
    private static let store = UserDefaults(suiteName: "Steward.FictionalReference")

    // Take the initial bookmark and mode once. This window has no writable
    // session binding; every retained action still resolves a live source.
    init(source: Conversation, current: @escaping () -> Conversation?) {
        self.source = source; self.current = current
        _anchor = State(initialValue: source.anchor)
        _mode = State(initialValue: source.mode)
    }

    var body: some View {
        if let store = Self.store {
            TranscriptSurface(identity: source.readingIdentity, transcript: source.readingTranscript,
                              mode: mode, anchor: anchor, sample: true,
                              resolve: { current()?.readingEvent($0, from: source)?.source },
                              pin: { entry in
                if let live = current(), live.readingTranscript?.revision == source.readingTranscript?.revision,
                   live.readingEvent(entry, from: source) != nil { anchor = entry.id }
            }, attachment: { _, _ in EmptyView() }, composer: { EmptyView() })
            .defaultAppStorage(store)
            .focusedSceneValue(\.sessionTarget, .reference($mode))
            .navigationTitle(source.title).navigationSubtitle("Fictional · read only")
            .toolbar {
                Picker("Reference mode", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
            }
            .onChange(of: source.readingTranscript == nil) { if source.readingTranscript == nil { anchor = nil } }
        }
    }
}

private struct LabBar: View {
    @Binding var session: Conversation
    let exercise: DevelopmentExercise
    let identity: UUID

    private func simulate(_ action: DevelopmentExercise.Action) {
        guard session.readingIdentity == identity else { return }
        session.simulate(action, from: exercise)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(exercise.status, systemImage: exercise.offline ? "wifi.slash" : "testtube.2")
                    .foregroundStyle(Color.tide)
                Spacer()
                Menu("Simulate") {
                    Button(exercise.offline ? "Reconnect now" : "Lose connection for 8 seconds") {
                        simulate(exercise.offline ? .reconnect : .interrupt)
                    }
                    Button(exercise.dropNextAck ? "Keep next acknowledgement" : "Drop next acknowledgement") {
                        simulate(.dropNextAck)
                    }
                    Button(exercise.rejectNext ? "Allow next admission" : "Reject next admission") {
                        simulate(.rejectNext)
                    }
                    Button("Reload reader from memory") { simulate(.reloadReader) }
                    Button(exercise.historyWithheld ? "Restore sample history access" : "Withhold history") {
                        simulate(.toggleHistory)
                    }
                }.fixedSize().disabled(exercise.stopped)
            }
            HStack {
                Text(exercise.receipt)
                Spacer()
                Text("Event \(exercise.cursor) · \(exercise.confirmedRuns) confirmed").monospacedDigit()
            }.font(.caption).foregroundStyle(.secondary)
            if exercise.hidden && !exercise.stopped { Text("History hidden · your draft is still editable").font(.callout) }
            if exercise.dropNextAck { Text("Next acknowledgement will be lost").font(.caption.bold()) }
            if exercise.rejectNext { Text("Next submission will be refused").font(.caption.bold()) }
            if let id = exercise.recoverable {
                Button("Restore rejected text as a new draft") { simulate(.recover(id)) }
                    .disabled(!session.draft.isEmpty).controlSize(.small)
            }
        }.padding(.horizontal, 16).padding(.vertical, 10)
    }
}

// The study uses the same native input field, without a Send action.
struct FictionalDraftField: View {
    @Binding var text: String
    let terminal: Bool
    let font: Font
    let height: CGFloat
    var focus: FocusState<Bool>.Binding

    var body: some View {
        TextEditor(text: $text)
            .font(font).scrollContentBackground(.hidden).autocorrectionDisabled()
            .focused(focus).frame(height: height)
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text(terminal ? "Write a message, not a shell command…" : "Write a message…")
                        .font(font).foregroundStyle(.secondary)
                        .padding(.leading, 6).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
    }
}

private struct Composer: View {
    @Binding var session: Conversation
    let style: ReadingStyle
    var focus: FocusState<Bool>.Binding
    @State private var info = false
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    private var editorFont: Font {
        session.mode == .terminal ? .system(size: style.mono * scale, design: .monospaced) : .system(size: style.size * scale)
    }

    var body: some View {
        let editor = session
        VStack(spacing: 8) {
            if session.preview {
                let blocks = Block.parse(editor.draft)
                ScrollView {
                    MarkdownBody(blocks: blocks, size: style.size, copyCode: { index in
                        guard session.acceptsEditor(editor), blocks.indices.contains(index),
                              case let .code(_, text) = blocks[index] else { return nil }
                        return text
                    })
                        .frame(maxWidth: .infinity, alignment: .leading).padding(6)
                }.frame(height: 108)
            } else {
                FictionalDraftField(text: Binding(get: { session.draft }, set: { session.updateDraft($0, from: editor) }),
                                     terminal: session.mode == .terminal, font: editorFont,
                                     height: max(54, 3 * style.size * scale), focus: focus)
                    .accessibilityLabel("Fictional Markdown draft, Command Return to send demo")
            }
            if let enclosure = editor.enclosure {
                HStack {
                    VStack(alignment: .leading) {
                        Text(verbatim: enclosure.rawValue).fontWeight(.medium)
                        Text(verbatim: enclosure.preview)
                        Text("Fictional preview only · remove to send").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Remove") { session.stage(nil, from: editor) }
                }.font(.callout)
            }
            HStack(spacing: 12) {
                Menu {
                    ForEach(Conversation.Enclosure.allCases, id: \.self) { sample in
                        Button(sample.rawValue) { session.stage(sample, from: editor) }
                    }
                } label: { Label("Preview a fictional attachment", systemImage: "paperclip") }
                    .labelStyle(.iconOnly).fixedSize().help("Sample attachments · transmission unavailable")
                Button { info.toggle() } label: {
                    Label(session.exercise == nil ? "Offline demo" : "Memory only", systemImage: "info.circle")
                }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .popover(isPresented: $info) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Fictional · memory only").font(.headline)
                            Text("There is no server, model or shell. Messages and drafts reset when you quit. Use invented text only.")
                                .fixedSize(horizontal: false, vertical: true)
                        }.frame(width: 236, alignment: .leading).padding()
                    }
                Spacer(minLength: 0)
                Button(session.preview ? "Edit" : "Preview") {
                    guard session.acceptsEditor(editor) else { return }
                    session.preview.toggle()
                    focus.wrappedValue = !session.preview
                }.buttonStyle(.plain).disabled(session.draft.isEmpty)
                Button {
                    guard session.acceptsEditor(editor) else { return }
                    session.postDemo(at: Date.now.formatted(date: .omitted, time: .shortened))
                    focus.wrappedValue = true
                } label: {
                    HStack(spacing: 6) { Text("Send demo"); Text("⌘↩").opacity(0.85) }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(focus.wrappedValue && !session.preview ? KeyboardShortcut(.return, modifiers: .command) : nil)
                .help("Add to the fictional conversation only").disabled(!session.canPost)
            }.font(.callout)
        }
        .padding(12)
        .background(.background, in: RoundedRectangle(cornerRadius: 15))
        .overlay(RoundedRectangle(cornerRadius: 15).stroke(focus.wrappedValue ? Color.tide : Color.primary.opacity(0.16)))
        .shadow(color: .black.opacity(0.045), radius: 8, y: 3)
        .frame(maxWidth: session.mode == .terminal ? .infinity : style.width)
        .padding(.horizontal, 20).padding(.bottom, 18).padding(.top, 8)
    }
}
