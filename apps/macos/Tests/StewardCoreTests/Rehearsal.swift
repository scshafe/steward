import Foundation
import XCTest
@testable import StewardCore

// Fiction only. One test-owned JSON checkpoint in a private temporary
// directory. Deliberately not a cache implementation for an installed app.
final class ScratchCheckpoint {
    enum Failure { case beforeReplace, afterReplace }
    private let directory: URL
    private let file: URL
    private var generation = 0
    var fail: Failure?

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        file = directory.appendingPathComponent("fictional.checkpoint")
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    func bytes() throws -> Data { try Data(contentsOf: file) }

    func open(_ stream: SessionStream, fresh: Bool = false) throws -> SessionReplica {
        guard !fresh || generation == 0 else { throw ReplicaError.checkpoint }
        let data: Data?
        if fresh { data = nil } else { data = try bytes() }
        let next = generation + 1
        let client = try SessionReplica(stream: stream, restoring: data) { [self] payload in
            guard generation == next, fail != .beforeReplace else { throw ReplicaError.checkpoint }
            try payload.write(to: file, options: .atomic)
            if fail == .afterReplace { throw ReplicaError.checkpoint }
        }
        generation = next // a replaced instance cannot publish a stale callback
        return client
    }
}

// A simulated host, never a Pi process. This is the only object which can
// increment the possible-effect counter. A read cannot claim a controller.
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
    var grant = HistoryGrant.currentConnection

    @discardableResult func publish(_ body: Change.Body) -> Int {
        let seq = changes.count + 1
        changes.append(Change(sequence: seq, identity: UUID(), body: body))
        return seq
    }

    func read(_ request: ReadRequest, limit: Int = 4) throws -> ReplayPage {
        guard request.stream == stream else { throw ReplicaError.wrongStream }
        let receipt = request.lookup.flatMap { receipts[$0.id] }
        let history = grant == .withheld ? [] : Array(changes.dropFirst(request.after).prefix(limit))
        return ReplayPage(requestID: request.id, stream: stream, epoch: epoch, head: changes.count,
                          changes: history, receipt: receipt, grant: grant, writerReady: active != nil)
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
        guard active == writer, entry.epoch == epoch, entry.stream == stream,
              entry.head == changes.count, running == nil, receipts[entry.id] == nil else {
            throw ReplicaError.blocked
        }
        running = entry
        receipts[entry.id] = Receipt(admission: entry, status: .accepted)
        publish(.insert(.owner, time: "09:00", text: message.text))
        calls += 1
    }

    func finish(_ entry: Admission, from writer: Writer) throws {
        guard active == writer, running == entry else { throw ReplicaError.blocked }
        settle(entry)
    }

    // Lose the controller, not the evidence. Time passing, a host reboot
    // and the last reader disappearing all fail to prove a previous fence.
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

    // An explicit test intervention modelling independent final evidence.
    // Not a reconciliation control exposed to any client.
    func proveOrphanCompleted(_ entry: Admission) throws {
        guard active == nil, unfenced == nil, running == entry else { throw ReplicaError.blocked }
        settle(entry)
    }

    private func settle(_ entry: Admission) {
        receipts[entry.id] = Receipt(admission: entry, status: .settled)
        running = nil
    }
}

// A deterministic delivery pump. Only takes the read interface; recoveries
// cannot call accept(), finish(), claim() or the evidence controls.
@discardableResult
func catchUp(_ client: SessionReplica, read: (ReadRequest) throws -> ReplayPage) throws -> [Int] {
    var positions: [Int] = []
    var request = try client.requestRead()
    while let current = request {
        positions.append(current.after)
        request = try client.receive(read(current))
    }
    return positions
}

func assertReplicaError<T>(_ expected: ReplicaError, _ operation: @autoclosure () throws -> T,
                           file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertThrowsError(try operation(), file: file, line: line) {
        XCTAssertEqual($0 as? ReplicaError, expected, file: file, line: line)
    }
}
