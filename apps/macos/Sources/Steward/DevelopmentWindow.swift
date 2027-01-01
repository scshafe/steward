import SwiftUI
import AppKit
import StewardCore

@MainActor
final class DevelopmentConnection: ObservableObject {
    @Published private(set) var session: DesktopSession?
    @Published private(set) var message = "Checking this Mac…"
    @Published private(set) var generation = UUID()
    @Published private var gesture: UUID?
    var sending: Bool { gesture != nil }
    @Published private(set) var limit = false
    private var link: DesktopLink?
    private(set) var preview: DesktopSession.Preview?
    private var visibilityTimer: Task<Void, Never>?
    private var flight: UUID?
    private var stopped = false
    private var active = true
    private var connected = false
    private(set) var verifyBookmark: (() throws -> Bool)?
    static let verifying = CommandLine.arguments.contains("--verify-development")

    func run() async {
        do {
            #if STEWARD_WINDOW_CHECK
            let purpose = Enrollment.Purpose.rehearsal
            #else
            let purpose = Enrollment.Purpose.development
            #endif
            if ProcessInfo.processInfo.arguments.contains("--offline-preview") ||
                Bundle.main.object(forInfoDictionaryKey: "StewardPreviewOnly") as? Bool != false {
                let example = DesktopSession.Preview(simulatedReceipts: true)
                preview = example
                session = try DesktopSession(stream: example.stream, checkpoint: nil) { _ in }
            } else if let config = try Enrollment.load(for: purpose) {
                let vault = try DesktopVault(config.stream, purpose: purpose)
                session = try DesktopSession(stream: config.stream, checkpoint: vault.load(),
                                             readOnly: Self.verifying || config.access != .compose,
                                             snapshot: config.snapshot, save: vault.save)
                if Self.verifying, CommandLine.arguments.contains("--verify-compaction"), let current = session {
                    let draft = Data(current.draft.utf8), anchor = current.anchor
                    verifyBookmark = {
                        guard let bytes = try vault.load() else { return false }
                        let saved = try DesktopSession(stream: config.stream, checkpoint: bytes, readOnly: true) { _ in
                            throw DesktopSession.Problem.blocked
                        }
                        return saved.outcome == .interrupted && !saved.canRestore && saved.anchor == anchor &&
                            Data(saved.draft.utf8) == draft && Data(current.draft.utf8) == draft
                    }
                }
                link = DesktopLink(config)
            } else {
                message = "This Mac hasn’t been connected yet."
                return
            }
        } catch {
            message = "Check enrollment, Keychain access and other open copies of Steward."
            return
        }
        defer { disconnect() }
        var failures = 0
        while !Task.isCancelled && !stopped {
            if active && flight == nil && !sending {
                await exchange(.read)
                // An offline worker can still have a healthy, paginated journal.
                failures = connected ? 0 : min(failures + 1, 5)
            }
            let delay: Int
            if !active || flight != nil { delay = 200 }
            else if failures > 0 { delay = 500 << failures }
            else if session?.behind == true { delay = 15 }
            else { delay = session?.status == .running ? 300 : 1200 }
            try? await Task.sleep(for: .milliseconds(delay))
        }
    }

    func disconnect() {
        connected = false
        visibilityTimer?.cancel()
        preview?.disconnect()
        generation = UUID()
        flight = nil
        gesture = nil
        session?.disconnect()
        link?.disconnect()
        if !stopped { message = "Disconnected · reconnecting automatically" }
    }
    func suspend(_ value: Bool) {
        active = !value
        if value { disconnect(); message = "Paused" }
    }
    private func fault() {
        stopped = true
        disconnect()
        message = "Paused for review · verify session and local storage before reopening."
    }
    func edit(_ text: String, from id: UUID) {
        guard generation == id && active && !stopped else { return }
        limit = text.utf16.count > 32000
        do { try session?.edit(text) }
        catch DesktopSession.Problem.blocked where limit { return }
        catch { fault() }
    }
    func pin(_ id: Int, from token: UUID) {
        guard generation == token, !Self.verifying else { return }
        do { try session?.pin(id) } catch { fault() }
    }
    func recover(from id: UUID) {
        guard generation == id, !sending, session?.canRestore == true else { return }
        do { try session?.recover(); generation = UUID() } catch { fault() }
    }

    func send(_ intent: DesktopSession.SendIntent?) {
        guard active, !stopped, connected, let session, let intent,
              session.sendIntent == intent, !sending, !limit else { return }
        // A gesture cannot be queued behind a read or replayed after reconnect.
        guard flight == nil else { message = "Refreshing · try again when ready"; return }
        let token = UUID()
        gesture = token
        Task {
            defer { if gesture == token { gesture = nil } }
            @MainActor func current() -> Bool {
                !Task.isCancelled && gesture == token && active && connected && !stopped && !limit &&
                    self.session === session && session.sendIntent == intent
            }
            guard current() else { return }
            if !session.composing {
                await exchange(.claim)
                guard current(), session.canSend else {
                    // The draft or head changed while acquiring the lease.
                    // Release a now-unused lease without sending anything.
                    if gesture == token && session.composing { disconnect() }
                    return
                }
            }
            await exchange(.submit)
            // Older controllers keep the composing lease until EOF. Release
            // that connection; the next connection only reconciles by lookup.
            if gesture == token && session.composing { disconnect() }
        }
    }

    private func exchange(_ action: DesktopSession.Action) async {
        #if STEWARD_WINDOW_CHECK
        guard action == .read else { fault(); return }
        #endif
        guard let session, flight == nil, active, !stopped else { return }
        let token = UUID()
        flight = token
        defer { if flight == token { flight = nil } }
        do {
            let data = try session.begin(action)
            if action == .submit { generation = UUID() }
            let result: Data
            if let preview { result = try preview.exchange(data) }
            else if let link { result = try await link.exchange(data, open: action == .read) }
            else { throw LinkError.offline }
            guard !Task.isCancelled, flight == token else { return }
            try session.receive(result)
            connected = true
            visibilityTimer?.cancel()
            visibilityTimer = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(6)) } catch { return }
                self?.disconnect()
            }
            switch session.status {
            case .offline: message = "Worker offline"
            case .held: message = "Inspection only · unfinished operation or controller loss"
            case .running: message = "Working"
            case .idle: message = session.behind ? "Catching up…" : (session.composing || session.mayClaim) ? "Ready" : "Read only"
            }
        } catch DesktopSession.Problem.blocked { message = "Action unavailable" }
        catch LinkError.offline { lost(token) }
        catch is CocoaError { lost(token) }
        catch is POSIXError { lost(token) }
        catch { if flight == token { fault() } }
    }
    private func lost(_ token: UUID) {
        guard flight == token else { return }
        disconnect()
        message = "Disconnected · reconnecting automatically"
    }
}

struct DevelopmentWindow: View {
    @StateObject private var connection = DevelopmentConnection()
    @Binding var mode: Mode
    let composeRequest: Int
    let showLab: () -> Void
    @FocusState private var focus: Bool
    @State private var follow = true
    @State private var anchor: Int?

    var body: some View {
        VStack(spacing: 0) {
            if let session = connection.session {
                HStack {
                    if connection.preview != nil {
                        Text("Fictional · in memory").foregroundStyle(.orange).bold()
                        Button("Disconnect") { connection.disconnect() }
                        Button("Development lab", action: showLab)
                    }
                    if session.snapshot != nil {
                        Label("Saved Pi snapshot · terminal owns the session", systemImage: "clock")
                            .fontWeight(.semibold).fixedSize()
                    }
                    Label(connection.message, systemImage: session.visible ? "lock.fill" : "wifi.slash")
                    Spacer()
                    if let receipt = session.receiptTitle {
                        Text(receipt).fontWeight(.medium)
                            .help("Last message receipt. Tool outcomes are shown separately.")
                    }
                }.font(.callout).padding()
                Divider()
                if session.visible {
                    HSplitView {
                        transcript(session)
                        if mode == .split {
                            activity(session).frame(minWidth: 250, idealWidth: 310, maxWidth: 460)
                        }
                    }
                } else {
                    Spacer()
                    ContentUnavailableView("History hidden", systemImage: "lock", description: Text(connection.message))
                    Spacer()
                }
                #if STEWARD_WINDOW_CHECK
                Text("Fictional connection check · read only").padding()
                #else
                if session.readOnly {
                    Text("Viewing only · project execution disabled on this connection").padding()
                } else {
                    composer(session)
                }
                #endif
            } else {
                Spacer()
                Brand().frame(width: 72, height: 72)
                Text("Steward development").font(.system(size: 29, weight: .semibold, design: .serif)).padding(.top, 22)
                Text(connection.message).foregroundStyle(.secondary).padding(.top, 8)
                Button("Open fictional Development lab", action: showLab)
                    .buttonStyle(.borderedProminent).controlSize(.large).padding(.top, 24)
                Text("Practice with sample messages. No agent or project access.").font(.caption)
                    .foregroundStyle(.secondary).padding(.top, 12)
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Steward").navigationSubtitle("Development")
        .toolbar {
            if connection.session != nil {
                Picker("View", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).frame(width: 245)
            }
        }
        .task { await connection.run() }
        #if !STEWARD_WINDOW_CHECK
        .task {
            if DevelopmentConnection.verifying { await verifyDevelopment() }
        }
        #endif
        #if STEWARD_WINDOW_CHECK
        .task { await checkWindow() }
        #endif
        .onDisappear { connection.suspend(true) }
        .onAppear { connection.suspend(false) }
        .onChange(of: composeRequest) { focus = true }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in connection.suspend(true) }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in connection.suspend(false) }
    }

    // Same signed client, enrolled stream, Keychain and window as normal.
    // This invocation cannot claim a lease, submit, or print any row text.
    @MainActor private func verifyDevelopment() async {
        defer { NSApp.terminate(nil) }
        var first: [DesktopRow]?
        for _ in 0..<200 {
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            guard let session = connection.session, session.visible, !session.behind,
                  NSApp.windows.contains(where: { $0.isVisible }) else { continue }
            guard connection.preview == nil, session.readOnly, session.status == .idle,
                   !session.composing, !session.mayClaim, !session.rows.isEmpty else { return }
            if CommandLine.arguments.contains("--verify-compaction") {
                guard session.verifiedCompactionInterruption, session.outcome == .interrupted,
                      !session.canSend, !session.canRestore, let check = connection.verifyBookmark,
                      (try? check()) == true else { return }
            }
            if let first {
                guard first == session.rows else { return }
                if let snapshot = session.snapshot {
                    print("Snapshot verified: \(first.count) rows, two read-only connections. \(snapshot.base64EncodedString())")
                } else {
                    print("Development verified: \(first.count) rows, two read-only connections.")
                }
                return
            }
            first = session.rows
            connection.disconnect()
            guard session.rows.isEmpty else { return }
        }
    }

    #if STEWARD_WINDOW_CHECK
    // Only the separate diagnostic build has this entry point. Exercise
    // SwiftUI's actual reconnect loop; never log a transcript or send input.
    @MainActor private func checkWindow() async {
        defer { NSApp.terminate(nil) }
        var first: DesktopSession?
        for _ in 0..<80 {
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            guard let session = connection.session, session.visible, !session.behind,
                  NSApp.windows.contains(where: { $0.isVisible }) else { continue }
            guard connection.preview == nil, session.status == .idle, session.draft.isEmpty,
                  !session.mayClaim, !session.composing, session.outcome == nil,
                  session.rows.map(\.kind) == [.owner, .answer, .notice, .owner, .tool, .answer],
                  session.rows.map(\.body) == ["Paper kite rehearsal", "First branch", "Context compacted",
                                               "Check the sail", "read · finished", "Selected leaf"]
            else { print("Window check: unexpected scope or projection."); return }
            if let first {
                guard first === session else { return }
                print("Window check passed: selected path, history withdrawal, automatic read-only reconnect.")
                return
            }
            first = session
            connection.disconnect()
            guard !session.visible, session.rows.isEmpty else { return }
        }
        print("Window check: no verified reconnect before deadline.")
    }
    #endif

    private func transcript(_ session: DesktopSession) -> some View {
        let terminal = mode == .terminal
        let token = connection.generation
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: terminal ? 10 : 22) {
                    ForEach(session.timeline) { row in
                        let receipt = session.activity(for: row)
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(row.kind == .owner ? "You" : row.kind == .answer ? "Steward" :
                                     row.kind == .notice ? "Notice" : receipt == nil ? "Tool history · no receipt" : "Execution")
                                    .font(.headline).foregroundStyle(Color.tide)
                                Spacer()
                                Text("#\(row.seq)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            if row.kind == .owner, let receipt {
                                ExecutionReceiptView(value: receipt, sample: connection.preview != nil)
                            }
                            if row.kind == .tool, let receipt {
                                ExecutionReceiptView(value: receipt, sample: connection.preview != nil)
                            } else if terminal || row.kind == .tool {
                                Text(verbatim: row.body).font(.system(size: 13, design: .monospaced)).textSelection(.enabled)
                            } else {
                                MarkdownBody(blocks: Block.parse(row.body), size: 15, copyCode: { index in
                                    guard token == connection.generation, session.visible,
                                          session.rows.indices.contains(row.seq - 1), session.rows[row.seq - 1] == row else { return nil }
                                    let blocks = Block.parse(row.body)
                                    guard blocks.indices.contains(index), case let .code(_, text) = blocks[index] else { return nil }
                                    return text
                                })
                            }
                        }.id(row.seq)
                    }
                    if !session.progress.isEmpty {
                        Text("Streaming…").font(.caption).foregroundStyle(.secondary)
                        Text(verbatim: session.progress)
                    }
                    Color.clear.frame(height: 1).id(0)
                }.scrollTargetLayout().padding(24).frame(maxWidth: terminal ? .infinity : 860)
            }
            .scrollPosition(id: $anchor, anchor: .top)
            .modifier(ManualScroll { follow = false; if let anchor { connection.pin(anchor, from: token) } })
            .onChange(of: anchor) { if !follow, let anchor { connection.pin(anchor, from: token) } }
            .onAppear {
                if let saved = session.timelineAnchor { follow = false; proxy.scrollTo(saved, anchor: .top) }
                else { proxy.scrollTo(0, anchor: .bottom) }
            }
            .onChange(of: session.rows.count) { if follow { proxy.scrollTo(0, anchor: .bottom) } }
            .onChange(of: session.progress) { if follow { proxy.scrollTo(0, anchor: .bottom) } }
            .overlay(alignment: .bottomTrailing) {
                Button(follow ? "Pause scrolling" : "Jump to latest") {
                    follow.toggle()
                    if follow {
                        connection.pin(0, from: token)
                        proxy.scrollTo(0, anchor: .bottom)
                    } else if let anchor { connection.pin(anchor, from: token) }
                }.buttonStyle(.bordered).padding(10)
            }
        }
    }

    private func activity(_ session: DesktopSession) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                Label("Execution", systemImage: "terminal").bold()
                ForEach(session.timeline.filter { $0.kind != .answer }) { row in
                    if let receipt = session.activity(for: row) {
                        ExecutionReceiptView(value: receipt, sample: connection.preview != nil)
                    } else if row.kind == .tool || row.kind == .notice {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(row.kind == .tool ? "Tool history · no receipt" : "Notice").font(.caption).foregroundStyle(.secondary)
                            Text(verbatim: "#\(row.seq)  \(row.body)").font(.system(size: 12, design: .monospaced))
                        }
                    }
                }
            }.padding().frame(maxWidth: .infinity, alignment: .leading)
        }.background(Color.paper)
    }

    private func composer(_ session: DesktopSession) -> some View {
        let id = connection.generation
        let intent = session.sendIntent
        return VStack {
            TextEditor(text: Binding(get: { session.draft }, set: { connection.edit($0, from: id) }))
                .focused($focus).font(.body).frame(height: 72).scrollContentBackground(.hidden)
                .accessibilityLabel("Development message")
            HStack {
                if connection.limit { Text("Message exceeds 32,000 characters").foregroundStyle(.orange) }
                else if session.hasRejectedDraft && !session.canRestore {
                    Text("Save your new text and clear the composer to restore the rejected draft.")
                } else { Text("Return for a new line").foregroundStyle(.secondary) }
                Spacer()
                if session.canRestore { Button("Restore rejected draft") { connection.recover(from: id) } }
                Button("Send  ⌘↩") { connection.send(intent) }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command)
                    .disabled(intent == nil || connection.sending || connection.limit)
            }.font(.callout)
        }.padding(12).background(.background, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.secondary.opacity(0.3))).padding()
    }
}

// Fixed presentation fields only. No assistant Markdown or raw tool text can
// set a receipt icon, label, color or test count in any of the three modes.
private struct ExecutionReceiptView: View {
    let value: DesktopActivity
    let sample: Bool

    private var style: (icon: String, color: Color) {
        switch value.tone {
        case .neutral: return ("doc.text", .secondary)
        case .pending: return ("clock", .tide)
        case .attention: return ("exclamationmark.triangle", .orange)
        case .success: return ("checkmark.circle", .green)
        case .failure: return ("xmark.circle", .red)
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label((sample ? "Simulated · " : "") + value.title, systemImage: style.icon)
                .font(.callout.weight(.medium)).foregroundStyle(style.color)
            Text(verbatim: value.detail).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

private struct ManualScroll: ViewModifier {
    let pause: () -> Void
    @ViewBuilder func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content.onScrollPhaseChange { _, phase in
                if phase == .interacting { pause() }
            }
        } else { content }
    }
}
