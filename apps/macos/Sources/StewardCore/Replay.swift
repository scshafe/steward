import Foundation
#if os(Linux)
import CReplayDigest
#else
import CryptoKit
#endif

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
    enum Status: String, Codable {
        case unknown, rejected, accepted, settled
        var final: Bool { self == .rejected || self == .settled }
    }
    let admission: Admission
    let status: Status
}

// Only returned by an explicit, durably committed handoff. Never persisted
// as a sendable command. Resume requests cannot carry one of these.
struct Submission: Encodable {
    let admission: Admission
    let text: String

    static func permits(_ text: String) -> Bool {
        text.utf16.count <= 32_000 && text.unicodeScalars.contains { !$0.properties.isWhitespace && $0.value != 0xFEFF }
    }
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
    // The host must cover all revocations through head, not just this slice.
    // Without such evidence visibility waits for the entire advertised head.
    var latestErasure: Int? = nil
    var rejectedText: String? = nil
}

struct Change: Equatable {
    enum Body: Codable, Equatable {
        case insert(Event.Kind, time: String, text: String, title: String = "", partial: Bool = false)
        case appendAnswer(Int, String)
        case replaceTool(Int, String)
        case finish(Int, String)
        case erase(Int)
    }
    let sequence: Int
    let identity: UUID
    let body: Body

    // Local, format-versioned equality check, not authentication. Compare
    // original payload bytes even when the current row was replaced or erased.
    func fingerprint() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return replayDigest(try encoder.encode(body))
    }
}

func replayDigest(_ bytes: Data) -> Data {
    #if os(Linux)
    var output = [UInt8](repeating: 0, count: 32)
    _ = bytes.withUnsafeBytes { SHA256($0.bindMemory(to: UInt8.self).baseAddress, bytes.count, &output) }
    return Data(output)
    #else
    return Data(SHA256.hash(data: bytes))
    #endif
}

enum ReplicaError: Error, Equatable {
    case wrongStream, invalidHistory, staleCallback, staleDraft, blocked, unavailable, checkpoint, resyncRequired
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
    var revision: Int
}

struct Timeline: Codable {
    private var identities: [UUID] = []
    private var fingerprints: [Data] = []
    private var lastErasure = 0
    // A newer high-water mark is an additional promise, never a substitute.
    static let promiseLimit = 64
    private var promised: Set<Int> = []
    var latestErasure: Int { promised.max() ?? lastErasure }
    var removalsPending: Bool { !promised.isEmpty }
    private var rows: [CachedRow] = []
    private var anchors: [String: Int] = [:]
    var cursor: Int { identities.count }
    func events(for origin: Event.Origin?) -> [Event] {
        rows.map { row in
            var event = Event(row.id, row.time, row.kind, row.source, title: row.title)
            if let origin {
                event.access = Event.Access(origin: origin, insertion: identities[row.id - 1],
                                            revision: identities[row.revision - 1])
            }
            return event
        }
    }
    var provisional: Set<Int> { Set(rows.filter(\.partial).map(\.id)) }
    func anchor(in window: String) -> Int? { anchors[window] }

    var valid: Bool {
        let ids = rows.map(\.id)
        let present = Set(ids)
        return lastErasure >= 0 && lastErasure <= cursor && promised.count <= Self.promiseLimit
            && promised.allSatisfy { $0 > cursor } && rows.allSatisfy { $0.revision >= $0.id && $0.revision <= cursor }
            && fingerprints.count == cursor && fingerprints.allSatisfy { $0.count == 32 }
            && Set(identities).count == cursor && present.count == ids.count
            && ids == ids.sorted() && ids.allSatisfy { $0 > 0 && $0 <= cursor }
            && anchors.values.allSatisfy(present.contains)
            && rows.allSatisfy { !$0.partial || $0.kind == .tool || $0.kind == .answer }
    }

    mutating func pin(_ event: Int, in window: String) throws {
        guard rows.contains(where: { $0.id == event }) else { throw ReplicaError.staleCallback }
        anchors[window] = event
    }

    mutating func observeErasure(_ position: Int?, through head: Int) throws {
        guard let position else { return }
        guard position >= latestErasure, position <= head else { throw ReplicaError.invalidHistory }
        if position <= cursor {
            guard position == lastErasure else { throw ReplicaError.invalidHistory }
        } else {
            promised.insert(position)
        }
    }

    mutating func apply(_ changes: [Change], through head: Int) throws {
        let before = cursor
        var seen = Set(identities)
        for change in changes {
            guard change.sequence > 0, change.sequence <= head else { throw ReplicaError.invalidHistory }
            let digest = try change.fingerprint()
            if change.sequence <= cursor {
                guard identities[change.sequence - 1] == change.identity,
                      fingerprints[change.sequence - 1] == digest else { throw ReplicaError.invalidHistory }
                continue
            }
            guard change.sequence == cursor + 1, seen.insert(change.identity).inserted else {
                throw ReplicaError.invalidHistory
            }
            if promised.remove(change.sequence) != nil {
                guard case .erase = change.body else { throw ReplicaError.invalidHistory }
            }
            switch change.body {
            case let .insert(kind, time, text, title, partial):
                guard !partial || kind == .tool || kind == .answer else { throw ReplicaError.invalidHistory }
                rows.append(CachedRow(id: change.sequence, time: time, kind: kind, title: title,
                                      source: text, partial: partial, revision: change.sequence))
            case let .appendAnswer(id, delta):
                let index = try openIndex(id, kind: .answer)
                rows[index].source += delta
                rows[index].revision = change.sequence
            case let .replaceTool(id, snapshot):
                let index = try openIndex(id, kind: .tool)
                rows[index].source = snapshot
                rows[index].revision = change.sequence
            case let .finish(id, final):
                let index = try openIndex(id)
                rows[index].source = final
                rows[index].revision = change.sequence
                rows[index].partial = false
            case let .erase(id):
                guard let index = rows.firstIndex(where: { $0.id == id }) else { throw ReplicaError.invalidHistory }
                rows.remove(at: index)
                lastErasure = change.sequence
                // Prefer the preceding survivor, then the first successor,
                // then no anchor. No other reader is moved to the tail.
                let fallback = index > 0 ? rows[index - 1].id : rows.first?.id
                for (window, anchor) in anchors where anchor == id { anchors[window] = fallback }
            }
            fingerprints.append(digest)
            identities.append(change.identity)
        }
        guard cursor == head || cursor > before else { throw ReplicaError.invalidHistory }
    }

    func verifyErasure(_ position: Int?) throws {
        guard promised.count <= Self.promiseLimit else { throw ReplicaError.resyncRequired }
        if let position, position != latestErasure { throw ReplicaError.invalidHistory }
    }

    private func openIndex(_ id: Int, kind: Event.Kind? = nil) throws -> Int {
        guard let i = rows.firstIndex(where: { $0.id == id }), rows[i].partial,
              kind == nil || kind == rows[i].kind else { throw ReplicaError.invalidHistory }
        return i
    }
}
