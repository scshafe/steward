import Foundation

// One serialized, device-local owner of the draft and projection. Windows
// receive snapshots, not copies of the journal or authority to execute work.
final class SessionReplica {
    enum Connection { case offline, reconnecting, connected }
    struct Presentation {
        let connection: Connection
        let attention: Bool
        let historyVisible: Bool
        let events: [Event]
        let provisional: Set<Int>
        let anchor: Int?
        let draft: Draft
        let receipts: [Receipt]
        let canSubmit: Bool
        var activity: [Event] { events.filter { $0.kind == .tool } }
    }

    private struct Image: Codable {
        let format: Int
        let stream: SessionStream
        var epoch = 0
        var advertisedHead = 0
        var timeline = Timeline()
        var draft = Draft(version: 0, text: "")
        var receipts: [Receipt] = []
        var pending: Receipt? { receipts.last.flatMap { $0.status == .settled ? nil : $0 } }
    }

    private var image: Image
    private let save: (Data) throws -> Void
    private var connection = Connection.offline
    private var grant: HistoryGrant?
    private var inFlight: ReadRequest?
    private var writerReady = false
    private var fault: ReplicaError?

    init(stream: SessionStream, restoring data: Data? = nil, save: @escaping (Data) throws -> Void) throws {
        self.save = save
        if let data {
            guard let decoded = try? JSONDecoder().decode(Image.self, from: data), decoded.format == 1,
                  decoded.epoch >= 0, decoded.advertisedHead >= decoded.timeline.cursor,
                  decoded.receipts.allSatisfy({ $0.admission.stream == decoded.stream }) else {
                throw ReplicaError.checkpoint
            }
            guard decoded.stream == stream else { throw ReplicaError.wrongStream }
            image = decoded
        } else {
            image = Image(format: 1, stream: stream)
        }
        // An old file cannot confer disclosure, a connection or writer rights.
    }

    var cursor: Int { image.timeline.cursor }
    var draft: Draft { image.draft }
    private var visible: Bool {
        fault == nil && grant != nil && (connection == .connected || grant == .allowOffline)
    }
    private var canSubmit: Bool {
        visible && connection == .connected && inFlight == nil && writerReady && image.pending == nil
            && !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func presentation(in window: String) -> Presentation {
        Presentation(connection: connection, attention: fault != nil || image.pending?.status == .unknown
                     || (connection == .connected && !writerReady),
                     historyVisible: visible, events: visible ? image.timeline.events : [],
                     provisional: visible ? image.timeline.provisional : [],
                     anchor: visible ? image.timeline.anchor(in: window) : nil,
                     draft: draft, receipts: image.receipts, canSubmit: canSubmit)
    }

    func pin(_ event: Int, in window: String) throws {
        guard visible else { throw ReplicaError.blocked }
        try commit { try $0.timeline.pin(event, in: window) }
    }

    func edit(_ text: String, replacing version: UInt64) throws {
        guard version == draft.version, version < UInt64.max else { throw ReplicaError.staleDraft }
        try commit { $0.draft = Draft(version: version + 1, text: text) }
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
            $0.draft = Draft(version: version + 1, text: "")
        }
        return Submission(admission: admission, text: text)
    }

    func disconnect() {
        inFlight = nil
        writerReady = false
        connection = .offline
        if grant != .allowOffline { grant = nil }
    }

    func expireHistoryAccess() {
        grant = nil
        inFlight = nil
        writerReady = false
    }

    // A link-up, wake or tail tick asks for reads only. Coalesce concurrent
    // wakeups; a request carries no text and cannot reissue an admission.
    func requestRead() throws -> ReadRequest? {
        guard fault == nil else { throw ReplicaError.unavailable }
        guard inFlight == nil else { return nil }
        if connection == .offline {
            connection = .reconnecting
            grant = nil
        }
        let request = ReadRequest(stream: image.stream, after: cursor, lookup: image.pending?.admission)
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
            try commit { next in
                try next.timeline.apply(page.changes, through: page.head)
                if let receipt = page.receipt {
                    guard receipt.admission == read.lookup, receipt.admission == next.pending?.admission,
                          receipt.status != .unknown else { throw ReplicaError.invalidHistory }
                    next.receipts[next.receipts.count - 1] = receipt
                }
                next.epoch = page.epoch
                next.advertisedHead = page.head
            }
        } catch {
            grant = nil
            writerReady = false
            fault = error as? ReplicaError ?? .checkpoint
            throw error
        }
        if cursor < page.head {
            connection = .reconnecting
            grant = nil
            return try requestRead()
        }
        connection = .connected
        grant = page.grant
        writerReady = page.writerReady
        return nil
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
            grant = nil
            fault = .checkpoint
            throw ReplicaError.checkpoint
        }
        image = candidate
    }
}
