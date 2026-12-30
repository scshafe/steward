import Foundation

// Portable M2 rehearsal. Not a transport, trust proof or Pi wire format.
// A stream is one domain/session/branch/incarnation; an epoch fences writers
// within that stream. Read correlation is separate from submission identity.
struct SessionStream: Codable, Equatable {
    let domain: UUID
    let session: String
    let branch: UUID
    let incarnation: UUID
}

struct Draft: Codable, Equatable {
    let version: UInt64
    let text: String
}

struct Admission: Codable, Equatable {
    let id: UUID
    let stream: SessionStream
    let epoch: Int
    let head: Int
    let draftVersion: UInt64
}

struct Receipt: Codable, Equatable {
    enum Status: String, Codable { case unknown, accepted, settled }
    let admission: Admission
    let status: Status
}

// Only returned by an explicit, durably committed handoff. Never persisted
// as a sendable command. Resume requests cannot carry one of these.
struct Submission: Encodable {
    let admission: Admission
    let text: String
}

struct ReadRequest: Encodable {
    let id = UUID()
    let stream: SessionStream
    let after: Int
    let lookup: Admission?
}

enum HistoryGrant { case withheld, currentConnection, allowOffline }

struct ReplayPage {
    let requestID: UUID
    let stream: SessionStream
    let epoch: Int
    let head: Int
    let changes: [Change]
    let receipt: Receipt?
    let grant: HistoryGrant
    let writerReady: Bool
    // Neither a transport connection, a visible transcript nor an active
    // worker is authority for this reader to submit. Legacy pages are read-only.
    var maySubmit = false
    var busy = false
}

struct Change: Equatable {
    enum Body: Equatable {
        case insert(Event.Kind, time: String, text: String, title: String = "", partial: Bool = false)
        case appendAnswer(Int, String)
        case replaceTool(Int, String)
        case finish(Int, String)
        case erase(Int)
    }
    let sequence: Int
    let identity: UUID
    let body: Body
}

enum ReplicaError: Error, Equatable {
    case wrongStream, invalidHistory, staleCallback, staleDraft, blocked, unavailable, checkpoint
}

// Encode current rows, not Markdown caches, previous tool output or the
// payloads of erased events. A row's stable ID is its insertion sequence.
private struct CachedRow: Codable {
    let id: Int
    let time: String
    let kind: Event.Kind
    let title: String
    var source: String
    var partial: Bool

    var event: Event { Event(id, time, kind, source, title: title) }
}

struct Timeline: Codable {
    private var identities: [UUID] = []
    private var rows: [CachedRow] = []
    private var anchors: [String: Int] = [:]
    var cursor: Int { identities.count }
    var events: [Event] { rows.map(\.event) }
    var provisional: Set<Int> { Set(rows.filter(\.partial).map(\.id)) }
    func anchor(in window: String) -> Int? { anchors[window] }

    var valid: Bool {
        let ids = rows.map(\.id)
        let present = Set(ids)
        return Set(identities).count == cursor && present.count == ids.count
            && ids == ids.sorted() && ids.allSatisfy { $0 > 0 && $0 <= cursor }
            && anchors.values.allSatisfy(present.contains)
            && rows.allSatisfy { !$0.partial || $0.kind == .tool || $0.kind == .answer }
    }

    mutating func pin(_ event: Int, in window: String) throws {
        guard rows.contains(where: { $0.id == event }) else { throw ReplicaError.staleCallback }
        anchors[window] = event
    }

    mutating func apply(_ changes: [Change], through head: Int) throws {
        let before = cursor
        var seen = Set(identities)
        var applied: [Int: Change.Body] = [:]
        for change in changes {
            guard change.sequence > 0, change.sequence <= head else { throw ReplicaError.invalidHistory }
            if change.sequence <= cursor {
                // A repeated UUID alone cannot make changed content safe.
                // Compare within this page or against the retained insertion.
                // Never save erased text or old deltas just to compare replay.
                guard identities[change.sequence - 1] == change.identity else { throw ReplicaError.invalidHistory }
                if let prior = applied[change.sequence] {
                    guard prior == change.body else { throw ReplicaError.invalidHistory }
                } else {
                    guard let row = rows.first(where: { $0.id == change.sequence }),
                          change.body == .insert(row.kind, time: row.time, text: row.source,
                                                 title: row.title, partial: row.partial) else {
                        throw ReplicaError.invalidHistory
                    }
                }
                continue
            }
            guard change.sequence == cursor + 1, seen.insert(change.identity).inserted else {
                throw ReplicaError.invalidHistory
            }
            switch change.body {
            case let .insert(kind, time, text, title, partial):
                guard !partial || kind == .tool || kind == .answer else { throw ReplicaError.invalidHistory }
                rows.append(CachedRow(id: change.sequence, time: time, kind: kind, title: title, source: text, partial: partial))
            case let .appendAnswer(id, delta):
                let index = try openIndex(id, kind: .answer)
                rows[index].source += delta
            case let .replaceTool(id, snapshot):
                let index = try openIndex(id, kind: .tool)
                rows[index].source = snapshot
            case let .finish(id, final):
                let index = try openIndex(id)
                rows[index].source = final
                rows[index].partial = false
            case let .erase(id):
                guard let index = rows.firstIndex(where: { $0.id == id }) else { throw ReplicaError.invalidHistory }
                rows.remove(at: index)
                // Prefer the preceding survivor, then the first successor,
                // then no anchor. No other reader is moved to the tail.
                let fallback = index > 0 ? rows[index - 1].id : rows.first?.id
                for (window, anchor) in anchors where anchor == id { anchors[window] = fallback }
            }
            applied[change.sequence] = change.body
            identities.append(change.identity)
        }
        guard cursor == head || cursor > before else { throw ReplicaError.invalidHistory }
    }

    private func openIndex(_ id: Int, kind: Event.Kind? = nil) throws -> Int {
        guard let i = rows.firstIndex(where: { $0.id == id }), rows[i].partial,
              kind == nil || kind == rows[i].kind else { throw ReplicaError.invalidHistory }
        return i
    }
}
