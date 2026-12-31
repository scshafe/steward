import Foundation

// One enrolled stream, one foreground composer. Only a bookmark and the
// owner's drafts survive process exit. There is deliberately no outbox.
public struct DesktopRow: Codable, Identifiable, Equatable {
    public enum Kind: String, Codable { case owner, answer, tool, notice }
    public let seq: Int
    public let kind: Kind
    public let body: String
    public var id: Int { seq }
}

public final class DesktopSession {
    public enum Action: String, Codable { case read, claim, submit }
    public enum Status: String, Codable { case offline, idle, running, held }
    public enum Outcome: String, Codable { case unknown, accepted, completed, rejected, interrupted }
    public enum Problem: Error { case invalid, blocked, storage }
    private struct Key: Codable, Equatable {
        let id: UUID
        let epoch: Int
        let base: Int
        let digest: Data
    }
    private struct Interruption: Codable, Equatable {
        let key: Key
        let end: Int
    }
    private struct Bookmark: Codable {
        let stream: UUID
        var version = 1
        var epoch = 0
        var head = 0
        var draft = ""
        var original: String?
        var key: Key?
        var outcome: Outcome?
        // Keep the v1 fields readable by a previous client. Once verified,
        // there is no pending key or restorable text; the notice stays in history.
        var interruption: Interruption?
        var checking: Interruption?
        var anchor: Int?
    }
    private struct Query: Codable {
        let v: Int
        let stream: UUID
        let request: UUID
        let action: Action
        let after: Int
        let lookup: Key?
        let text: String?
    }
    private struct Receipt: Codable {
        let id: UUID
        let epoch: Int
        let base: Int
        let digest: Data
        let status: Outcome
        var end: Int?
    }
    private struct Page: Codable {
        let v: Int
        let stream: UUID
        let request: UUID
        let epoch: Int
        let head: Int
        let receipt: Receipt?
        let rows: [DesktopRow]
        let status: Status
        let composing: Bool
        let mayClaim: Bool
        let progress: String
    }

    private var state: Bookmark
    public let readOnly: Bool
    public let snapshot: Data?
    private var snapshotBytes = 0
    private let persist: (Data) throws -> Void
    private var request: Query?
    private var history: [DesktopRow] = []
    private var boundary: Int?
    public private(set) var visible = false
    public private(set) var status: Status = .offline
    public private(set) var composing = false
    public private(set) var mayClaim = false
    public private(set) var progress = ""
    public var rows: [DesktopRow] { visible ? history : [] }
    public var draft: String { state.draft }
    public var anchor: Int? { state.anchor }
    public var outcome: Outcome? { state.interruption == nil ? state.outcome : .interrupted }
    public var behind: Bool { history.count < max(state.head, boundary ?? 0) }
    public var canSend: Bool {
        !readOnly && visible && !behind && status == .idle && composing && state.key == nil &&
        state.original == nil && Submission.permits(draft) && !draft.contains("\0") &&
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/")
    }
    public var hasRejectedDraft: Bool { visible && state.outcome == .rejected && state.original != nil }
    public var canRestore: Bool {
        hasRejectedDraft && draft.isEmpty
    }

    public init(stream: UUID, checkpoint: Data?, readOnly: Bool = false, snapshot: Data? = nil,
                save: @escaping (Data) throws -> Void) throws {
        guard snapshot == nil || snapshot?.count == 32 else { throw Problem.invalid }
        self.readOnly = readOnly || snapshot != nil
        self.snapshot = snapshot
        persist = save
        if let checkpoint {
            let stored = try JSONDecoder().decode(Bookmark.self, from: checkpoint)
            guard stored.version == (stored.checking == nil ? 1 : 2),
                  stored.stream == stream, stored.epoch >= 0, stored.head >= 0,
                  (stored.key != nil) == (stored.outcome == .unknown || stored.outcome == .accepted),
                  stored.original == nil || stored.outcome == .rejected || stored.outcome == .unknown,
                  stored.outcome != .interrupted
            else { throw Problem.invalid }
            if let stop = stored.interruption ?? stored.checking {
                guard (stored.interruption == nil ? stored.key == stop.key : stored.outcome == nil && stored.checking == nil),
                      stop.key.epoch > 0, stop.key.epoch < stored.epoch,
                      stop.key.base >= 0, stop.end > stop.key.base, stop.end - stop.key.base >= 4, stop.end <= stored.head,
                      stop.key.digest.count == 32, snapshot == nil else { throw Problem.invalid }
            }
            if snapshot != nil {
                guard stored.draft.isEmpty, stored.original == nil, stored.outcome == nil,
                      stored.key == nil else { throw Problem.invalid }
            }
            state = stored
        } else {
            state = Bookmark(stream: stream)
            try commit(state)
        }
    }

    private func commit(_ next: Bookmark) throws {
        do { try persist(JSONEncoder().encode(next)) }
        catch { disconnect(); throw Problem.storage }
        state = next
    }
    public func edit(_ text: String) throws {
        guard !readOnly else { throw Problem.blocked }
        guard !text.utf8.elementsEqual(draft.utf8) else { return }
        guard text.utf16.count <= 32000 else { throw Problem.blocked }
        var next = state
        next.draft = text
        try commit(next)
    }
    public func pin(_ id: Int) throws {
        guard visible, id >= 0, id <= history.count else { return }
        var next = state
        next.anchor = id == 0 ? nil : id
        guard next.anchor != state.anchor else { return }
        try commit(next)
    }
    public func recover() throws {
        guard canRestore, let original = state.original else { throw Problem.blocked }
        var next = state
        next.original = nil
        next.draft = original
        try commit(next)
    }
    public func disconnect() {
        request = nil
        boundary = nil
        visible = false
        history.removeAll()
        snapshotBytes = 0
        status = .offline
        progress = ""
        composing = false
        mayClaim = false
    }

    public func begin(_ action: Action) throws -> Data {
        guard request == nil, !readOnly || action == .read else { throw Problem.blocked }
        var next = state
        if action == .claim {
            guard mayClaim && visible && !behind else { throw Problem.blocked }
        }
        if action == .submit {
            guard canSend else { throw Problem.blocked }
            next.key = Key(id: UUID(), epoch: state.epoch, base: history.count,
                           digest: replayDigest(Data(draft.utf8)))
            next.outcome = .unknown
            next.interruption = nil
            next.original = draft
            next.draft = ""
        }
        let q = Query(v: 1, stream: state.stream, request: UUID(), action: action, after: history.count,
                      lookup: action == .claim ? nil : next.key, text: action == .submit ? draft : nil)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        let bytes = try encoder.encode(q)
        if action == .submit { try commit(next) }
        request = q
        return bytes
    }

    public func receive(_ bytes: Data) throws {
        do { try apply(JSONDecoder().decode(Page.self, from: bytes)) }
        catch { disconnect(); throw error }
    }
    private func apply(_ p: Page) throws {
        guard let q = request, p.v == 1, p.stream == state.stream, p.request == q.request,
              p.epoch >= state.epoch, p.epoch > 0, p.head >= state.head, q.after == history.count,
              p.rows.count <= 96, history.count + p.rows.count <= p.head, p.progress.utf16.count <= 8000,
              (p.status == .running || p.progress.isEmpty),
              (p.status != .held && p.status != .offline) || (!p.composing && !p.mayClaim),
              !p.rows.isEmpty || history.count == p.head,
              !p.composing || ((q.action == .claim || composing) && (q.action == .claim || state.epoch == p.epoch)),
              !(p.composing && p.mayClaim) else { throw Problem.invalid }
        for (i, row) in p.rows.enumerated() where row.seq != history.count + i + 1 { throw Problem.invalid }
        if let snapshot {
            // A snapshot stream is immutable. Never advance the saved head
            // or reveal even one page before verifying the whole projection.
            guard p.status == .idle, !p.composing, !p.mayClaim, p.receipt == nil,
                  p.epoch == 1, (1...10_000).contains(p.head),
                  boundary == nil || boundary == p.head else { throw Problem.invalid }
            snapshotBytes += p.rows.reduce(0) { $0 + $1.body.utf8.count }
            guard snapshotBytes <= 8 * 1024 * 1024 else { throw Problem.invalid }
            if history.count + p.rows.count == p.head && !visible {
                guard Self.snapshotDigest(stream: state.stream, rows: history + p.rows) == snapshot
                else { throw Problem.invalid }
            }
        }
        var next = state
        if let r = p.receipt {
            guard let key = q.lookup, key == state.key, r.id == key.id, r.epoch == key.epoch,
                  r.base == key.base, r.digest == key.digest, r.status != .unknown, r.status == .rejected || p.head > r.base,
                  r.status != .accepted || p.status == .running || p.status == .held,
                  !(r.status == .rejected && state.outcome == .accepted) else { throw Problem.invalid }
            if r.status == .interrupted {
                guard q.action == .read, let end = r.end, key.epoch > 0, key.epoch < p.epoch,
                      key.base >= 0, end > key.base, end - key.base >= 4,
                      end > history.count, end <= p.head, !p.composing else { throw Problem.invalid }
                let stop = Interruption(key: key, end: end)
                guard state.checking == nil || state.checking == stop else { throw Problem.invalid }
                // A previous release must not ignore a partial verification.
                next.version = 2
                next.checking = stop
            } else {
                guard r.end == nil, state.checking == nil else { throw Problem.invalid }
                next.outcome = r.status
                if r.status != .accepted { next.key = nil }
                if r.status != .rejected { next.original = nil }
            }
        } else if state.checking != nil || (q.lookup != nil && state.outcome == .accepted) { throw Problem.invalid }
        // A receipt alone must not retire the pending draft. Verify the actual
        // owner bytes and terminal notice, even across a multipage reconnect.
        if let stop = next.checking ?? state.interruption, history.count < stop.end, history.count + p.rows.count >= stop.end {
            let rows = history + p.rows
            let owner = rows[stop.key.base], notice = rows[stop.end - 1]
            let activity = rows[(stop.key.base + 1)..<(stop.end - 1)]
            let notices = ["Compacting context", "Context compacted", "Interrupted · inspect before continuing",
                           "Model stopped · inspect before continuing", "Quota stop · inspect before continuing"]
            guard owner.kind == .owner, replayDigest(Data(owner.body.utf8)) == stop.key.digest,
                  activity.allSatisfy({ $0.kind == .tool || $0.kind == .answer ||
                      ($0.kind == .notice && notices.contains($0.body)) }),
                  activity.filter({ $0.kind == .tool }).count >= 2,
                  notice.kind == .notice,
                  notice.body == "Interrupted before a final reply. Recorded tool activity is preserved. The last model request is unconfirmed. Do not resend."
            else { throw Problem.invalid }
            next.key = nil
            next.original = nil
            next.outcome = nil
            next.interruption = stop
            next.version = 1
            next.checking = nil
        }
        next.epoch = p.epoch
        next.head = p.head
        if snapshot != nil && history.count + p.rows.count < p.head {
            if boundary == nil { boundary = p.head }
            history.append(contentsOf: p.rows)
            request = nil
            return
        }
        if state.head != p.head || state.epoch != p.epoch || state.outcome != next.outcome ||
            state.checking != next.checking { try commit(next) }
        history.append(contentsOf: p.rows)
        if boundary == nil { boundary = p.head }
        visible = history.count >= (boundary ?? p.head)
        status = p.status
        progress = visible ? p.progress : ""
        composing = p.composing
        mayClaim = !readOnly && p.mayClaim
        request = nil
    }

    static func snapshotDigest(stream: UUID, rows: [DesktopRow]) -> Data {
        var bytes = Data("desktop-snapshot-v1:\(stream.uuidString)\n".utf8)
        for row in rows {
            bytes.append(contentsOf: "\(row.seq):\(row.kind.rawValue):\(row.body.utf8.count):".utf8)
            bytes.append(contentsOf: row.body.utf8)
        }
        return replayDigest(bytes)
    }

    // A separate, in-memory counterpart for disconnected native review. It
    // decodes the same requests; nothing in it can open a channel or a vault.
    public final class Preview {
        public let stream = UUID()
        private var writer = false
        private var receipt: Receipt?
        private var step = 0
        private var rows = [
            DesktopRow(seq: 1, kind: .owner, body: "Can we keep reading while a check runs?"),
            DesktopRow(seq: 2, kind: .answer, body: """
                ## Development preview
                Yes. **Enable composing**, then send a fictional message. A simulated check runs while you type a second draft.

                Try **Disconnect** during the check. When the window reconnects, look for the result and your draft.
                """)
        ]
        public init() {}
        public func disconnect() { writer = false }
        public func exchange(_ bytes: Data) throws -> Data {
            let query = try JSONDecoder().decode(Query.self, from: bytes)
            guard query.stream == stream, query.after <= rows.count else { throw Problem.invalid }
            if query.action == .claim { writer = true }
            if query.action == .submit {
                guard writer, let key = query.lookup, let text = query.text,
                      step == 0, key.base == rows.count else { throw Problem.invalid }
                receipt = Receipt(id: key.id, epoch: key.epoch, base: key.base, digest: key.digest, status: .accepted)
                rows.append(DesktopRow(seq: rows.count + 1, kind: .owner, body: text))
                rows.append(DesktopRow(seq: rows.count + 1, kind: .tool, body: "Sample check · started"))
                step = 20
            } else if step > 0, let previous = receipt {
                step -= 1
                if step == 0 {
                    rows.append(DesktopRow(seq: rows.count + 1, kind: .tool, body: "Sample check · finished"))
                    rows.append(DesktopRow(seq: rows.count + 1, kind: .answer,
                        body: "**Sample check passed.** This is a simulated reply. No files were touched."))
                    receipt = Receipt(id: previous.id, epoch: previous.epoch, base: previous.base,
                                      digest: previous.digest, status: .completed)
                }
            }
            let result = Page(v: 1, stream: stream, request: query.request, epoch: 1, head: rows.count,
                              receipt: query.lookup?.id == receipt?.id ? receipt : nil,
                              rows: Array(rows.dropFirst(query.after).prefix(96)),
                              status: step == 0 ? .idle : .running, composing: writer, mayClaim: !writer,
                              progress: step == 0 ? "" : "Checking sample \(21 - step) of 20…")
            return try JSONEncoder().encode(result)
        }
    }
}
