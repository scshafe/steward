import SwiftUI
import AppKit
import StewardCore

enum DevelopmentLaunch {
    // An explicitly offline launch of a connected bundle also uses sample
    // preferences. Only a reviewed connected bundle can take the other path.
    static let preview = ProcessInfo.processInfo.arguments.contains("--offline-preview") ||
        Bundle.main.object(forInfoDictionaryKey: "StewardPreviewOnly") as? Bool != false

    // An offline launch can share the connected app's bundle identifier.
    // Keep its reader preferences separate even when bypassing the sample lab.
    static let previewReading = UserDefaults(
        suiteName: (Bundle.main.bundleIdentifier ?? "Steward") + ".PreviewReading")
}

extension View {
    @ViewBuilder func developmentReadingPreferences(preview: Bool) -> some View {
        if !preview {
            self
        } else if let store = DevelopmentLaunch.previewReading {
            defaultAppStorage(store)
        } else {
            ContentUnavailableView("Preview preferences unavailable", systemImage: "slider.horizontal.3")
        }
    }
}

@MainActor
final class DevelopmentConnection: ObservableObject {
    @Published private(set) var session: DesktopSession?
    @Published private(set) var message = "Checking this Mac…"
    @Published private(set) var generation = UUID()
    // A send rotates the composer generation, but doesn't replace the reader.
    private(set) var reader = UUID()
    @Published private var gesture: UUID?
    var sending: Bool { gesture != nil }
    @Published private(set) var limit = false
    private var link: DesktopLink?
    private(set) var preview: DesktopSession.Preview?
    private var visibilityTimer: Task<Void, Never>?
    private var flight: UUID?
    @Published private(set) var stopped = false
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
            if DevelopmentLaunch.preview {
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
        reader = UUID()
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
        guard generation == token, !Self.verifying, let session, session.visible,
              (session.anchor ?? 0) != id else { return }
        objectWillChange.send()
        do { try session.pin(id) } catch { fault() }
    }
    func editAsDraft(_ entry: ReadingTranscript.Entry, from access: DesktopSession.ReadingAccess,
                     generation token: UUID) -> Bool {
        guard generation == token, active, !stopped, !sending, !limit, let session else { return false }
        do {
            guard try session.editAsDraft(entry, from: access) else { return false }
            generation = UUID()
            return true
        } catch { fault(); return false }
    }
    func recover(from access: DesktopSession.ReadingAccess, generation id: UUID) {
        guard generation == id, active, !stopped, !sending, !limit, let session else { return }
        do {
            if try session.recover(from: access) { generation = UUID() }
        } catch { fault() }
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
                transcript(session)
                    .developmentReadingPreferences(preview: connection.preview != nil)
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
                    .help("Chat ⌘1   Terminal ⌘2   Split ⌘3")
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
        let token = connection.generation
        let access = session.readingAccess
        let resolve: (ReadingTranscript.Entry) -> String? = { entry in
            guard token == connection.generation, session === connection.session else { return nil }
            return session.source(for: entry, from: access)
        }
        let follow = Binding(get: { session.anchor == nil }, set: { latest in
            guard token == connection.generation, session === connection.session, session.isCurrent(access) else { return }
            if latest { connection.pin(0, from: token) }
            else if session.anchor == nil, let last = session.reading?.displayed.last {
                connection.pin(last.id, from: token)
            }
        })
        let edit: (ReadingTranscript.Entry, Bool) -> Void = { entry, _ in
            if connection.editAsDraft(entry, from: access, generation: token) { focus = true }
        }
        return TranscriptSurface(identity: connection.reader, transcript: session.reading,
                                 mode: mode, anchor: session.timelineAnchor ?? session.anchor,
                                 sample: connection.preview != nil, progress: session.progress, followLatest: follow,
                                 shortcutRevision: [token, access.projection],
                                 resolve: resolve, pin: { entry in
            if resolve(entry) != nil { connection.pin(entry.id, from: token) }
        }, edit: access.canEdit && !connection.sending && !connection.limit ? edit : nil,
           attachment: { _, _ in EmptyView() }, composer: {
            #if STEWARD_WINDOW_CHECK
            Text("Fictional connection check · read only").padding()
            #else
            if session.readOnly {
                Text("Viewing only · project execution disabled on this connection").padding()
            } else {
                composer(session)
            }
            #endif
        })
    }

    private func composer(_ session: DesktopSession) -> some View {
        let id = connection.generation
        let intent = session.sendIntent
        let access = session.readingAccess
        return VStack {
            TextEditor(text: Binding(get: { session.draft }, set: { connection.edit($0, from: id) }))
                .focused($focus).font(.system(size: 16)).frame(height: 72).scrollContentBackground(.hidden)
                .accessibilityLabel("Development message")
                .accessibilityHint("Return for a new line. Command Return to send.")
            HStack {
                if connection.limit { Text("Message exceeds 32,000 characters").foregroundStyle(.orange) }
                else if session.hasRejectedDraft && session.draft.isEmpty && session.behind {
                    Text("Catching up before restoring the rejected draft.")
                } else if session.hasRejectedDraft && !session.canRestore {
                    Text("Save your new text and clear the composer to restore the rejected draft.")
                } else { Text("Return for a new line").foregroundStyle(.secondary) }
                Spacer()
                if session.canRestore && !connection.limit {
                    Button("Restore rejected draft") { connection.recover(from: access, generation: id) }
                }
                Button("Send  ⌘↩") { connection.send(intent) }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command)
                    .disabled(intent == nil || connection.sending || connection.limit)
                    // SwiftUI can retain an earlier shortcut action while the
                    // button stays enabled. Rebind just that button, never the editor.
                    .id(intent)
            }.font(.callout)
        }
        // Reconnects still accept drafts. A terminal storage fault cannot.
        .disabled(connection.stopped)
        .padding(12).background(.background, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.secondary.opacity(0.3))).padding()
    }
}
