import Foundation

// Optional v1 extension. The immutable row positions belong to the enclosing
// authenticated stream. Never parse transcript text or progress as a receipt.
struct DesktopEvidence: Codable, Equatable {
    enum Tool: String, Codable { case read, grep, find, ls, edit, write, bash }
    enum Outcome: String, Codable {
        case admitted, noReply, interrupted, reserved, declined, recorded, changed, unchanged
        case testsPassed, testsFailed, runnerSucceeded, syntaxPassed, syntaxFailed
    }
    struct Counts: Codable, Equatable {
        enum Scope: String, Codable { case noPty, noPtyOrPeer }
        let tests, pass, fail, skipped: Int
        let durationMs: Double
        let scope: Scope

        var valid: Bool {
            [tests, pass, fail, skipped].allSatisfy { (0...1_000_000).contains($0) } &&
                tests == pass + fail + skipped && (0...86_400_000).contains(durationMs)
        }
        var summary: String {
            let exclusions = scope == .noPty ? "PTY excluded" : "PTY and peer checks excluded"
            return "\(tests) tests · \(pass) passed · \(fail) failed · \(skipped) skipped · \(Int(durationMs.rounded())) ms · \(exclusions)"
        }
    }
    let turn: Int
    var call: Int?
    var tool: Tool?
    let outcome: Outcome
    var counts: Counts?
    var line: Int?

    var valid: Bool {
        if let counts {
            guard (outcome == .testsPassed || outcome == .testsFailed) && counts.valid,
                  (outcome == .testsPassed) == (counts.fail == 0) else { return false }
        }
        if outcome == .syntaxFailed {
            guard let line, (1...1_048_577).contains(line) else { return false }
        } else if line != nil { return false }
        switch outcome {
        case .admitted, .noReply, .interrupted: return tool == nil && call == nil
        case .reserved, .declined: return tool != nil
        case .recorded: return tool != nil && tool != .edit && tool != .write
        case .changed, .unchanged: return tool == .edit || tool == .write
        case .testsPassed: return tool == .bash && (counts?.pass ?? 0) > 0
        case .testsFailed, .runnerSucceeded, .syntaxPassed, .syntaxFailed: return tool == .bash
        }
    }
}

// Rebuilt from zero on each connection, never written to the draft bookmark.
// Both halves stay in the raw transcript. The presentation resolves one item
// at the original reservation position, even across a page or a reconnect.
struct DesktopLedger {
    static let emptyStop = "Model stopped without a text reply."
    static let interruption = "Interrupted before a final reply. Recorded tool activity is preserved. The last model request is unconfirmed. Do not resend."
    static let compactionStop = "Interrupted during compaction. No summary was saved and no tools ran. The model request is unconfirmed. Do not resend."
    static let dispatchStop = "Interrupted before model dispatch. No model request was sent and no tools ran. Do not resend."
    static let compacting = "Compacting context"
    static let compacted = "Context compacted"
    static let allowedNotices = [compacting, compacted, "Interrupted · inspect before continuing",
                                 "Model stopped · inspect before continuing", "Quota stop · inspect before continuing"]

    // The producer can finish compacting after its final answer. Only a
    // complete start/end pair can preserve that answer across a page cut.
    // Any tool makes an earlier answer interim, even if the tool succeeded.
    enum ReplyTail {
        case none, answer, compactingAfterAnswer

        mutating func observe(_ row: DesktopRow) {
            switch row.kind {
            case .answer where !row.body.isEmpty: self = .answer
            case .notice where self == .answer && row.body == DesktopLedger.compacting:
                self = .compactingAfterAnswer
            case .notice where self == .compactingAfterAnswer && row.body == DesktopLedger.compacted:
                self = .answer
            default: self = .none
            }
        }
    }
    enum Ending { case reply, noReply, interrupted }
    private(set) var endings: [Int: Ending] = [:]
    private(set) var watermark: Int?
    private var turn = 0
    private var tail = ReplyTail.none
    private var checkedTool = false
    private var validPrefix = true
    private var notice: Ending?
    private var reservation: DesktopEvidence?
    private var previousTurn = 0
    private var results: [Int: Int] = [:]

    // Only the open turn can acquire a new result, ending or held marker.
    // Capture this before consuming a page, which can start another turn.
    var openTurn: Int? { turn > 0 && endings[turn] == nil ? turn : nil }

    // A terminal watermark says the manager has a proof. Do not label the
    // turn until we also know its extent and have accounted for every call.
    private mutating func settle(through: Int) throws {
        guard turn != 0 else { return }
        guard turn <= through, reservation == nil, tail == .answer || notice != nil else {
            throw DesktopSession.Problem.invalid
        }
        endings[turn] = notice ?? .reply
    }

    mutating func apply(_ rows: [DesktopRow], after: Int, head: Int, through: Int?,
                        status: DesktopSession.Status, snapshot: Bool) throws {
        guard let through else {
            guard watermark == nil && rows.allSatisfy({ $0.evidence == nil }) else { throw DesktopSession.Problem.invalid }
            return
        }
        guard !snapshot, after == 0 || watermark != nil, through >= (watermark ?? 0), through <= head else {
            throw DesktopSession.Problem.invalid
        }
        for row in rows {
            if endings[turn] != nil || notice != nil || row.seq == through || row.seq == watermark {
                guard row.evidence?.outcome == .admitted else { throw DesktopSession.Problem.invalid }
            }
            guard let fact = row.evidence else {
                // Pre-handoff rows (including historical tool results) have no
                // operation. A managed turn cannot silently lose its evidence.
                guard turn == 0 || (row.kind != .owner && row.kind != .tool) else { throw DesktopSession.Problem.invalid }
                if turn != 0 && row.kind == .answer {
                    guard !row.body.isEmpty else { throw DesktopSession.Problem.invalid }
                }
                if turn != 0 && row.kind == .notice {
                    guard row.body != Self.emptyStop, row.body != Self.interruption,
                          row.body != Self.compactionStop, row.body != Self.dispatchStop else { throw DesktopSession.Problem.invalid }
                    if !Self.allowedNotices.contains(row.body) { validPrefix = false }
                }
                if turn != 0 { tail.observe(row) }
                continue
            }
            guard fact.valid else { throw DesktopSession.Problem.invalid }
            if fact.outcome == .admitted {
                guard row.kind == .owner, fact.turn == row.seq else { throw DesktopSession.Problem.invalid }
                try settle(through: through)
                previousTurn = turn
                turn = row.seq
                tail = .none
                checkedTool = false
                validPrefix = true
                notice = nil
            } else if fact.outcome == .interrupted || fact.outcome == .noReply {
                guard row.kind == .notice, fact.turn == turn, turn > 0, reservation == nil else {
                    throw DesktopSession.Problem.invalid
                }
                if fact.outcome == .interrupted {
                    guard checkedTool, validPrefix, row.body == Self.interruption else { throw DesktopSession.Problem.invalid }
                    notice = .interrupted
                    try settle(through: through)
                } else {
                    guard row.seq == turn + 1, row.body == Self.emptyStop else { throw DesktopSession.Problem.invalid }
                    notice = .noReply
                }
            } else {
                guard row.kind == .tool, turn > 0, fact.turn == turn, let call = fact.call else {
                    throw DesktopSession.Problem.invalid
                }
                tail = .none
                if fact.outcome == .reserved {
                    guard call == row.seq && reservation == nil else { throw DesktopSession.Problem.invalid }
                    reservation = fact
                } else {
                    guard let pending = reservation, pending.call == call, pending.tool == fact.tool else {
                        throw DesktopSession.Problem.invalid
                    }
                    results[call] = row.seq
                    checkedTool = true
                    reservation = nil
                }
            }
        }
        let cursor = after + rows.count
        guard through > cursor || through == turn || through == previousTurn else { throw DesktopSession.Problem.invalid }
        if cursor == head {
            if turn > through {
                guard status == .running || status == .held else { throw DesktopSession.Problem.invalid }
            } else {
                guard status != .running else { throw DesktopSession.Problem.invalid }
                try settle(through: through)
            }
        }
        watermark = through
    }

    func activity(_ row: DesktopRow, history: [DesktopRow], held: Bool) -> DesktopActivity? {
        guard let fact = row.evidence else { return nil }
        if fact.outcome == .admitted {
            switch endings[row.seq] {
            case .interrupted:
                return DesktopActivity("Interrupted · do not resend", "Turn #\(row.seq) · final request unconfirmed", .attention)
            case .noReply:
                return DesktopActivity("Stopped without a text reply", "Turn #\(row.seq) · no answer", .neutral)
            case .reply:
                return DesktopActivity("Conversation completed", "Turn #\(row.seq) · not a tool result", .neutral)
            case nil:
                return held ? DesktopActivity("Turn unresolved", "Admitted · do not resend", .attention)
                            : DesktopActivity("Turn admitted", "Awaiting conversation completion", .pending)
            }
        }
        guard fact.outcome == .reserved, let tool = fact.tool else { return nil }
        let name = tool == .bash ? "Check" : tool.rawValue.capitalized
        let source = "Broker · turn #\(fact.turn)"
        guard let result = results[row.seq], let record = history[result - 1].evidence else {
            return held ? DesktopActivity("\(name) unresolved", "\(source) · no result · do not retry", .attention)
                        : DesktopActivity("\(name) reserved", "\(source) · awaiting result", .pending)
        }
        let detail = "\(source) · receipt #\(result)"
        switch record.outcome {
        case .changed: return DesktopActivity("\(name) verified", detail, .success)
        case .unchanged: return DesktopActivity("\(name) · no change", detail, .neutral)
        case .declined: return DesktopActivity("Policy refusal · no action", "\(tool.rawValue) · \(detail)", .attention)
        case .recorded: return DesktopActivity("\(name) result recorded", detail, .neutral)
        case .syntaxPassed: return DesktopActivity("Syntax check passed", detail, .success)
        case .syntaxFailed:
            guard let line = record.line else { return nil }
            return DesktopActivity("Syntax check failed", "\(detail) · line \(line)", .failure)
        case .runnerSucceeded:
            return DesktopActivity("Test runner exited successfully", "\(detail)\nIsolated subset · counts unavailable", .neutral)
        case .testsPassed, .testsFailed:
            let passed = record.outcome == .testsPassed
            let summary = record.counts?.summary ?? "Isolated subset · counts unavailable"
            return DesktopActivity(passed ? "Isolated tests passed" : "Isolated tests failed",
                                   "\(detail)\n\(summary)", passed ? .success : .failure)
        case .admitted, .noReply, .interrupted, .reserved: return nil
        }
    }
}

// Adapt the validated broker vocabulary at the client boundary. Literal
// output and answer Markdown never participate in choosing an outcome.
extension DesktopEvidence.Tool {
    var readingTool: ReadingTranscript.Tool {
        switch self {
        case .read: return .read
        case .grep: return .search
        case .find: return .find
        case .ls: return .list
        case .edit: return .edit
        case .write: return .write
        case .bash: return .check
        }
    }
}

extension DesktopEvidence.Outcome {
    var readingResult: ReadingTranscript.Outcome? {
        switch self {
        case .admitted, .noReply, .interrupted, .reserved: return nil
        case .declined: return .refused
        case .recorded: return .recorded
        case .changed: return .changed
        case .unchanged: return .unchanged
        case .syntaxPassed: return .syntaxPassed
        case .syntaxFailed: return .syntaxFailed
        case .testsPassed: return .testsPassed
        case .testsFailed: return .testsFailed
        case .runnerSucceeded: return .runnerSucceeded
        }
    }
}

public struct DesktopActivity: Equatable {
    public enum Tone: Equatable { case neutral, pending, attention, success, failure }
    public let title: String
    public let detail: String
    public let tone: Tone

    init(_ title: String, _ detail: String, _ tone: Tone) {
        self.title = title
        self.detail = detail
        self.tone = tone
    }
}
