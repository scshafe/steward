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

    private func load() {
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
    }

    func run() async {
        if session == nil { load() }
        guard session != nil else { return }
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

/// Keep one vault owner for the window. A visit to the fictional workspace
/// withdraws the reader without creating a second connection or resetting a
/// preview. Only the development child receives this object.
struct DevelopmentHost<Content: View>: View {
    @StateObject private var connection = DevelopmentConnection()
    @ViewBuilder let content: (DevelopmentConnection) -> Content

    var body: some View {
        ZStack { content(connection) }
            .task { await connection.run() }
    }
}

struct DevelopmentWindow: View {
    @ObservedObject var connection: DevelopmentConnection
    @Binding var mode: Mode
    let searchRequest: Int
    let composeRequest: Int
    let showLab: () -> Void
    @FocusState private var focus: Bool
    @State private var finding = false
    @State private var previewing = false
    @State private var searchVisit: ReadingTranscript.Match?

    private var canFind: Bool {
        guard !previewing, let session = connection.session else { return false }
        return session.visible && !session.behind && session.reading != nil && !DevelopmentConnection.verifying
    }

    private var canVisitSamples: Bool {
        !finding && !previewing && !connection.sending && !connection.limit && !connection.stopped &&
            !DevelopmentConnection.verifying && connection.session?.composing != true
    }

    private func visitSamples() {
        guard canVisitSamples else { return }
        connection.suspend(true)
        showLab()
    }

    var body: some View {
        VStack(spacing: 0) {
            if let session = connection.session {
                HStack {
                    if connection.preview != nil {
                        Text("Fictional · in memory").foregroundStyle(.orange).bold()
                        Button("Disconnect") { connection.disconnect() }
                        Button("Development lab", action: visitSamples).disabled(!canVisitSamples)
                    }
                    if session.snapshot != nil {
                        Label("Saved Pi snapshot · terminal owns the session", systemImage: "clock")
                            .fontWeight(.semibold).fixedSize()
                    }
                    Label(connection.message, systemImage: session.visible ? "lock.fill" : "wifi.slash")
                    if let feed = session.reading, let position = session.timelineAnchor,
                       let index = feed.displayIndex(of: position), feed.displayed.count > index + 1 {
                        Text("\(feed.displayed.count - index - 1) later").monospacedDigit()
                            .foregroundStyle(.secondary).help("Rows below your saved reading position · ⌘J")
                    }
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
                Button("Open fictional Development lab", action: visitSamples)
                    .buttonStyle(.borderedProminent).controlSize(.large).padding(.top, 24)
                    .disabled(!canVisitSamples)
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
                Button { finding = true } label: { Label("Find and navigate", systemImage: "magnifyingglass") }
                    .keyboardShortcut("k").disabled(!canFind).help("Find ⌘F · View and review commands ⌘K")
                #if !STEWARD_WINDOW_CHECK
                if connection.preview == nil && !DevelopmentConnection.verifying {
                    Button(action: visitSamples) {
                        Label("Fictional workspace", systemImage: "testtube.2")
                    }.disabled(!canVisitSamples)
                        .help("Explore fictional projects and personal objectives · pauses this reader only")
                }
                #endif
            }
        }
        .sheet(isPresented: $finding) {
            DevelopmentFinder(connection: connection, reader: connection.reader, mode: $mode) { match in
                searchVisit = match
            }.id(connection.reader)
        }
        .onChange(of: searchRequest) { if canFind { finding = true } }
        .onChange(of: connection.reader) { finding = false; searchVisit = nil }
        .onChange(of: connection.generation) { previewing = false }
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
        .onChange(of: composeRequest) { if !finding { previewing = false; focus = true } }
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
                                  shortcutRevision: [token, access.projection], searchVisit: searchVisit,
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
                Button("Preview") {
                    guard id == connection.generation, !finding, !connection.sending else { return }
                    previewing = true
                }.disabled(session.draft.isEmpty || connection.limit || finding || connection.sending)
                    .help("Preview this draft as Markdown")
                if session.canRestore && !connection.limit {
                    Button("Restore rejected draft") { connection.recover(from: access, generation: id) }
                }
                Button("Send  ⌘↩") { if !finding && !previewing { connection.send(intent) } }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(focus ? KeyboardShortcut(.return, modifiers: .command) : nil)
                    .disabled(finding || previewing || intent == nil || connection.sending || connection.limit)
                    // SwiftUI can retain an earlier shortcut action while the
                    // button stays enabled. Rebind just that button, never the editor.
                    .id(intent)
            }.font(.callout)
        }
        .sheet(isPresented: $previewing, onDismiss: { focus = true }) {
            let text = session.draft
            let blocks = Block.parse(text)
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Draft preview").font(.headline)
                    Spacer()
                    Button("Back to editing") { previewing = false }.keyboardShortcut(.cancelAction)
                }
                Divider()
                ScrollView {
                    MarkdownBody(blocks: blocks, size: 16) { index in
                        guard previewing, connection.generation == id, connection.session === session,
                              session.draft.utf8.elementsEqual(text.utf8), blocks.indices.contains(index),
                              case let .code(_, source) = blocks[index] else { return nil }
                        return source
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }.padding(20).frame(width: 600, height: 420)
                .environment(\.openURL, OpenURLAction { _ in .discarded })
        }
        // Reconnects still accept drafts. A terminal storage fault cannot.
        .disabled(connection.stopped)
        .padding(12).background(.background, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.secondary.opacity(0.3))).padding()
    }
}

/// Local to this projection. Only a temporary reading visit leaves the sheet.
/// No history index, excerpts, queries or new bookmarks are saved.
private struct DevelopmentFinder: View {
    @ObservedObject var connection: DevelopmentConnection
    let reader: UUID
    @Binding var mode: Mode
    let visit: (ReadingTranscript.Match) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: Bool
    @State private var query = ""
    @State private var filter = ReadingTranscript.ActivityFilter.all
    @State private var cursor = 0
    @State private var selection: Int?
    @State private var results: Results?

    private struct Request: Equatable {
        let projection: UUID
        let filter: ReadingTranscript.ActivityFilter
        let phrase: String
        let after: Int
    }
    private struct Results {
        let request: Request
        let matches: [ReadingTranscript.Match]
        let next: Int?
    }

    private var request: Request? {
        guard reader == connection.reader, let session = connection.session, session.visible, !session.behind,
              let feed = session.reading else { return nil }
        return Request(projection: feed.revision, filter: filter,
                       phrase: query.trimmingCharacters(in: .whitespacesAndNewlines), after: cursor)
    }

    var body: some View {
        let key = request
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Development").font(.headline)
                Spacer()
                Picker("Show", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).fixedSize()
            }
            Picker("Review", selection: $filter) {
                ForEach(ReadingTranscript.ActivityFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            TextField(filter == .all ? "Find messages and receipts" : "Filter \(filter.rawValue.lowercased())", text: $query)
                .textFieldStyle(.roundedBorder).focused($focus).autocorrectionDisabled()
                .onKeyPress(.upArrow) { move(-1) }
                .onKeyPress(.downArrow) { move(1) }
                .onSubmit { if let key { open(selection, for: key) } }
            if let key {
                if let results, results.request == key {
                    Text(key.filter == .edits ? "Edit and write receipts · file names and diffs aren’t shared here" :
                            key.filter == .checks ? "Check receipts · a successful runner exit alone doesn’t verify tests" :
                            key.filter == .attention ? "Failed, declined or unresolved activity" :
                            key.phrase.isEmpty ? "Recent activity" : "Matching messages and receipts")
                        .font(.callout).foregroundStyle(.secondary)
                    if results.matches.isEmpty {
                        ContentUnavailableView(key.phrase.isEmpty ? "No activity yet" : "No visible matches",
                                               systemImage: "magnifyingglass")
                    } else {
                        ScrollViewReader { scroll in
                            List(selection: $selection) {
                                ForEach(results.matches) { match in
                                    if let row = resolve(match) {
                                        Button { open(match.id, for: key) } label: {
                                            resultLabel(row)
                                        }.buttonStyle(.plain).tag(match.id)
                                    }
                                }
                            }.onKeyPress(.return) { open(selection, for: key); return .handled }
                                .onChange(of: selection) { if let selection { scroll.scrollTo(selection) } }
                        }
                    }
                } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            } else { ContentUnavailableView("History unavailable", systemImage: "lock") }
            HStack {
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if cursor > 0 { Button("First results") { cursor = 0 } }
                if let results, results.request == key, let next = results.next {
                    Button("More results") { if results.request == request { cursor = next } }
                }
            }
        }
        .frame(width: 530, height: 428).padding(20)
        .onAppear { focus = true }
        .onChange(of: query) { cursor = 0 }
        .onChange(of: filter) { cursor = 0; focus = true }
        .onChange(of: key?.projection) { cursor = 0 }
        .task(id: key) {
            selection = nil
            results = nil
            guard let key else { return }
            await search(key)
        }
    }

    private func resultLabel(_ row: ReadingTranscript.Row) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text("#\(row.id)").monospacedDigit().foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                if let status = row.status {
                    Text(verbatim: status.title).fontWeight(.medium)
                    if row.entry.role == .tool {
                        Text(verbatim: status.detail).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                if row.entry.role != .tool || row.entry.evidence == nil {
                    Text(verbatim: String(row.entry.source.prefix(160))).lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            if let receipt = row.result { Text("Receipt #\(receipt.id)").font(.caption).foregroundStyle(.secondary) }
        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }

    private func move(_ delta: Int) -> KeyPress.Result {
        guard let results, results.request == request, !results.matches.isEmpty else { return .ignored }
        let index = results.matches.firstIndex { $0.id == selection } ?? (delta > 0 ? -1 : results.matches.count)
        selection = results.matches[min(results.matches.count - 1, max(0, index + delta))].id
        return .handled
    }

    private func resolve(_ match: ReadingTranscript.Match) -> ReadingTranscript.Row? {
        guard reader == connection.reader, let session = connection.session, !session.behind,
              let feed = session.reading else { return nil }
        let access = session.readingAccess
        return match.resolve(in: feed) { session.source(for: $0, from: access) }
    }

    private func open(_ position: Int?, for key: Request) {
        guard request == key, let results, results.request == key,
              let match = results.matches.first(where: { position == nil || $0.id == position }),
              resolve(match) != nil else { return }
        visit(match)
        dismiss()
    }

    @MainActor private func search(_ key: Request) async {
        if !key.phrase.isEmpty {
            do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
        }
        guard !Task.isCancelled, request == key, let session = connection.session else { return }
        var matches: [ReadingTranscript.Match] = []
        var next: Int? = key.after
        while let offset = next, matches.count < 20 {
            guard !Task.isCancelled, request == key, let feed = session.reading else { return }
            if key.filter == .all && !key.phrase.isEmpty {
                let page = session.findVisible(key.phrase, after: offset, limit: 20 - matches.count)
                matches += page.positions.compactMap { feed.match(at: $0) }
                next = page.next
            } else {
                let page = feed.reviewPage(key.filter, phrase: key.phrase, after: offset, limit: 20 - matches.count)
                matches += page.matches
                next = page.next
            }
            if next != nil { await Task.yield() }
        }
        guard !Task.isCancelled, request == key else { return }
        results = Results(request: key, matches: matches, next: next)
    }
}
