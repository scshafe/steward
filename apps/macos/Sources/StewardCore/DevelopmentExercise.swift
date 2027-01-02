import Foundation

/// A patch is evidence supplied separately from conversation prose. Both
/// sides are inert text; there is deliberately no file or shell operation.
public struct ReviewedChange: Codable, Equatable {
    public let path, before, after: String
    public init?(path: String, before: String, after: String) {
        guard !path.isEmpty, path.utf8.count <= 240,
              path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ part in
                  !part.isEmpty && part != "." && part != ".." && part.allSatisfy { $0.isLetter || $0.isNumber || "._-".contains($0) }
              }), before.utf8.count <= 16_384, after.utf8.count <= 16_384,
              !before.utf8.elementsEqual(after.utf8) else { return nil }
        self.path = path; self.before = before; self.after = after
    }
    private enum CodingKeys: String, CodingKey { case path, before, after }
    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        guard let patch = try ReviewedChange(path: fields.decode(String.self, forKey: .path),
            before: fields.decode(String.self, forKey: .before), after: fields.decode(String.self, forKey: .after)) else {
            throw DecodingError.dataCorruptedError(forKey: .path, in: fields, debugDescription: "Invalid reviewed change")
        }
        self = patch
    }
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.path.utf8.elementsEqual(rhs.path.utf8) && lhs.before.utf8.elementsEqual(rhs.before.utf8) &&
            lhs.after.utf8.elementsEqual(rhs.after.utf8)
    }
    public var diff: String {
        let removed = before.components(separatedBy: "\n").map { "− " + $0 }
        let added = after.components(separatedBy: "\n").map { "+ " + $0 }
        return (removed + added).joined(separator: "\n")
    }
}

public struct DevelopmentRecord: Identifiable {
    public enum Stage: String {
        case proposed, reserved, attempted, completed, declined, unresolved, failed, unverified, recorded
        case unchanged = "no change"
    }
    public let id: Int
    public let stage: Stage
    public let title, detail: String
    public let result: Int?

    public init(_ row: ReadingTranscript.Row) {
        id = row.id
        if row.entry.provisional || row.result?.provisional == true {
            result = nil; title = "Provisional"; detail = "Awaiting final evidence"; stage = .unverified; return
        }
        result = row.result?.id
        title = row.status?.title ?? (row.entry.role == .proposal ? "Suggestion" : "No receipt")
        detail = row.status?.detail ?? "No verified execution outcome"
        if row.entry.role == .proposal { stage = .proposed; return }
        if case let .result(_, _, outcome, _)? = row.result?.evidence {
            switch outcome {
            case .refused: stage = .declined
            case .unchanged: stage = .unchanged
            case .testsFailed, .syntaxFailed: stage = .failed
            case .runnerSucceeded, .recorded: stage = .recorded
            case .changed, .testsPassed, .syntaxPassed: stage = .completed
            }
        } else if case let .reserved(_, waiting)? = row.entry.evidence, row.entry.role == .tool {
            stage = waiting == .unresolved ? .unresolved : .reserved
        } else if case let .turn(turn)? = row.entry.evidence, row.entry.role == .owner {
            // A finished conversation alone cannot establish a tool result.
            switch turn {
            case .unresolved, .interrupted: stage = .unresolved
            case .running: stage = .attempted
            default: stage = .recorded
            }
        } else { stage = .unverified }
    }
}

extension DesktopSession {
    /// Return coordinates only. Callers must bind hits to their connection
    /// generation and resolve live rows again before acting on any result.
    public func findVisible(_ text: String, after: Int = 0, limit: Int = 96) -> (positions: [Int], next: Int?) {
        let phrase = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard visible, let feed = reading, let last = feed.lastPosition, after >= 0, after < last,
              !phrase.isEmpty, limit > 0 else { return ([], nil) }
        let access = readingAccess
        var cursor = after, positions: [Int] = []
        // The cursor counts event coordinates, including holes. Only the
        // disclosed projection knows which coordinates can be searched.
        while cursor < last && cursor - after < 96 && positions.count < limit {
            cursor += 1
            guard let row = feed.row(at: cursor) else { continue }
            let direct = row.entry.source.localizedCaseInsensitiveContains(phrase) ||
                row.status?.title.localizedCaseInsensitiveContains(phrase) == true ||
                row.status?.detail.localizedCaseInsensitiveContains(phrase) == true
            // A folded result contributes its coordinate only when the
            // reservation didn't already match, even on an earlier page.
            let hit = cursor == row.id ? direct :
                !direct && row.result?.source.localizedCaseInsensitiveContains(phrase) == true
            if hit, row.isCurrent(using: { source(for: $0, from: access) }) { positions.append(row.id) }
        }
        return (positions, cursor < last ? cursor : nil)
    }
}

/// Offline client-version drill. No enrollment or durable secrets. The only
/// authority to persist is the current generation; old saves fail closed.
public final class DevelopmentHandoff {
    public struct Client {
        public let build: Int, wire: Int, checkpoint: Int
        public init(build: Int, wire: Int = 1, checkpoint: Int = 1) {
            self.build = build; self.wire = wire; self.checkpoint = checkpoint
        }
    }
    public enum Failure: Error { case incompatible, stale, missing }
    private let host = DesktopSession.Preview(simulatedReceipts: true)
    private var checkpoint: Data?
    private var generation = UUID()
    private var current: DesktopSession?
    public private(set) var build: Int?
    public private(set) var submissions = 0
    public init() {}

    @discardableResult public func open(_ candidate: Client) throws -> DesktopSession {
        guard candidate.build > 0, candidate.wire == 1, candidate.checkpoint == 1 else { throw Failure.incompatible }
        // An older compatible client reads the newest bookmark, not an old backup.
        let prior = generation, saved = checkpoint, next = UUID()
        generation = next
        do {
            let session = try DesktopSession(stream: host.stream, checkpoint: checkpoint) { [weak self] bytes in
                guard let self, generation == next else { throw Failure.stale }
                checkpoint = bytes
            }
            current?.disconnect(); host.disconnect()
            current = session; build = candidate.build
            return session
        } catch { generation = prior; checkpoint = saved; throw error }
    }

    public func close() {
        generation = UUID(); current?.disconnect(); current = nil; build = nil; host.disconnect()
    }

    public func exchange(_ action: DesktopSession.Action, dropReply: Bool = false) throws {
        guard let current else { throw Failure.missing }
        let query = try current.begin(action)
        if action == .submit { submissions += 1 }
        do {
            let result = try host.exchange(query)
            if dropReply { current.disconnect(); host.disconnect() }
            else { try current.receive(result) }
        } catch {
            // The saved unknown admission remains authoritative until a read.
            current.disconnect(); host.disconnect(); throw error
        }
    }

    // Preview advances on reads. An independent read-only clock drives it
    // while the composing client is absent, never by repeating a submission.
    public func advanceWhileClosed() throws {
        guard current == nil else { throw Failure.stale }
        let observer = try DesktopSession(stream: host.stream, checkpoint: nil, readOnly: true) { _ in }
        defer { observer.disconnect(); host.disconnect() }
        for _ in 0..<20 { try observer.receive(host.exchange(observer.begin(.read))) }
    }
}

// User-visible, memory-only rehearsal of a development session. The host
// outlives a replaced reader, NOT the app. No shell or SDK is reachable.
public struct DevelopmentExercise {
    public enum Action {
        case dropNextAck, rejectNext, interrupt, reconnect, reloadReader, toggleHistory, tick
        case recover(UUID)
    }

    private final class Checkpoint {
        // Copies of a value can still share these references. Serialize the
        // check, host action, checkpoint write and turn rotation as one unit.
        let lock = NSRecursiveLock()
        var bytes: Data?
        private(set) var owner: UUID?
        var turn = UUID()

        // Serialized compare-and-replace. Only initialization may present nil.
        func open(_ stream: SessionStream, replacing expected: UUID?, with lease: UUID) throws -> SessionReplica {
            guard owner == expected else { throw ReplicaError.staleCallback }
            let replica = try SessionReplica(stream: stream, restoring: bytes) { [self] data in
                guard owner == lease else { throw ReplicaError.checkpoint }
                bytes = data
            }
            owner = lease
            return replica
        }
    }
    private let checkpoint: Checkpoint
    private var lease: UUID
    private var turn: UUID
    private var disclosure = UUID()
    private var composition = UUID()
    private let host: FictionalHost
    private let writer: FictionalHost.Writer
    private var client: SessionReplica
    private var pendingPage: ReadRequest?
    private var run: Admission?
    private var step = 0
    private var tool = 0
    private var answer = 0
    private var offlineTicks = 0
    private(set) var view: SessionReplica.Presentation
    public private(set) var dropNextAck = false
    public private(set) var rejectNext = false
    public private(set) var stopped = false

    var isCurrent: Bool {
        checkpoint.lock.lock(); defer { checkpoint.lock.unlock() }
        return checkpoint.owner == lease && checkpoint.turn == turn
    }
    func matches(_ other: Self) -> Bool { checkpoint === other.checkpoint && turn == other.turn && lease == other.lease && isCurrent }
    func sameComposition(as other: Self) -> Bool {
        checkpoint === other.checkpoint && composition == other.composition && origin == other.origin && isCurrent
    }
    private var origin: Event.Origin { Event.Origin(stream: host.stream, reader: lease, disclosure: disclosure) }
    public var needsTick: Bool { isCurrent && !stopped && (run != nil || offlineTicks > 0 || pendingPage != nil) }
    public var offline: Bool { view.connection == .offline }
    public var hidden: Bool { !isCurrent || !view.historyVisible }
    public var status: String {
        if stopped { return "Attention required · rehearsal paused" }
        switch view.connection {
        case .offline: return "Offline · returning in \(offlineTicks)"
        case .reconnecting: return "Reconnecting…"
        case .connected:
            if hidden { return "Connected · history hidden" }
            return view.behind ? "Connected · catching up" : "Connected · simulated"
        }
    }
    public var receipt: String {
        guard let last = view.receipts.last else { return "No submissions" }
        switch last.status {
        case .unknown: return "Uncertain · do not resend"
        case .rejected: return "Rejected · not started"
        case .accepted: return "Accepted · running"
        case .settled: return "Completed · sample"
        }
    }
    public var cursor: Int {
        checkpoint.lock.lock(); defer { checkpoint.lock.unlock() }
        return client.cursor
    }
    public var provisional: Set<Int> { view.provisional }
    public var confirmedRuns: Int { view.receipts.filter { $0.status == .accepted || $0.status == .settled }.count }
    public var recoverable: UUID? { view.recoverable.first }

    func visibleSource(for event: Event, offset: Int? = nil) -> String? {
        guard !stopped, !hidden, event.access?.origin == origin,
              let index = offset ?? view.events.firstIndex(where: { $0.id == event.id }),
              view.events.indices.contains(index) else { return nil }
        let current = view.events[index]
        guard current == event, current.source.utf8.elementsEqual(event.source.utf8) else { return nil }
        return current.source
    }
    public var historyWithheld: Bool {
        checkpoint.lock.lock(); defer { checkpoint.lock.unlock() }
        return host.grant == .withheld
    }

    init() throws {
        let checkpoint = Checkpoint()
        let host = FictionalHost()
        let writer = try host.claim()
        host.grant = .allowOffline // invented content only; never an implicit live grant
        host.publish(.insert(.tool, time: "08:59", text: "Sample branch: kite/fix\nNo checkout or live agent", title: "Opened fictional workspace"))
        host.publish(.insert(.answer, time: "08:59", text: """
        # Development rehearsal
        Try **Drop next acknowledgement**, then send an invented instruction. Type a second draft while disconnected. The simulated check continues and catches up on reconnect.

        Input is literal. No model, command, file or network access. Quitting clears this lab.
        """))
        let lease = UUID()
        let client = try checkpoint.open(host.stream, replacing: nil, with: lease)
        self.lease = lease
        self.turn = checkpoint.turn
        self.host = host
        self.writer = writer
        self.checkpoint = checkpoint
        self.client = client
        view = client.presentation(in: "desk")
        try readNow()
        refresh()
    }

    mutating func edit(_ text: String, newComposition: Bool = false) {
        checkpoint.lock.lock(); defer { checkpoint.lock.unlock() }
        guard isCurrent, !stopped, !text.utf8.elementsEqual(view.draft.text.utf8) else { return }
        if newComposition { composition = UUID() }
        do { try client.edit(text, replacing: view.draft.version) } catch { stopped = true }
        refresh()
    }

    mutating func pin(_ id: Int) {
        checkpoint.lock.lock(); defer { checkpoint.lock.unlock() }
        guard !stopped, !hidden, id != view.anchor else { return }
        do { try client.pin(id, in: "desk") } catch ReplicaError.staleCallback { return } catch { stopped = true }
        // A scroll changes neither the reader grant nor the composition.
        view = client.presentation(in: "desk", origin: origin)
    }

    mutating func submit() {
        checkpoint.lock.lock(); defer { checkpoint.lock.unlock() }
        guard isCurrent, !stopped, view.canSubmit else { return }
        do {
            let submission = try client.handOff(version: view.draft.version)
            composition = UUID()
            host.maySubmit = !rejectNext
            rejectNext = false
            do {
                try host.accept(submission, from: writer)
                run = submission.admission
                step = 0
            } catch ReplicaError.blocked {
                // Only a correlated status read can distinguish denial from loss.
            }
            host.maySubmit = true
            if dropNextAck {
                dropNextAck = false
                interrupt()
            } else {
                try readNow()
                if run != nil { try client.pin(submission.admission.head + 1, in: "desk") }
            }
        } catch { stopped = true }
        refresh()
    }

    mutating func apply(_ action: Action) {
        checkpoint.lock.lock(); defer { checkpoint.lock.unlock() }
        guard isCurrent, !stopped else { return }
        do {
            switch action {
            case .dropNextAck: dropNextAck.toggle()
            case .rejectNext: rejectNext.toggle()
            case .recover(let id):
                guard view.draft.text.isEmpty, view.recoverable.contains(id) else { return }
                try client.restoreRejected(id, replacing: view.draft.version)
                composition = UUID()
            case .interrupt: interrupt()
            case .reconnect:
                guard offline else { return }
                offlineTicks = 0
                pendingPage = try client.requestRead()
            case .reloadReader:
                guard checkpoint.bytes != nil else { throw ReplicaError.checkpoint }
                let next = UUID()
                let replacement = try checkpoint.open(host.stream, replacing: lease, with: next)
                client.expireHistoryAccess()
                client.disconnect()
                lease = next
                client = replacement
                pendingPage = offlineTicks == 0 ? try client.requestRead() : nil
            case .toggleHistory:
                disclosure = UUID()
                host.grant = historyWithheld ? .allowOffline : .withheld
                client.expireHistoryAccess()
                pendingPage = offlineTicks == 0 ? try client.requestRead() : nil
            case .tick:
                // Only the fictional host advances work. Restoring the client,
                // changing modes and receiving pages do not call accept().
                if let run { try advance(run) }
                if offlineTicks > 0 {
                    offlineTicks -= 1
                    if offlineTicks == 0 { pendingPage = try client.requestRead() }
                } else if let request = pendingPage {
                    pendingPage = try client.receive(host.read(request, limit: 3))
                } else {
                    try readNow()
                }
            }
        } catch { stopped = true }
        refresh()
    }

    private mutating func interrupt() {
        disclosure = UUID()
        client.disconnect()
        pendingPage = nil
        offlineTicks = 8
    }

    private mutating func readNow() throws {
        if let request = try client.requestRead() { pendingPage = try client.receive(host.read(request)) }
    }

    private mutating func refresh() {
        turn = UUID()
        checkpoint.turn = turn
        let wasVisible = view.historyVisible
        view = client.presentation(in: "desk", origin: origin)
        if wasVisible && !view.historyVisible { disclosure = UUID() }
    }

    private mutating func advance(_ entry: Admission) throws {
        let final = "**Sample complete.** The fictional check passed. No project files changed."
        switch step {
        case 0:
            tool = try host.emit(.insert(.tool, time: "09:01", text: "Checking sample…", title: "Fixture tests", partial: true), for: entry, from: writer)
        case 1: try host.emit(.replaceTool(tool, "Sample checks · 1 of 2"), for: entry, from: writer)
        case 2: try host.emit(.finish(tool, "2 sample checks passed"), for: entry, from: writer)
        case 3: answer = try host.emit(.insert(.answer, time: "09:02", text: "Sample", partial: true), for: entry, from: writer)
        case 4: try host.emit(.appendAnswer(answer, " complete. The fictional check passed."), for: entry, from: writer)
        default:
            try host.emit(.finish(answer, final), for: entry, from: writer)
            try host.finish(entry, from: writer)
            run = nil
        }
        step += 1
    }
}
