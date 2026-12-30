import Foundation

// In-memory device simulator. No access to a shell, Pi, network or real files.
// Only accept() increments the possible-effect counter. Reconnect reads only.
final class FictionalHost {
    struct Writer: Equatable {
        let id = UUID()
        let epoch: Int
    }
    let stream = SessionStream(domain: UUID(), session: "paper-kites", branch: UUID(), incarnation: UUID())
    private(set) var changes: [Change] = []
    private(set) var calls = 0
    private(set) var epoch = 1
    private(set) var claims = 0
    private var active: Writer?
    private var unfenced: Writer?
    private var running: Admission?
    private var receipts: [UUID: Receipt] = [:]
    private var refused: [UUID: String] = [:]
    private var latestErasure = 0
    var grant = HistoryGrant.currentConnection
    var maySubmit = true

    // Injection point for invented history only. Run updates use emit instead.
    @discardableResult func publish(_ body: Change.Body) -> Int {
        let seq = changes.count + 1
        changes.append(Change(sequence: seq, identity: UUID(), body: body))
        if case .erase = body { latestErasure = seq }
        return seq
    }

    func read(_ request: ReadRequest, limit: Int = 4) throws -> ReplayPage {
        guard request.stream == stream else { throw ReplicaError.wrongStream }
        let receipt = request.lookup.flatMap { receipts[$0.id] }
        if let receipt, receipt.admission != request.lookup { throw ReplicaError.invalidHistory }
        let recovery = grant == .withheld ? nil : receipt.flatMap { refused[$0.admission.id] }
        let history = grant == .withheld ? [] : Array(changes.dropFirst(request.after).prefix(limit))
        return ReplayPage(requestID: request.id, stream: stream, epoch: epoch, head: changes.count,
                          changes: history, receipt: receipt, grant: grant, writerReady: active != nil,
                          maySubmit: maySubmit, busy: running != nil, latestErasure: latestErasure,
                          rejectedText: recovery)
    }

    func claim() throws -> Writer {
        guard active == nil, unfenced == nil, running == nil else { throw ReplicaError.blocked }
        let writer = Writer(epoch: epoch)
        active = writer
        claims += 1
        return writer
    }

    func accept(_ message: Submission, from writer: Writer) throws {
        let entry = message.admission
        guard active == writer, entry.stream == stream, receipts[entry.id] == nil,
              Submission.permits(message.text) else { throw ReplicaError.blocked }
        // Only the current controller can make a final, pre-execution denial.
        // A stale writer, transport error or absent record cannot release a hold.
        guard maySubmit, grant != .withheld, entry.epoch == epoch,
              entry.head == changes.count, running == nil else {
            receipts[entry.id] = Receipt(admission: entry, status: .rejected)
            refused[entry.id] = message.text
            throw ReplicaError.blocked
        }
        running = entry
        receipts[entry.id] = Receipt(admission: entry, status: .accepted)
        publish(.insert(.owner, time: "09:00", text: message.text))
        calls += 1
    }

    @discardableResult func emit(_ body: Change.Body, for entry: Admission, from writer: Writer) throws -> Int {
        guard active == writer, running == entry else { throw ReplicaError.blocked }
        return publish(body)
    }

    func finish(_ entry: Admission, from writer: Writer) throws {
        guard active == writer, running == entry else { throw ReplicaError.blocked }
        settle(entry)
    }

    // Losing a controller is not proof that a previous writer is fenced.
    func expireAuthority() {
        if let active { unfenced = active }
        active = nil
        epoch += 1
    }

    func restart() { expireAuthority() }

    func proveFence(_ old: Writer) throws {
        guard unfenced == old else { throw ReplicaError.blocked }
        unfenced = nil
    }

    // Explicit test interventions only, never a UI action or status lookup.
    func proveOrphanCompleted(_ entry: Admission) throws {
        guard active == nil, unfenced == nil, running == entry else { throw ReplicaError.blocked }
        settle(entry)
    }

    private func settle(_ entry: Admission) {
        receipts[entry.id] = Receipt(admission: entry, status: .settled)
        running = nil
    }
}
