import Foundation

// One serialized, device-local owner of the draft and projection. Windows
// receive snapshots, not copies of the journal or authority to execute work.
final class SessionReplica {
    enum Connection { case offline, reconnecting, connected }
    enum Interruption { case sleep, wifi, privateRoute }
    struct Presentation {
        let connection: Connection
        let attention: Bool
        let historyVisible: Bool
        let behind: Bool
        let events: [Event]
        let provisional: Set<Int>
        let anchor: Int?
        let draft: Draft
        let receipts: [Receipt]
        let recoverable: [UUID]
        let canSubmit: Bool
        var activity: [Event] { events.filter { $0.kind == .tool } }
    }

    private struct Image: Codable {
        let format: Int
        let stream: SessionStream
        var epoch = 0
        var advertisedHead = 0
        var latestErasure = 0
        var timeline = Timeline()
        var draft = Draft(version: 0, text: "")
        var receipts: [Receipt] = []
        var pending: Receipt? { receipts.last.flatMap { $0.status.final ? nil : $0 } }
        // An unknown handoff keeps only a local comparison digest, not an
        // outbox. Rejected text comes back under a current history grant.
        var handoffDigest: Data?
        var rejected: [UUID: String] = [:]
        var lookup: Admission? { pending?.admission ?? (handoffDigest != nil ? receipts.last?.admission : nil) }

        var valid: Bool {
            guard format == 2, epoch >= 0, advertisedHead >= timeline.cursor, timeline.valid,
                  latestErasure <= advertisedHead,
                  latestErasure > timeline.cursor || latestErasure == timeline.lastErasure,
                  epoch > 0 || (advertisedHead == 0 && receipts.isEmpty),
                  receipts.dropLast().allSatisfy({ $0.status.final }) else { return false }
            if let handoffDigest {
                guard handoffDigest.count == 32, let last = receipts.last,
                      last.status == .unknown || (last.status == .rejected && rejected[last.admission.id] == nil)
                else { return false }
            } else if pending?.status == .unknown { return false }
            let denials = Set(receipts.filter { $0.status == .rejected }.map { $0.admission.id })
            guard rejected.allSatisfy({ denials.contains($0.key) && Submission.permits($0.value) }) else { return false }
            var seen = Set<UUID>()
            var lastVersion: UInt64 = 0
            for receipt in receipts {
                let a = receipt.admission
                guard a.stream == stream, seen.insert(a.id).inserted,
                      a.head >= 0, a.head <= timeline.cursor, a.epoch > 0, a.epoch <= epoch,
                      a.draftVersion > lastVersion, a.draftVersion < draft.version else { return false }
                lastVersion = a.draftVersion
            }
            return true
        }
    }

    private var image: Image
    private let save: (Data) throws -> Void
    private var connection = Connection.offline
    private var grant = HistoryGrant.withheld
    private var interruptions: Set<Interruption> = []
    private var inFlight: ReadRequest?
    private var boundary: Int?
    private var writerReady = false
    private var maySubmit = false
    private var fault: ReplicaError?

    init(stream: SessionStream, restoring data: Data? = nil, save: @escaping (Data) throws -> Void) throws {
        self.save = save
        if let data {
            guard let decoded = try? JSONDecoder().decode(Image.self, from: data), decoded.valid else {
                throw ReplicaError.checkpoint
            }
            guard decoded.stream == stream else { throw ReplicaError.wrongStream }
            image = decoded
        } else {
            image = Image(format: 2, stream: stream)
        }
        // An old file cannot confer disclosure, a connection or writer rights.
    }

    var cursor: Int { image.timeline.cursor }
    var draft: Draft { image.draft }
    private var visible: Bool {
        fault == nil && grant != .withheld && (connection == .connected || grant == .allowOffline)
    }
    private var canSubmit: Bool {
        visible && connection == .connected && inFlight == nil && writerReady && maySubmit && image.pending == nil
            && image.handoffDigest == nil && Submission.permits(draft.text)
    }

    func presentation(in window: String) -> Presentation {
        Presentation(connection: connection, attention: fault != nil || image.pending?.status == .unknown
                     || (connection == .connected && (!writerReady || !visible)),
                     historyVisible: visible, behind: cursor < image.advertisedHead,
                     events: visible ? image.timeline.events : [],
                     provisional: visible ? image.timeline.provisional : [],
                     anchor: visible ? image.timeline.anchor(in: window) : nil,
                     draft: draft, receipts: image.receipts,
                     recoverable: visible ? image.receipts.map { $0.admission.id }.filter { image.rejected[$0] != nil } : [],
                     canSubmit: canSubmit)
    }

    func pin(_ event: Int, in window: String) throws {
        guard visible else { throw ReplicaError.blocked }
        try commit { try $0.timeline.pin(event, in: window) }
    }

    func edit(_ text: String, replacing version: UInt64) throws {
        guard version == draft.version, version < UInt64.max else { throw ReplicaError.staleDraft }
        try commit { $0.draft = Draft(version: version + 1, text: text) }
    }

    // Explicit review action, not a callback. Never overwrite draft B or reuse
    // the refused version/ID. A second explicit action is required to send.
    func restoreRejected(_ id: UUID, replacing version: UInt64) throws {
        guard visible, draft.text.isEmpty, let text = image.rejected[id] else { throw ReplicaError.blocked }
        guard draft.version == version, version < UInt64.max else { throw ReplicaError.staleDraft }
        try commit {
            $0.draft = Draft(version: version + 1, text: text)
            $0.rejected.removeValue(forKey: id)
        }
    }

    // Freeze precisely the version visible at Send. The same checkpoint burns
    // that version, records uncertainty and starts an independent empty draft.
    func handOff(version: UInt64) throws -> Submission {
        guard version == draft.version, version < UInt64.max else { throw ReplicaError.staleDraft }
        guard canSubmit else { throw ReplicaError.blocked }
        let admission = Admission(id: UUID(), stream: image.stream, epoch: image.epoch,
                                  head: cursor, draftVersion: version)
        let text = draft.text
        try commit {
            $0.receipts.append(Receipt(admission: admission, status: .unknown))
            $0.handoffDigest = replayDigest(Data(text.utf8))
            $0.draft = Draft(version: version + 1, text: "")
        }
        return Submission(admission: admission, text: text)
    }

    func disconnect() {
        inFlight = nil
        boundary = nil
        writerReady = false
        connection = .offline
        if grant != .allowOffline { grant = .withheld }
    }

    // Order-independent path and sleep signals. Only the last recovery edge
    // starts a read; repeated notifications cannot start competing streams.
    func setInterruption(_ reason: Interruption, active: Bool) throws -> ReadRequest? {
        if active {
            interruptions.insert(reason)
            disconnect()
            return nil
        }
        guard interruptions.remove(reason) != nil, interruptions.isEmpty else { return nil }
        return try requestRead()
    }

    func expireHistoryAccess() {
        boundary = nil
        grant = .withheld
        inFlight = nil
        writerReady = false
    }

    // A link-up, wake or tail tick asks for reads only. Coalesce concurrent
    // wakeups; a request carries no text and cannot reissue an admission.
    func requestRead() throws -> ReadRequest? {
        guard fault == nil else { throw ReplicaError.unavailable }
        guard inFlight == nil, interruptions.isEmpty else { return nil }
        if connection == .offline {
            connection = .reconnecting
            grant = .withheld
        }
        let request = ReadRequest(stream: image.stream, after: cursor, lookup: image.lookup)
        inFlight = request
        return request
    }

    // A returned request continues the same catch-up, and only after the
    // previous contiguous page, tombstones, receipts and anchors are durable.
    func receive(_ page: ReplayPage) throws -> ReadRequest? {
        guard let read = inFlight, page.requestID == read.id else { throw ReplicaError.staleCallback }
        inFlight = nil
        do {
            guard page.stream == read.stream else { throw ReplicaError.wrongStream }
            guard page.epoch > 0, page.epoch >= image.epoch, page.head >= image.advertisedHead else {
                throw ReplicaError.invalidHistory
            }
            if boundary == nil || page.epoch != image.epoch { boundary = page.head }
            try commit { next in
                if let floor = page.latestErasure {
                    guard floor >= next.latestErasure, floor <= page.head else { throw ReplicaError.invalidHistory }
                    next.latestErasure = floor
                }
                if page.grant == .withheld {
                    // Status-only reads can settle a receipt, never import text
                    // or advance the history cursor to an unseen high-water mark.
                    guard page.changes.isEmpty, page.rejectedText == nil else { throw ReplicaError.invalidHistory }
                } else {
                    try next.timeline.apply(page.changes, through: page.head)
                    if page.latestErasure == nil {
                        next.latestErasure = max(next.latestErasure, next.timeline.lastErasure)
                    }
                }
                guard next.latestErasure > next.timeline.cursor || next.latestErasure == next.timeline.lastErasure else {
                    throw ReplicaError.invalidHistory
                }
                try Self.applyReceipt(page, requested: read.lookup, to: &next)
                next.epoch = page.epoch
                next.advertisedHead = page.head
            }
        } catch {
            grant = .withheld
            writerReady = false
            fault = error as? ReplicaError ?? .checkpoint
            throw error
        }
        // Freeze the initial catch-up target. Tail publication cannot move it,
        // but a newer removal must be applied before disclosing any old rows.
        let behind = page.grant != .withheld && cursor < page.head
        let ready = !behind || (cursor >= (boundary ?? page.head) && cursor >= (page.latestErasure ?? page.head))
        connection = ready ? .connected : .reconnecting
        grant = ready ? page.grant : .withheld
        writerReady = page.writerReady
        maySubmit = !behind && page.maySubmit && !page.busy
        if behind { return try requestRead() }
        boundary = nil
        return nil
    }

    private static func applyReceipt(_ page: ReplayPage, requested: Admission?, to next: inout Image) throws {
        guard let receipt = page.receipt else {
            guard page.rejectedText == nil else { throw ReplicaError.invalidHistory }
            return
        }
        guard receipt.admission == requested, requested == next.lookup, let previous = next.receipts.last,
              receipt.status != .unknown, previous.status != .rejected || receipt.status == .rejected else {
            throw ReplicaError.invalidHistory
        }
        if receipt.status == .rejected {
            guard previous.status != .accepted, let digest = next.handoffDigest else { throw ReplicaError.invalidHistory }
            if page.grant != .withheld {
                guard let text = page.rejectedText, Submission.permits(text), replayDigest(Data(text.utf8)) == digest
                else { throw ReplicaError.invalidHistory }
                next.rejected[receipt.admission.id] = text
                next.handoffDigest = nil
            }
        } else {
            guard page.rejectedText == nil else { throw ReplicaError.invalidHistory }
            next.handoffDigest = nil
        }
        next.receipts[next.receipts.count - 1] = receipt
    }

    private func commit(_ update: (inout Image) throws -> Void) throws {
        guard fault != .checkpoint else { throw ReplicaError.unavailable }
        var candidate = image
        try update(&candidate)
        do {
            try save(JSONEncoder().encode(candidate))
        } catch {
            // A failed acknowledgement might follow a successful replacement.
            // Never overwrite it with this instance's possibly older copy.
            disconnect()
            grant = .withheld
            fault = .checkpoint
            throw ReplicaError.checkpoint
        }
        image = candidate
    }
}
