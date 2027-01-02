import Foundation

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
