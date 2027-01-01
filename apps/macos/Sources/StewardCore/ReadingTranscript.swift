import Foundation

/// A presentation of *already authorized* events, not a validator, journal or
/// transcript parser. Only a host with an explicit fact should supply evidence.
/// Keep this value in memory for the lifetime of the visible projection only.
public struct ReadingTranscript {
    public enum Role: Equatable { case owner, answer, notice, tool, proposal }
    public enum Turn: Equatable { case pending, admitted, running, completed, interrupted, unresolved, emptyStop }
    public enum Tool: String { case read, search, list, find, edit, write, check }
    public enum Waiting: Equatable { case pending, unresolved }
    public enum Outcome: Equatable {
        case changed, unchanged, recorded, refused, runnerSucceeded, testsPassed, testsFailed, syntaxPassed, syntaxFailed
    }
    public enum Evidence: Equatable {
        case turn(Turn)
        case reserved(Tool, Waiting)
        case result(call: Int, tool: Tool, outcome: Outcome, detail: String)
    }

    public struct Entry: Identifiable, Equatable {
        public let id: Int
        public let role: Role
        public let source: String
        public let evidence: Evidence?
        public let time, title, speaker: String
        public let provisional: Bool
        public let eventLabel: String?
        public let blocks: [Block]?

        public init(_ id: Int, _ role: Role, _ source: String, evidence: Evidence? = nil,
                    time: String = "", title: String = "", speaker: String = "",
                    provisional: Bool = false, blocks: [Block]? = nil, lab: Bool = false) {
            self.id = id
            // Keep the explicit stop's position, not a synthetic second event.
            self.role = !provisional && role == .answer && source.isEmpty && evidence == .turn(.emptyStop)
                ? .notice : role
            self.source = source
            self.evidence = evidence
            self.time = time
            self.title = title
            self.speaker = speaker
            self.provisional = provisional
            eventLabel = self.role == .answer || self.role == .tool
                ? (provisional ? "Provisional" : (lab ? "Final" : nil)) : nil
            self.blocks = blocks
        }

        public func currentSource(using resolve: (Entry) -> String?) -> String? {
            guard let text = resolve(self), text.utf8.elementsEqual(source.utf8) else { return nil }
            return text
        }
    }

    public struct Status: Equatable {
        public enum Tone: Equatable { case neutral, pending, attention, success, failure }
        public let title, detail: String
        public let tone: Tone
        public var needsAttention: Bool { tone == .attention || tone == .failure }

        fileprivate init(_ title: String, _ tone: Tone, _ detail: String) {
            self.title = title
            self.tone = tone
            self.detail = detail
        }
    }

    public struct Row: Identifiable {
        public let entry: Entry
        public let result: Entry?
        public let status: Status?
        public var id: Int { entry.id }
        public var isActivity: Bool { status != nil || entry.role == .notice }

        public func isCurrent(using resolve: (Entry) -> String?) -> Bool {
            guard entry.currentSource(using: resolve) != nil else { return false }
            guard let result else { return true }
            return result.currentSource(using: resolve) != nil
        }
    }

    public let entries: [Entry]
    public let rows, execution, attention: [Row]
    private let offsets: [Int: Int]
    private let links: [Int: Int]

    /// Positions are positive, strictly increasing, not necessarily contiguous.
    /// Reject ambiguous identities rather than handing duplicate IDs to SwiftUI.
    public init(_ entries: [Entry]) {
        var previous = 0
        var reservations: [Int: Tool] = [:]
        var pairs: [Int: Entry] = [:]
        var disputed: Set<Int> = []
        var ordered = true
        for entry in entries {
            guard entry.id > previous else { ordered = false; break }
            previous = entry.id
            if entry.role == .owner { reservations.removeAll(keepingCapacity: true) }
            guard entry.role == .tool, !entry.provisional else { continue }
            switch entry.evidence {
            case let .reserved(tool, _)?: reservations[entry.id] = tool
            case let .result(call, tool, outcome, _)?:
                guard let reserved = reservations[call] else { continue }
                guard reserved == tool, pairs[call] == nil, Self.supports(outcome, for: tool) else {
                    disputed.insert(call)
                    continue
                }
                pairs[call] = entry
            default: break
            }
        }
        for call in disputed { pairs.removeValue(forKey: call) }
        let hiddenHalves = Set(pairs.values.map(\.id))
        var rows: [Row] = [], offsets: [Int: Int] = [:]
        var owners: [Int: Int] = [:], first: [Int: Int] = [:], issue: [Int: Int] = [:]
        var owner: Int?
        let visible = ordered ? entries : []
        self.entries = visible
        for entry in visible where !hiddenHalves.contains(entry.id) {
            let result = pairs[entry.id]
            let row = Row(entry: entry, result: result, status: Self.status(entry, result))
            offsets[entry.id] = rows.count
            if let result { offsets[result.id] = rows.count }
            rows.append(row)
            if entry.role == .owner { owner = entry.id }
            if let owner {
                owners[entry.id] = owner
                if entry.role == .tool {
                    if first[owner] == nil { first[owner] = entry.id }
                    if row.status?.needsAttention == true, issue[owner] == nil { issue[owner] = entry.id }
                }
            }
        }
        self.rows = rows
        self.offsets = offsets
        execution = rows.filter(\.isActivity)
        attention = rows.filter { $0.status?.needsAttention == true }
        links = owners.mapValues { issue[$0] ?? first[$0] ?? $0 }
    }

    public func row(at position: Int) -> Row? { offsets[position].map { rows[$0] } }

    public func receipt(for position: Int) -> Row? {
        guard let row = row(at: position) else { return nil }
        if row.isActivity { return row }
        guard let id = links[row.id], let linked = self.row(at: id), linked.isActivity else { return nil }
        return linked
    }

    public func step(from position: Int?, by amount: Int) -> Int? {
        guard !rows.isEmpty else { return nil }
        let index = position.flatMap { offsets[$0] } ?? 0
        return rows[index + min(rows.count - 1 - index, max(-index, amount))].id
    }

    private static func supports(_ outcome: Outcome, for tool: Tool) -> Bool {
        switch outcome {
        case .changed, .unchanged: return tool == .edit || tool == .write
        case .runnerSucceeded, .testsPassed, .testsFailed, .syntaxPassed, .syntaxFailed: return tool == .check
        case .recorded, .refused: return true
        }
    }

    // No text matching, completion-based success or implicit empty stops.
    private static func status(_ entry: Entry, _ result: Entry?) -> Status? {
        if entry.role == .tool {
            if entry.provisional { return Status("Provisional activity", .pending, "No verified outcome") }
            guard case let .reserved(tool, waiting)? = entry.evidence else {
                return Status("Tool history · no receipt", .neutral, "No verified outcome")
            }
            let name = tool.rawValue.capitalized
            guard let result, case let .result(_, _, outcome, detail)? = result.evidence else {
                return waiting == .unresolved
                    ? Status("\(name) unresolved", .attention, "No result · do not retry")
                    : Status("\(name) reserved", .pending, "Awaiting a result")
            }
            switch outcome {
            case .recorded: return Status("\(name) result recorded", .neutral, detail)
            case .changed: return Status("\(name) verified", .success, detail)
            case .unchanged: return Status("\(name) · no change", .neutral, detail)
            case .refused: return Status("Policy refusal · no action", .attention, detail)
            case .runnerSucceeded: return Status("Runner exited successfully · test counts unavailable", .neutral, detail)
            case .testsPassed: return Status("Isolated tests passed", .success, detail)
            case .testsFailed: return Status("Isolated tests failed", .failure, detail)
            case .syntaxPassed: return Status("Syntax check passed", .success, detail)
            case .syntaxFailed: return Status("Syntax check failed", .failure, detail)
            }
        }
        guard !entry.provisional, case let .turn(turn)? = entry.evidence,
              entry.role == .owner || (turn == .emptyStop && entry.role == .notice)
        else { return nil }
        switch turn {
        case .pending: return Status("Submission pending", .pending, "Admission not confirmed · do not resend")
        case .admitted: return Status("Message admitted", .pending, "Awaiting conversation completion")
        case .running: return Status("Turn running", .pending, "Execution outcomes appear separately")
        case .completed: return Status("Conversation completed", .neutral, "Not an execution outcome")
        case .interrupted: return Status("Message interrupted", .attention, "Applies to this message only · do not resend")
        case .unresolved: return Status("Admitted · outcome unresolved", .attention, "No confirmed completion · do not resend")
        case .emptyStop: return Status("Stopped without a reply", .neutral, "Explicit stop · not an execution outcome")
        }
    }
}

/// Pane-local, ephemeral positions only. Inspecting an invocation is a detour,
/// not a write to the reader's bookmark. The execution pane never follows scroll.
public struct ReadingLocation {
    public enum Destination: Equatable { case row(Int), tail }
    public enum ScrollOrigin { case layout, programmatic, user }
    public struct Visit: Equatable {
        public let position: Int
        fileprivate let number: UInt64
    }

    public private(set) var reading: Int?
    public private(set) var execution: Int?
    public private(set) var following = false
    public private(set) var inspectionVisit: Visit?
    public private(set) var receiptVisit: Visit?
    private var number: UInt64 = 0
    private var awaiting: Int?
    public var inspection: Int? { inspectionVisit?.position }
    public var target: Int? { inspection ?? reading }
    public var destination: Destination? {
        if let target { return .row(target) }
        return following ? .tail : nil
    }

    public init() {}

    public init(anchor: Int?, in feed: ReadingTranscript, followLatest: Bool? = nil) {
        if let anchor, anchor > 0 { navigate(to: anchor, in: feed) }
        else if let followLatest { following = followLatest }
        else { reading = feed.rows.first?.id }
    }

    public mutating func pause(in feed: ReadingTranscript) {
        guard following else { return }
        following = false
        reading = feed.rows.last?.id
    }

    public mutating func jumpToLatest() {
        resume()
        reading = nil
        awaiting = nil
        following = true
    }

    // Progress is an invalidation, never an event or a stored string. A page
    // may also supply a missing anchor or fold an alias into an existing row.
    public mutating func contentChanged(in projection: ReadingTranscript?) -> Destination? {
        guard let feed = projection else { self = ReadingLocation(); return nil }
        let previous = target
        if let reading {
            if reading > (feed.entries.last?.id ?? 0) { awaiting = reading }
            self.reading = feed.row(at: reading)?.id
        }
        restore(in: feed)
        // A replay can fold a previously separate result into its reservation.
        // Keep the execution cursor, not visits to a now-hidden result half.
        func activity(_ position: Int) -> Int? {
            guard let row = feed.row(at: position), row.isActivity else { return nil }
            return row.id
        }
        execution = execution.flatMap(activity)
        if let id = receiptVisit?.position, activity(id) != id { receiptVisit = nil }
        if let inspection, activity(inspection) != inspection { resume() }
        return target != previous || (following && inspection == nil) ? destination : nil
    }

    // A saved position can belong to a later replay page, including the
    // result half of a reservation. Never pin the temporary first page over it.
    @discardableResult public mutating func restore(in feed: ReadingTranscript) -> Bool {
        guard let awaiting, let last = feed.entries.last, last.id >= awaiting else { return false }
        self.awaiting = nil
        reading = feed.row(at: awaiting)?.id
        return reading != nil
    }

    public mutating func navigate(to position: Int, in feed: ReadingTranscript) {
        resume()
        following = false
        reading = feed.row(at: position)?.id
        // A gap already passed (e.g. a withdrawn event) must not block scrolling.
        awaiting = position > (feed.entries.last?.id ?? 0) ? position : nil
    }

    public mutating func openExecution(in feed: ReadingTranscript) {
        if let execution, feed.row(at: execution)?.isActivity == true { return }
        execution = feed.attention.last?.id ?? feed.execution.last?.id
    }

    // Stack-local frames use reading order IDs. A gap, a clipped edge or
    // transient progress is not a row.
    public static func leadingRow(_ frames: [Int: CGRect], visible: CGRect) -> Int? {
        func bounds(_ rect: CGRect) -> (left: CGFloat, top: CGFloat, right: CGFloat, bottom: CGFloat)? {
            let x = rect.origin.x, y = rect.origin.y
            let right = x + rect.size.width, bottom = y + rect.size.height
            guard x.isFinite, y.isFinite, right.isFinite, bottom.isFinite,
                  x < right, y < bottom else { return nil }
            return (x, y, right, bottom)
        }

        guard let viewport = bounds(visible) else { return nil }
        return frames.lazy.filter { entry in
            guard let row = bounds(entry.value) else { return false }
            return row.left < viewport.right && viewport.left < row.right &&
                   row.top < viewport.bottom && viewport.top < row.bottom
        }.map { $0.key }.min()
    }

    // Synchronous positioning within an already-authorized projection.
    public mutating func scrollExecution(to position: Int, in feed: ReadingTranscript) {
        guard let activity = feed.row(at: position), activity.isActivity else { return }
        execution = activity.id
    }

    // A callback can outlive its reader. Resolve both halves before moving.
    public mutating func scrollExecution(to position: Int, in feed: ReadingTranscript,
                                         resolve: (ReadingTranscript.Entry) -> String?) {
        guard let row = feed.row(at: position), row.id != execution, row.isCurrent(using: resolve) else { return }
        scrollExecution(to: row.id, in: feed)
    }

    public mutating func showReceipt(for position: Int, in feed: ReadingTranscript,
                                     resolve: (ReadingTranscript.Entry) -> String?) {
        guard let source = feed.row(at: position), source.isCurrent(using: resolve),
              let row = feed.receipt(for: position), row.id == source.id || row.isCurrent(using: resolve) else { return }
        number &+= 1
        execution = row.id
        receiptVisit = Visit(position: row.id, number: number)
    }

    public mutating func nextIssue(in feed: ReadingTranscript, resolve: (ReadingTranscript.Entry) -> String?) {
        let issues = feed.attention
        guard !issues.isEmpty else { return }
        let next = issues.firstIndex { $0.id == receiptVisit?.position }.map { ($0 + 1) % issues.count }
        showReceipt(for: issues[next ?? issues.count - 1].id, in: feed, resolve: resolve)
    }

    public mutating func inspect(_ position: Int, in feed: ReadingTranscript,
                                 resolve: (ReadingTranscript.Entry) -> String?) {
        guard let row = feed.row(at: position), row.isActivity, row.isCurrent(using: resolve) else { return }
        number &+= 1
        inspectionVisit = Visit(position: row.id, number: number)
    }

    // Only explicit input can produce an entry to pin. In particular a short
    // row aligned at the bottom need not be the first visible row.
    public mutating func observe(_ position: Int, origin: ScrollOrigin, in feed: ReadingTranscript,
                                 resolve: (ReadingTranscript.Entry) -> String?) -> ReadingTranscript.Entry? {
        guard origin == .user, inspection == nil, let row = feed.row(at: position),
              row.id != reading, row.isCurrent(using: resolve) else { return nil }
        navigate(to: row.id, in: feed)
        return row.entry
    }

    public mutating func step(by amount: Int, in feed: ReadingTranscript,
                              resolve: (ReadingTranscript.Entry) -> String?) -> ReadingTranscript.Entry? {
        let start = target ?? (following ? feed.rows.last?.id : nil)
        guard let id = feed.step(from: start, by: amount), let row = feed.row(at: id),
              row.isCurrent(using: resolve) else { return nil }
        navigate(to: id, in: feed)
        return row.entry
    }

    public mutating func resume() { inspectionVisit = nil }
    public mutating func changeMode(_ mode: Mode) { if mode == .chat { resume() } }
}

/// A manual collapse applies to this visit, not the next click on the same
/// link. A changed outcome also gets its own initial disclosure policy.
public struct ReadingDisclosure {
    private var choice: (visit: ReadingLocation.Visit?, tone: ReadingTranscript.Status.Tone?, open: Bool)?
    public init() {}

    public func isOpen(_ row: ReadingTranscript.Row, visit: ReadingLocation.Visit?, terminal: Bool) -> Bool {
        if let choice, choice.visit == visit, choice.tone == row.status?.tone { return choice.open }
        if visit?.position == row.id || row.status?.needsAttention == true { return true }
        return terminal && row.result == nil && row.status?.tone != .success
    }

    public mutating func set(_ open: Bool, for row: ReadingTranscript.Row, visit: ReadingLocation.Visit?,
                             resolve: (ReadingTranscript.Entry) -> String?) {
        guard row.isCurrent(using: resolve) else { return }
        choice = (visit, row.status?.tone, open)
    }
}

/// Persist only the requested fraction, never the temporary clamp during resize.
public enum ReadingSplit {
    public static let initial = 0.65
    public static let divider: CGFloat = 12
    public static func left(width: CGFloat, fraction: Double) -> CGFloat {
        let available = max(0, width - divider)
        let minimum = min(406, available * 406 / 654)
        let maximum = max(minimum, available - 248)
        return min(maximum, max(minimum, available * CGFloat(fraction.isFinite ? fraction : initial)))
    }
    public static func fraction(width: CGFloat, left: CGFloat) -> Double {
        guard width > divider else { return initial }
        return Double(self.left(width: width, fraction: Double(left / (width - divider))) / (width - divider))
    }
}
