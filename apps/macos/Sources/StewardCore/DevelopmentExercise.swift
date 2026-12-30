import Foundation

// User-visible, memory-only rehearsal of a development session. The host
// outlives a replaced reader, NOT the app. No shell or SDK is reachable.
public struct DevelopmentExercise {
    public enum Action {
        case dropNextAck, rejectNext, interrupt, reconnect, reloadReader, toggleHistory, tick
        case recover(UUID)
    }

    private final class Checkpoint {
        var bytes: Data?
        private var owner = UUID()

        func open(_ stream: SessionStream) throws -> SessionReplica {
            let lease = UUID()
            let replica = try SessionReplica(stream: stream, restoring: bytes) { [self] data in
                guard owner == lease else { throw ReplicaError.checkpoint }
                bytes = data
            }
            owner = lease
            return replica
        }
    }
    private let checkpoint: Checkpoint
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

    public var needsTick: Bool { !stopped && (run != nil || offlineTicks > 0 || pendingPage != nil) }
    public var offline: Bool { view.connection == .offline }
    public var hidden: Bool { !view.historyVisible }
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
    public var cursor: Int { client.cursor }
    public var provisional: Set<Int> { view.provisional }
    public var confirmedRuns: Int { view.receipts.filter { $0.status == .accepted || $0.status == .settled }.count }
    public var recoverable: UUID? { view.recoverable.first }

    func visibleSource(for event: Event) -> String? {
        guard !stopped, !hidden, let current = client.presentation(in: "desk").events.first(where: { $0.id == event.id }),
              current == event, current.source.utf8.elementsEqual(event.source.utf8) else { return nil }
        return current.source
    }
    public var historyWithheld: Bool { host.grant == .withheld }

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
        let client = try checkpoint.open(host.stream)
        self.host = host
        self.writer = writer
        self.checkpoint = checkpoint
        self.client = client
        view = client.presentation(in: "desk")
        try readNow()
        view = client.presentation(in: "desk")
    }

    mutating func edit(_ text: String) {
        guard !stopped, !text.utf8.elementsEqual(view.draft.text.utf8) else { return }
        do { try client.edit(text, replacing: view.draft.version) } catch { stopped = true }
        refresh()
    }

    mutating func pin(_ id: Int) {
        guard !stopped, !hidden, id != view.anchor else { return }
        do { try client.pin(id, in: "desk") } catch ReplicaError.staleCallback { return } catch { stopped = true }
        refresh()
    }

    mutating func submit() {
        guard !stopped, view.canSubmit else { return }
        do {
            let submission = try client.handOff(version: view.draft.version)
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
        guard !stopped else { return }
        do {
            switch action {
            case .dropNextAck: dropNextAck.toggle()
            case .rejectNext: rejectNext.toggle()
            case .recover(let id):
                guard view.draft.text.isEmpty, view.recoverable.contains(id) else { return }
                try client.restoreRejected(id, replacing: view.draft.version)
            case .interrupt: interrupt()
            case .reconnect:
                guard offline else { return }
                offlineTicks = 0
                pendingPage = try client.requestRead()
            case .reloadReader:
                guard checkpoint.bytes != nil else { throw ReplicaError.checkpoint }
                client.expireHistoryAccess()
                client.disconnect()
                client = try checkpoint.open(host.stream)
                pendingPage = offlineTicks == 0 ? try client.requestRead() : nil
            case .toggleHistory:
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
        client.disconnect()
        pendingPage = nil
        offlineTicks = 8
    }

    private mutating func readNow() throws {
        if let request = try client.requestRead() { pendingPage = try client.receive(host.read(request)) }
    }

    private mutating func refresh() { view = client.presentation(in: "desk") }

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
