import Foundation

// One enrolled stream, one foreground composer. Only a bookmark and the
// owner's drafts survive process exit. There is deliberately no outbox.
public struct DesktopRow: Codable, Identifiable, Equatable {
    public enum Kind: String, Codable { case owner, answer, tool, notice }
    public let seq: Int
    public let kind: Kind
    public let body: String
    var evidence: DesktopEvidence?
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
        var through: Int?
        var phase: String?

        var validExtent: Bool {
            guard key.base >= 0, end > key.base else { return false }
            switch phase {
            case nil: return end - key.base >= 4
            case "compaction": return through == nil && end - key.base == 3
            case "dispatch": return through == nil && end - key.base == 2
            default: return false
            }
        }

        var bookmarkVersion: Int? {
            switch phase {
            case "compaction": return 4
            case "dispatch": return 5
            default: return nil
            }
        }
    }
    private struct ReceiptCheck: Codable, Equatable {
        // A legacy manager has no evidence watermark. Once observed, never
        // drop the requirement during partial verification, even on relaunch.
        let through: Int?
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
        var admitting: ReceiptCheck?
        var completing: ReceiptCheck?
        var silent: Bool?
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
        var phase: String?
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
        var settledThrough: Int?
    }

    private var ledger = DesktopLedger()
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

    private func disclosed(_ row: DesktopRow) -> Bool {
        guard let fact = row.evidence, fact.outcome == .noReply else { return true }
        return ledger.endings[fact.turn] == .noReply
    }

    // Retain the original row sequence for protocol, snapshot and bookmark
    // checks. Collapse only the two verified halves of a call in the window.
    public var timeline: [DesktopRow] {
        rows.filter { row in
            guard disclosed(row) else { return false }
            guard let call = row.evidence?.call else { return true }
            return call == row.seq
        }
    }
    public var timelineAnchor: Int? {
        guard visible, let anchor, anchor > 0, anchor <= history.count else { return nil }
        return history[anchor - 1].evidence?.call ?? anchor
    }
    public func activity(for row: DesktopRow) -> DesktopActivity? {
        guard visible, row.seq > 0, row.seq <= history.count, history[row.seq - 1] == row else { return nil }
        return ledger.activity(row, history: history, held: status == .held && !behind)
    }

    // A menu can outlive its window contents. Separate permission to read
    // this projection from permission to fill this particular empty draft.
    public struct ReadingAccess {
        // Opaque UI identity, stable across keystrokes and progress-only reads.
        public let projection: UUID
        fileprivate let editor: UUID
        public let canEdit: Bool
    }
    private var projection = UUID()
    public private(set) var reading: ReadingTranscript?
    public var readingAccess: ReadingAccess {
        ReadingAccess(projection: projection, editor: revision,
                      canEdit: visible && !behind && !readOnly && draft.isEmpty && state.key == nil)
    }
    public func isCurrent(_ access: ReadingAccess) -> Bool {
        visible && reading != nil && access.projection == projection
    }
    private var interruptionRow: Int? {
        guard let stop = state.interruption, history.count >= stop.end else { return nil }
        return stop.key.base + 1
    }

    // The wire cursor counts raw rows, including undisclosed stops and both
    // halves of a call. Never use a visible row count to slice history.
    private func refreshReading(from first: Int) {
        if let reading, first > 1,
           let updated = reading.updating(history[(first - 1)...].compactMap(readingEntry),
                                          replacingFrom: first) {
            self.reading = updated
        } else {
            reading = ReadingTranscript(history.compactMap(readingEntry))
        }
        projection = UUID()
    }
    public func source(for entry: ReadingTranscript.Entry, from access: ReadingAccess) -> String? {
        guard isCurrent(access), let row = reading?.row(at: entry.id),
              let current = row.id == entry.id ? row.entry : row.result,
              current == entry, current.source.utf8.elementsEqual(entry.source.utf8) else { return nil }
        return current.source
    }
    public func editAsDraft(_ entry: ReadingTranscript.Entry, from access: ReadingAccess) throws -> Bool {
        guard access.canEdit, access.editor == revision, readingAccess.canEdit,
              entry.role == .owner || entry.role == .answer,
              let text = source(for: entry, from: access), !text.isEmpty,
              text.utf16.count <= 32000 else { return false }
        try edit(text)
        return true
    }

    // Keep both call halves for inspection and copying. Just as in timeline,
    // an unsettled stop is hidden and the result is shown at its reservation.
    private func readingEntry(_ row: DesktopRow) -> ReadingTranscript.Entry? {
        guard disclosed(row) else { return nil }
        let role: ReadingTranscript.Role
        var evidence: ReadingTranscript.Evidence?
        switch row.kind {
        case .owner:
            role = .owner
            if let stop = state.interruption, stop.key.base == row.seq - 1, history.count >= stop.end {
                evidence = .turn(.interrupted)
            } else if let activity = activity(for: row) {
                switch ledger.endings[row.seq] {
                case .reply: evidence = .turn(.completed)
                case .noReply: evidence = .turn(.emptyStop)
                case .interrupted: evidence = .turn(.interrupted)
                case nil: evidence = .turn(activity.tone == .attention ? .unresolved : .admitted)
                }
            }
        case .notice: role = .notice
        case .answer: role = .answer
        case .tool:
            role = .tool
            if let fact = row.evidence, let call = fact.call, let tool = fact.tool,
               let activity = activity(for: history[call - 1]) {
                if fact.outcome == .reserved {
                    evidence = .reserved(tool.readingTool, activity.tone == .attention ? .unresolved : .pending)
                } else if let outcome = fact.outcome.readingResult {
                    evidence = .result(call: call, tool: tool.readingTool, outcome: outcome, detail: activity.detail)
                }
            }
        }
        return .init(row.seq, role, row.body, evidence: evidence)
    }

    public var receiptTitle: String? {
        if state.admitting != nil { return "Verifying admission · do not resend" }
        switch outcome {
        case .unknown: return "Admission uncertain · do not resend"
        case .accepted: return status == .held ? "Admitted · turn unresolved" : "Turn admitted"
        case .completed: return state.silent == true ? "Stopped without a text reply" : "Conversation completed"
        case .rejected: return "Message rejected · not admitted"
        case .interrupted:
            if let stop = state.interruption, state.head > stop.end { return "Earlier message interrupted · do not resend" }
            return "Interrupted · do not resend"
        case nil: return nil
        }
    }
    public var draft: String { state.draft }
    public var anchor: Int? { state.anchor }
    public var outcome: Outcome? { state.interruption == nil ? state.outcome : .interrupted }
    public var verifiedCompactionInterruption: Bool {
        guard let stop = state.interruption, stop.phase == "compaction" else { return false }
        return visible && !behind && history.count >= stop.end && state.key == nil && state.checking == nil
    }
    public var behind: Bool { history.count < max(state.head, boundary ?? 0) }
    // A button press captures this exact draft revision, connection and cursor.
    // Nothing stored in the bookmark can recreate the gesture.
    public struct SendIntent: Hashable {
        fileprivate let revision: UUID
        fileprivate let epoch: Int
        fileprivate let head: Int
    }
    private var revision = UUID()
    public var sendIntent: SendIntent? {
        guard !readOnly, visible, !behind, status == .idle, composing || mayClaim, state.key == nil,
              state.original == nil, Submission.permits(draft), !draft.contains("\0"),
              !draft.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/") else { return nil }
        return SendIntent(revision: revision, epoch: state.epoch, head: history.count)
    }
    public var canSend: Bool { composing && sendIntent != nil }
    public var hasRejectedDraft: Bool { visible && state.outcome == .rejected && state.original != nil }
    public var canRestore: Bool {
        !readOnly && !behind && hasRejectedDraft && draft.isEmpty
    }

    public init(stream: UUID, checkpoint: Data?, readOnly: Bool = false, snapshot: Data? = nil,
                save: @escaping (Data) throws -> Void) throws {
        guard snapshot == nil || snapshot?.count == 32 else { throw Problem.invalid }
        self.readOnly = readOnly || snapshot != nil
        self.snapshot = snapshot
        persist = save
        if let checkpoint {
            let stored = try JSONDecoder().decode(Bookmark.self, from: checkpoint)
            let pinned = stored.completing != nil || stored.checking?.through != nil
            let shortVersion = (stored.interruption ?? stored.checking)?.bookmarkVersion
            let expected = stored.admitting != nil ? 6 : shortVersion ?? (pinned ? 3 : stored.checking != nil ? 2 : 1)
            guard stored.version == expected,
                  stored.stream == stream, stored.epoch >= 0, stored.head >= 0,
                  (stored.key != nil) == (stored.outcome == .unknown || stored.outcome == .accepted),
                  stored.original == nil || stored.outcome == .rejected || stored.outcome == .unknown,
                  stored.silent == nil || stored.outcome == .completed,
                  stored.outcome != .interrupted
            else { throw Problem.invalid }
            if let key = stored.key {
                guard key.epoch > 0, key.epoch <= stored.epoch, key.base >= 0, key.base <= stored.head,
                       key.digest.count == 32 else { throw Problem.invalid }
                if stored.outcome == .unknown {
                    guard let original = stored.original, replayDigest(Data(original.utf8)) == key.digest
                    else { throw Problem.invalid }
                }
            }
            if let admission = stored.admitting {
                guard stored.checking == nil, stored.completing == nil, stored.interruption == nil,
                      stored.outcome == .unknown, let key = stored.key, key.base < stored.head,
                      (0...key.base).contains(admission.through ?? 0) else { throw Problem.invalid }
            }
            if let completion = stored.completing {
                guard stored.checking == nil, stored.interruption == nil, let key = stored.key,
                      key.base < stored.head, snapshot == nil else { throw Problem.invalid }
                if let through = completion.through {
                    guard through > key.base, through <= stored.head else { throw Problem.invalid }
                }
            }
            if let stop = stored.interruption ?? stored.checking {
                guard (stored.interruption == nil ? stored.key == stop.key : stored.outcome == nil && stored.checking == nil),
                      stop.key.epoch > 0, stop.key.epoch < stored.epoch,
                      stop.validExtent, stop.end <= stored.head,
                      stop.key.digest.count == 32, snapshot == nil else { throw Problem.invalid }
                if let through = stop.through {
                    guard through > stop.key.base, through <= stored.head else { throw Problem.invalid }
                }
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
        // Even a rejected paste invalidates an in-flight button press.
        revision = UUID()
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
    public func recover(from access: ReadingAccess) throws -> Bool {
        guard isCurrent(access), access.canEdit, access.editor == revision, canRestore else { return false }
        try recover()
        return true
    }
    public func recover() throws {
        guard canRestore, let original = state.original else { throw Problem.blocked }
        var next = state
        next.original = nil
        next.draft = original
        try commit(next)
        revision = UUID()
    }
    public func disconnect() {
        revision = UUID()
        projection = UUID()
        reading = nil
        request = nil
        boundary = nil
        visible = false
        history.removeAll()
        ledger = DesktopLedger()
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
            next.version = 1
            next.silent = nil
            next.original = draft
            next.draft = ""
        }
        let q = Query(v: 1, stream: state.stream, request: UUID(), action: action, after: history.count,
                      lookup: action == .claim ? nil : next.key, text: action == .submit ? draft : nil)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        let bytes = try encoder.encode(q)
        if action == .submit {
            let replacingInterruption = interruptionRow
            try commit(next)
            revision = UUID()
            // A legacy interruption label depends on the saved lookup. The
            // next response may be a rejection without a single new row.
            if let replacingInterruption { refreshReading(from: replacingInterruption) }
        }
        request = q
        return bytes
    }

    public func receive(_ bytes: Data) throws {
        do { try apply(JSONDecoder().decode(Page.self, from: bytes)) }
        catch { disconnect(); throw error }
    }

    private func completedTurn(_ page: Page, base: Int) throws -> DesktopLedger.Ending {
        if page.settledThrough != nil {
            guard let ending = ledger.endings[base + 1], ending != .interrupted else { throw Problem.invalid }
            return ending
        }
        // Older managers have receipts but no structured effects. The answer
        // must belong to this owner, not a later turn on the same stream.
        let start = base + 1
        let suffix = (history.dropFirst(start) + page.rows.dropFirst(max(0, start - history.count)))
            .prefix { $0.kind != .owner }
        if suffix.count == 1, let row = suffix.first, row.kind == .notice,
           row.body == DesktopLedger.emptyStop { return .noReply }
        var tail = DesktopLedger.ReplyTail.none
        for row in suffix {
            guard row.kind != .notice || row.body == DesktopLedger.compacting || row.body == DesktopLedger.compacted
            else { throw Problem.invalid }
            tail.observe(row)
        }
        guard tail == .answer else { throw Problem.invalid }
        return .reply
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
        let reset = reading == nil || state.epoch != p.epoch
        let changed = reset || !p.rows.isEmpty || status != p.status || ledger.watermark != p.settledThrough
        let openTurn = ledger.openTurn
        let held = status == .held && !behind
        let priorStop = interruptionRow
        try ledger.apply(p.rows, after: q.after, head: p.head, through: p.settledThrough,
                         status: p.status, snapshot: snapshot != nil)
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
                  r.base >= 0, r.base == key.base, r.digest == key.digest, r.status != .unknown,
                  r.status == .rejected || p.head > r.base,
                  r.status != .accepted || p.status == .running || p.status == .held,
                  !(r.status == .rejected && state.outcome == .accepted) else { throw Problem.invalid }
            let cursor = history.count + p.rows.count
            if let previous = state.admitting {
                guard r.status != .rejected, (p.settledThrough ?? -1) >= (previous.through ?? -1)
                else { throw Problem.invalid }
                next.admitting = nil
            }
            if let previous = state.completing {
                guard r.status == .completed, (p.settledThrough ?? 0) >= (previous.through ?? 0) else { throw Problem.invalid }
            }
            if r.status != .rejected {
                if let through = p.settledThrough {
                    guard (r.status != .accepted) == (r.base < through) else { throw Problem.invalid }
                }
                // Interruptions recheck the entire prefix at their pinned end below.
                if r.status != .interrupted && r.base < cursor {
                    let owner = r.base < history.count ? history[r.base] : p.rows[r.base - history.count]
                    guard owner.kind == .owner, p.settledThrough == nil || owner.evidence?.outcome == .admitted,
                          replayDigest(Data(owner.body.utf8)) == r.digest else { throw Problem.invalid }
                }
            }
            if r.status == .interrupted {
                guard q.action == .read, let end = r.end, key.epoch > 0, key.epoch < p.epoch,
                      end >= history.count, end <= p.head, !p.composing else { throw Problem.invalid }
                let stop = Interruption(key: key, end: end, through: p.settledThrough, phase: r.phase)
                guard stop.validExtent else { throw Problem.invalid }
                if let prior = state.checking {
                    guard prior.key == key, prior.end == end, prior.phase == r.phase,
                          (p.settledThrough ?? 0) >= (prior.through ?? 0)
                    else { throw Problem.invalid }
                }
                // A previous release must not ignore a partial verification
                // or retire a typed interruption using only legacy rows.
                next.version = stop.bookmarkVersion ?? (p.settledThrough == nil ? 2 : 3)
                next.checking = stop
            } else {
                guard r.end == nil, r.phase == nil, state.checking == nil else { throw Problem.invalid }
                if r.status == .accepted && cursor <= r.base && state.outcome == .unknown {
                    // The lookup arrived before the owner row. Pin it without
                    // discarding the original or allowing rejection on restart.
                    // Older readers must stop until this check is resolved.
                    next.version = 6
                    next.admitting = ReceiptCheck(through: p.settledThrough)
                } else if r.status == .completed && cursor < p.head {
                    // Preserve the lookup, original and second draft until
                    // the owner row and the whole turn are accounted for.
                    next.version = 3
                    next.completing = ReceiptCheck(through: p.settledThrough)
                } else {
                    if r.status == .completed {
                        let ending = try completedTurn(p, base: r.base)
                        next.silent = ending == .noReply ? true : nil
                    }
                    next.version = 1
                    next.completing = nil
                    next.outcome = r.status
                    if r.status != .accepted { next.key = nil }
                    if r.status != .rejected { next.original = nil }
                }
            }
        } else if state.checking != nil || state.admitting != nil || state.completing != nil ||
                    (q.lookup != nil && state.outcome == .accepted) { throw Problem.invalid }
        // A receipt alone must not retire the pending draft. Verify the actual
        // owner bytes and terminal notice, even across a multipage reconnect.
        if let stop = next.checking ?? state.interruption, history.count <= stop.end,
           history.count + p.rows.count >= stop.end,
           history.count < stop.end || !p.rows.isEmpty || next.checking != nil {
            let rows = history + p.rows
            let owner = rows[stop.key.base], notice = rows[stop.end - 1]
            let activity = rows[(stop.key.base + 1)..<(stop.end - 1)]
            guard owner.kind == .owner, replayDigest(Data(owner.body.utf8)) == stop.key.digest,
                  notice.kind == .notice else { throw Problem.invalid }
            switch stop.phase {
            case "compaction":
                guard p.settledThrough == nil, activity.count == 1, activity.first?.kind == .notice,
                      activity.first?.body == DesktopLedger.compacting, notice.body == DesktopLedger.compactionStop
                else { throw Problem.invalid }
            case "dispatch":
                guard p.settledThrough == nil, activity.isEmpty, notice.body == DesktopLedger.dispatchStop
                else { throw Problem.invalid }
            case nil:
                guard activity.allSatisfy({ $0.kind == .tool || $0.kind == .answer ||
                          ($0.kind == .notice && DesktopLedger.allowedNotices.contains($0.body)) }),
                      activity.filter({ $0.kind == .tool }).count >= 2,
                      notice.body == DesktopLedger.interruption,
                      (p.settledThrough ?? 0) >= (stop.through ?? 0),
                      p.settledThrough == nil || (notice.evidence?.outcome == .interrupted &&
                          notice.evidence?.turn == owner.seq && ledger.endings[owner.seq] == .interrupted)
                else { throw Problem.invalid }
            default: throw Problem.invalid
            }
            // A page cut at any interruption notice can hide more activity
            // in the same turn. Keep the lookup until the boundary is known.
            if rows.count > stop.end, rows[stop.end].kind != .owner { throw Problem.invalid }
            if p.head == stop.end || rows.count > stop.end {
                next.key = nil
                next.original = nil
                next.outcome = nil
                next.interruption = stop
                next.version = stop.bookmarkVersion ?? 1
                next.checking = nil
            }
        }
        next.epoch = p.epoch
        next.head = p.head
        if snapshot != nil && history.count + p.rows.count < p.head {
            if boundary == nil { boundary = p.head }
            history.append(contentsOf: p.rows)
            request = nil
            return
        }
        if state.head != p.head || state.epoch != p.epoch || state.outcome != next.outcome || state.admitting != next.admitting ||
            state.checking != next.checking || state.completing != next.completing { try commit(next) }
        history.append(contentsOf: p.rows)
        if boundary == nil { boundary = p.head }
        visible = history.count >= (boundary ?? p.head)
        status = p.status
        // Progress belongs to the live head. The first visible page may
        // still end before another writer's new turn.
        progress = visible && !behind ? p.progress : ""
        // Settlement and controller loss can change the same rows in place.
        // Progress-only polls and keystrokes reuse the authorized projection.
        if visible && (changed || priorStop != interruptionRow) {
            var first = reset ? 1 : q.after + 1
            if let openTurn, ledger.endings[openTurn] != nil || held != (status == .held && !behind) ||
                p.rows.contains(where: { ($0.evidence?.call ?? Int.max) <= q.after }) {
                first = min(first, openTurn)
            }
            if priorStop != interruptionRow {
                first = min(first, priorStop ?? first, interruptionRow ?? first)
            }
            refreshReading(from: first)
        }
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
        private var settledThrough: Int?
        private var rows = [
            DesktopRow(seq: 1, kind: .owner, body: "Can we keep reading while a check runs?"),
            DesktopRow(seq: 2, kind: .answer, body: """
                ## Development preview
                Yes. Send a fictional message with **⌘Return**. A simulated check runs while you type a second draft.

                Try **Disconnect** during the check. When the window reconnects, look for the result and your draft.
                """)
        ]
        public init(simulatedReceipts: Bool = false) { settledThrough = simulatedReceipts ? 0 : nil }
        public func disconnect() { writer = false }
        public func exchange(_ bytes: Data) throws -> Data {
            let query = try JSONDecoder().decode(Query.self, from: bytes)
            guard query.stream == stream, query.after <= rows.count else { throw Problem.invalid }
            if query.action == .claim { writer = true }
            if query.action == .submit {
                guard writer, let key = query.lookup, let text = query.text,
                      step == 0, key.base == rows.count else { throw Problem.invalid }
                writer = false
                receipt = Receipt(id: key.id, epoch: key.epoch, base: key.base, digest: key.digest, status: .accepted)
                let turn = key.base + 1
                let admitted = DesktopEvidence(turn: turn, outcome: .admitted)
                let reserved = DesktopEvidence(turn: turn, call: turn + 1, tool: .bash, outcome: .reserved)
                rows.append(DesktopRow(seq: turn, kind: .owner, body: text,
                                       evidence: settledThrough == nil ? nil : admitted))
                rows.append(DesktopRow(seq: turn + 1, kind: .tool, body: "Sample check · started",
                                       evidence: settledThrough == nil ? nil : reserved))
                step = 20
            } else if step > 0, let previous = receipt {
                step -= 1
                if step == 0 {
                    let turn = previous.base + 1
                    let passed = DesktopEvidence(turn: turn, call: turn + 1, tool: .bash, outcome: .testsPassed,
                        counts: .init(tests: 3, pass: 3, fail: 0, skipped: 0, durationMs: 42, scope: .noPtyOrPeer))
                    if settledThrough != nil { settledThrough = turn }
                    rows.append(DesktopRow(seq: rows.count + 1, kind: .tool, body: "Sample check · finished",
                                           evidence: settledThrough == nil ? nil : passed))
                    rows.append(DesktopRow(seq: rows.count + 1, kind: .answer,
                        body: "**Sample check passed.** This is a simulated reply. No files were touched."))
                    receipt = Receipt(id: previous.id, epoch: previous.epoch, base: previous.base,
                                      digest: previous.digest, status: .completed)
                }
            }
            let result = Page(v: 1, stream: stream, request: query.request, epoch: 1, head: rows.count,
                              receipt: query.lookup?.id == receipt?.id ? receipt : nil,
                              rows: Array(rows.dropFirst(query.after).prefix(96)),
                              status: step == 0 ? .idle : .running, composing: writer, mayClaim: !writer && step == 0,
                              progress: step == 0 ? "" : "Checking sample \(21 - step) of 20…",
                              settledThrough: settledThrough)
            return try JSONEncoder().encode(result)
        }
    }
}
