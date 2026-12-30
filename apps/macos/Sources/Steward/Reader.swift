import SwiftUI
import StewardCore

struct Reader: View {
    @Binding var session: Conversation
    let style: ReadingStyle
    let composeRequest: Int
    @FocusState private var composing: Bool
    @Environment(\.colorScheme) private var systemScheme

    private var terminal: Bool { session.mode == .terminal }
    private var terminalScheme: ColorScheme {
        switch style.palette {
        case .system: return systemScheme
        case .graphite: return .dark
        case .paper: return .light
        }
    }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                if let exercise = session.exercise {
                    LabBar(session: $session, exercise: exercise)
                    Divider()
                }
                if session.exercise?.hidden == true {
                    VStack(spacing: 8) {
                        Image(systemName: "eye.slash").font(.title)
                        Text("History hidden").font(.headline)
                        Text("Your draft is still editable.").foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    transcript
                }
                Composer(session: $session, style: style, focus: $composing)
            }
            .frame(minWidth: 406, maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.paper)
            .environment(\.colorScheme, terminal ? terminalScheme : systemScheme)
            if session.mode == .split {
                ExecutionFeed(session: $session, mono: style.mono)
                    .frame(minWidth: 248, idealWidth: 316, maxWidth: 450, maxHeight: .infinity)
                    .background(Color.paper)
                    .environment(\.colorScheme, terminalScheme)
            }
        }
        .onChange(of: composeRequest) { session.preview = false; composing = true }
    }

    // Keep the scroll target layout alive across mode changes. All three
    // projections use the same event identity, including collapsed tools.
    private var transcript: some View {
        let displayed = session.events
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: terminal ? 12 : 16) {
                ForEach(displayed) { event in
                    Group {
                        if terminal {
                            TerminalRow(event: event, session: $session, mono: style.mono)
                        } else {
                            ChatRow(event: event, session: $session, size: style.size, edit: beginDraft)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .id(event.id)
                    .contextMenu {
                        Button("Copy source") { if let source = session.source(for: event) { copyText(source) } }
                        if event.kind != .tool {
                            Button("Edit as new draft") { beginDraft(event, false) }.disabled(!session.draft.isEmpty)
                        }
                    }
                }
            }
            .scrollTargetLayout()
            .frame(maxWidth: terminal ? .infinity : style.width)
            .padding(.horizontal, terminal ? 16 : 26).padding(.vertical, terminal ? 16 : 24)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition(id: Binding<Int?>(get: { session.anchor }, set: { id in
            if let id, let event = displayed.first(where: { $0.id == id }), session.source(for: event) != nil {
                session.anchor = id
            }
        }), anchor: .top)
        .accessibilityLabel(terminal ? "Terminal transcript, not a shell" : "Conversation")
    }

    private func beginDraft(_ event: StewardCore.Event, _ reply: Bool) {
        if session.startDraft(from: event, reply: reply) { composing = true }
    }
}

private struct LabBar: View {
    @Binding var session: Conversation
    let exercise: DevelopmentExercise

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(exercise.status, systemImage: exercise.offline ? "wifi.slash" : "testtube.2")
                    .foregroundStyle(Color.tide)
                Spacer()
                Menu("Simulate") {
                    Button(exercise.offline ? "Reconnect now" : "Lose connection for 8 seconds") {
                        session.simulate(exercise.offline ? .reconnect : .interrupt, from: exercise)
                    }
                    Button(exercise.dropNextAck ? "Keep next acknowledgement" : "Drop next acknowledgement") {
                        session.simulate(.dropNextAck, from: exercise)
                    }
                    Button(exercise.rejectNext ? "Allow next admission" : "Reject next admission") {
                        session.simulate(.rejectNext, from: exercise)
                    }
                    Button("Reload reader from memory") { session.simulate(.reloadReader, from: exercise) }
                    Button(exercise.historyWithheld ? "Restore sample history access" : "Withhold history") {
                        session.simulate(.toggleHistory, from: exercise)
                    }
                }.fixedSize().disabled(exercise.stopped)
            }
            HStack {
                Text(exercise.receipt)
                Spacer()
                Text("Event \(exercise.cursor) · \(exercise.confirmedRuns) confirmed").monospacedDigit()
            }.font(.caption).foregroundStyle(.secondary)
            if exercise.dropNextAck { Text("Next acknowledgement will be lost").font(.caption.bold()) }
            if exercise.rejectNext { Text("Next submission will be refused").font(.caption.bold()) }
            if let id = exercise.recoverable {
                Button("Restore rejected text as a new draft") { session.simulate(.recover(id), from: exercise) }
                    .disabled(!session.draft.isEmpty).controlSize(.small)
            }
        }.padding(.horizontal, 16).padding(.vertical, 10)
    }
}

private struct Composer: View {
    @Binding var session: Conversation
    let style: ReadingStyle
    var focus: FocusState<Bool>.Binding
    @State private var info = false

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
                TextEditor(text: Binding(get: { session.draft }, set: { session.updateDraft($0, from: editor) }))
                    .font(session.mode == .terminal ? .system(size: style.mono, design: .monospaced) : .system(size: 15))
                    .scrollContentBackground(.hidden)
                    .autocorrectionDisabled()
                    .focused(focus)
                    .accessibilityLabel("Fictional Markdown draft, Command Return to send demo")
                    .frame(height: 48)
                    .overlay(alignment: .topLeading) {
                        if session.draft.isEmpty {
                            Text(session.mode == .terminal ? "Write a message, not a shell command…" : "Write a message…")
                                .font(.system(size: 15)).foregroundStyle(.secondary)
                                .padding(.leading, 6).allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
            }
            HStack(spacing: 12) {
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
                .buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command)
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
