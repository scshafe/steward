import Foundation

/// Copy-on-write pages keep a live SwiftUI snapshot from forcing a copy of
/// every historical row on each append. No page retains a previous snapshot.
public struct ReadingPages<Element>: RandomAccessCollection {
    private var pages: [[Element]] = []
    public private(set) var endIndex = 0
    public var startIndex: Int { 0 }
    private static var capacity: Int { 128 }

    public subscript(index: Int) -> Element {
        pages[index / Self.capacity][index % Self.capacity]
    }

    fileprivate mutating func append(_ element: Element) {
        if endIndex % Self.capacity == 0 { pages.append([]) }
        pages[pages.count - 1].append(element)
        endIndex += 1
    }

    fileprivate mutating func truncate(to count: Int) {
        guard count < endIndex else { return }
        let remainder = count % Self.capacity
        let keep = count / Self.capacity + (remainder == 0 ? 0 : 1)
        pages.removeLast(pages.count - keep)
        if remainder != 0 {
            let extra = pages[keep - 1].count - remainder
            pages[keep - 1].removeLast(extra)
        }
        endIndex = count
    }
}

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

    public struct Chapter: Identifiable {
        // Section identities must not collide with integer scroll destinations.
        public struct ID: Hashable { fileprivate let owner: Int? }
        public let owner: Int?
        public var id: ID { ID(owner: owner) }
        public let records: Range<Int> // indices in activities, not inferred operations
    }

    public struct Selection: RandomAccessCollection {
        fileprivate let rows: ReadingPages<Row>
        fileprivate let offsets: ReadingPages<Int>
        public var startIndex: Int { 0 }
        public var endIndex: Int { offsets.count }
        public subscript(index: Int) -> Row { rows[offsets[index]] }
    }

    private struct Position {
        let id, row, turn: Int
    }
    private struct Boundary {
        let event, row, activity, issue, chapter: Int
        var link: Int?
    }
    private var positions = ReadingPages<Position>()
    private var boundaries = ReadingPages<Boundary>()
    private var activityOffsets = ReadingPages<Int>()
    private var issueOffsets = ReadingPages<Int>()
    public private(set) var displayed = ReadingPages<Row>()
    public private(set) var chapters = ReadingPages<Chapter>()
    public private(set) var revision = UUID()
    // Only a pure append preserves the bytes of every existing event.
    public private(set) var contentIdentity = UUID()
    public var eventCount: Int { positions.count }
    public var lastPosition: Int? { positions.last?.id }
    public var activities: Selection { Selection(rows: displayed, offsets: activityOffsets) }
    public var issues: Selection { Selection(rows: displayed, offsets: issueOffsets) }

    // Compatibility snapshots. The reader uses the indexed collections above;
    // never flatten the projection in body, a progress callback or a key press.
    public var entries: [Entry] { positions.map(original) }
    public var rows: [Row] { Array(displayed) }
    public var execution: [Row] { Array(activities) }
    public var attention: [Row] { Array(issues) }

    private func original(_ slot: Position) -> Entry {
        let row = displayed[slot.row]
        if let result = row.result, result.id == slot.id { return result }
        return row.entry
    }

    private func lowerBound(_ id: Int) -> Int {
        var low = 0, high = positions.count
        while low < high {
            let mid = low + (high - low) / 2
            if positions[mid].id < id { low = mid + 1 } else { high = mid }
        }
        return low
    }

    func eventOffset(_ id: Int) -> Int? {
        let index = lowerBound(id)
        return index < positions.count && positions[index].id == id ? index : nil
    }

    private static func ordered(_ entries: [Entry], after previous: Int) -> Bool {
        var last = previous
        for entry in entries {
            guard entry.id > last else { return false }
            last = entry.id
        }
        return true
    }

    /// Positions are positive, strictly increasing, not necessarily contiguous.
    public init(_ entries: [Entry]) {
        if Self.ordered(entries, after: 0) { appendTurns(entries) }
    }

    /// Apply only a newly authorized suffix of the SAME projection. A reset,
    /// withdrawal or change of grant requires discarding this value, not a delta.
    /// A nil result rejects the entire update, including a malformed late page.
    public func updating(_ entries: [Entry], replacingFrom position: Int? = nil) -> Self? {
        if let position, position <= 0 || (entries.first?.id ?? position) < position { return nil }
        let cut = position.map(lowerBound) ?? eventCount
        guard Self.ordered(entries, after: cut == 0 ? 0 : positions[cut - 1].id) else { return nil }
        if cut == eventCount && entries.isEmpty { return self }
        var next = self
        next.revision = UUID()
        if cut < eventCount { next.contentIdentity = UUID() }
        // Plain replies cannot change earlier pairings, links or chapters,
        // even at the end of a very large tool-heavy turn.
        if cut == eventCount, let turn = positions.last?.turn,
           entries.allSatisfy({ $0.role == .answer || $0.role == .proposal }) {
            for entry in entries {
                next.positions.append(Position(id: entry.id, row: next.displayed.count, turn: turn))
                next.displayed.append(Row(entry: entry, result: nil, status: nil))
            }
            return next
        }
        // A late result, contradiction or changed owner can alter pairing and
        // links anywhere in its turn. Never reuse a partially invalidated turn.
        let atBoundary = cut == eventCount || original(positions[cut]).role == .owner
        let startsTurn = entries.isEmpty || entries.first?.role == .owner
        let split: Int
        if cut == 0 { split = 0 }
        else if atBoundary && startsTurn { split = cut == eventCount ? boundaries.count : positions[cut].turn }
        else { split = positions[cut - 1].turn }
        var suffix: [Entry] = []
        if split < boundaries.count {
            let start = boundaries[split]
            suffix = positions[start.event..<cut].map(original)
            next.positions.truncate(to: start.event)
            next.displayed.truncate(to: start.row)
            next.activityOffsets.truncate(to: start.activity)
            next.issueOffsets.truncate(to: start.issue)
            next.chapters.truncate(to: start.chapter)
            next.boundaries.truncate(to: split)
        }
        if suffix.isEmpty { next.appendTurns(entries) }
        else { suffix.append(contentsOf: entries); next.appendTurns(suffix) }
        return next
    }

    private mutating func appendTurns(_ entries: [Entry]) {
        var start = 0
        for index in entries.indices where index > start && entries[index].role == .owner {
            appendTurn(entries[start..<index])
            start = index
        }
        if start < entries.count { appendTurn(entries[start...]) }
    }

    private mutating func appendTurn(_ entries: ArraySlice<Entry>) {
        let owner = entries.first?.role == .owner ? entries.first?.id : nil
        var start = Boundary(event: eventCount, row: displayed.count, activity: activityOffsets.count,
                             issue: issueOffsets.count, chapter: chapters.count)
        var reservations: [Int: Tool] = [:], pairs: [Int: Entry] = [:]
        var disputed: Set<Int> = []
        for entry in entries where entry.role == .tool && !entry.provisional {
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
        var aliases: [Int: Int] = [:]
        var firstTool: Int?, firstIssue: Int?
        for entry in entries {
            let index = displayed.count
            let alias = aliases[entry.id]
            positions.append(Position(id: entry.id, row: alias ?? index, turn: boundaries.count))
            if alias != nil { continue }
            let result = pairs[entry.id]
            if let result { aliases[result.id] = index }
            let row = Row(entry: entry, result: result, status: Self.status(entry, result))
            displayed.append(row)
            if row.isActivity { activityOffsets.append(index) }
            if row.status?.needsAttention == true { issueOffsets.append(index) }
            if entry.role == .tool {
                if firstTool == nil { firstTool = index }
                if firstIssue == nil && row.status?.needsAttention == true { firstIssue = index }
            }
        }
        if owner != nil { start.link = firstIssue ?? firstTool ?? start.row }
        if start.activity < activityOffsets.count {
            chapters.append(Chapter(owner: owner, records: start.activity..<activityOffsets.count))
        }
        boundaries.append(start)
    }

    public func entry(at position: Int) -> Entry? { eventOffset(position).map { original(positions[$0]) } }
    public func row(at position: Int) -> Row? { eventOffset(position).map { displayed[positions[$0].row] } }

    /// A sheet can outlive a page, a receipt correction or the connection.
    /// Carry only coordinates back to the reader and check both halves again.
    public struct Match: Equatable, Identifiable {
        public let id: Int
        fileprivate let revision: UUID
        // Opening the same result twice is two separate navigation gestures.
        private let visit = UUID()

        fileprivate init(_ position: Int, revision: UUID) {
            id = position
            self.revision = revision
        }

        public func resolve(in feed: ReadingTranscript, using source: (Entry) -> String?) -> Row? {
            guard feed.revision == revision, let row = feed.row(at: id), row.id == id,
                  row.isCurrent(using: source) else { return nil }
            return row
        }
    }

    public func match(at position: Int) -> Match? {
        guard let row = row(at: position), !row.entry.provisional, row.result?.provisional != true else { return nil }
        return Match(row.id, revision: revision)
    }

    public enum ActivityFilter: String, CaseIterable {
        case all = "All", edits = "File operations", checks = "Checks", attention = "Attention"

        fileprivate func includes(_ row: Row) -> Bool {
            switch self {
            case .all: return true
            case .attention: return row.status?.needsAttention == true
            case .edits, .checks:
                // A matching phrase in an answer or a legacy tool row is not evidence.
                guard row.entry.role == .tool, case let .reserved(tool, _) = row.entry.evidence else { return false }
                return self == .edits ? tool == .edit || tool == .write : tool == .check
            }
        }
    }

    /// Newest first. The cursor counts activity rows, not wire events or
    /// matches. Bind the cursor to `revision`; a corrected page starts over.
    public func reviewPage(_ filter: ActivityFilter, phrase: String = "", after: Int = 0, limit: Int = 20)
        -> (matches: [Match], next: Int?) {
        let source = filter == .attention ? issues : activities
        guard after >= 0, after < source.count, limit > 0 else { return ([], nil) }
        var cursor = after, matches: [Match] = []
        while cursor < source.count && cursor - after < 96 && matches.count < min(limit, 20) {
            let row = source[source.count - 1 - cursor]
            cursor += 1
            guard filter.includes(row), let match = match(at: row.id) else { continue }
            if phrase.isEmpty || [row.status?.title, row.status?.detail, row.entry.source, row.result?.source]
                .contains(where: { $0?.localizedCaseInsensitiveContains(phrase) == true }) {
                matches.append(match)
            }
        }
        return (matches, cursor < source.count ? cursor : nil)
    }

    // Index the layout window by the canonical displayed row. Event numbers
    // can have gaps and the result of a tool call shares its reservation.
    public func displayIndex(of position: Int) -> Int? {
        eventOffset(position).map { positions[$0].row }
    }

    private func firstIndex(atLeast value: Int, in count: Int, key: (Int) -> Int) -> Int {
        var low = 0, high = count
        while low < high {
            let middle = low + (high - low) / 2
            if key(middle) < value { low = middle + 1 } else { high = middle }
        }
        return low
    }

    public func activityIndex(of position: Int) -> Int? {
        guard let index = displayIndex(of: position), displayed[index].isActivity else { return nil }
        return firstIndex(atLeast: index, in: activityOffsets.count) { activityOffsets[$0] }
    }

    public func chapters(overlapping range: Range<Int>) -> Slice<ReadingPages<Chapter>> {
        let begin = firstIndex(atLeast: range.lowerBound + 1, in: chapters.count) { chapters[$0].records.upperBound }
        let end = firstIndex(atLeast: range.upperBound, in: chapters.count) { chapters[$0].records.lowerBound }
        return chapters[begin..<max(begin, end)]
    }

    public func receipt(for position: Int) -> Row? {
        guard let offset = eventOffset(position) else { return nil }
        let slot = positions[offset], row = displayed[slot.row]
        if row.isActivity { return row }
        guard let index = boundaries[slot.turn].link, displayed[index].isActivity else { return nil }
        return displayed[index]
    }

    public func step(from position: Int?, by amount: Int) -> Int? {
        guard !displayed.isEmpty else { return nil }
        let index = position.flatMap(eventOffset).map { positions[$0].row } ?? 0
        return displayed[index + min(displayed.count - 1 - index, max(-index, amount))].id
    }

    fileprivate func issue(after position: Int?) -> Row? {
        let list = issues
        guard let position, !list.isEmpty else { return list.last }
        var low = 0, high = list.count
        while low < high {
            let mid = low + (high - low) / 2
            if list[mid].id < position { low = mid + 1 } else { high = mid }
        }
        guard low < list.count, list[low].id == position else { return list.last }
        return list[(low + 1) % list.count]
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
        fileprivate var searchContent: UUID?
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
        else { reading = feed.displayed.first?.id }
    }

    public mutating func pause(in feed: ReadingTranscript) {
        guard following else { return }
        following = false
        reading = feed.displayed.last?.id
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
            if reading > (feed.lastPosition ?? 0) { awaiting = reading }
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
        if let visit = inspectionVisit {
            if let content = visit.searchContent {
                if content != feed.contentIdentity || feed.row(at: visit.position)?.id != visit.position { resume() }
            } else if activity(visit.position) != visit.position { resume() }
        }
        return target != previous || (following && inspection == nil) ? destination : nil
    }

    // A saved position can belong to a later replay page, including the
    // result half of a reservation. Never pin the temporary first page over it.
    @discardableResult public mutating func restore(in feed: ReadingTranscript) -> Bool {
        guard let awaiting, let last = feed.lastPosition, last >= awaiting else { return false }
        self.awaiting = nil
        reading = feed.row(at: awaiting)?.id
        return reading != nil
    }

    public mutating func navigate(to position: Int, in feed: ReadingTranscript) {
        resume()
        following = false
        reading = feed.row(at: position)?.id
        // A gap already passed (e.g. a withdrawn event) must not block scrolling.
        awaiting = position > (feed.lastPosition ?? 0) ? position : nil
    }

    public mutating func openExecution(in feed: ReadingTranscript) {
        if let execution, feed.row(at: execution)?.isActivity == true { return }
        execution = feed.issues.last?.id ?? feed.activities.last?.id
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
        guard let next = feed.issue(after: receiptVisit?.position) else { return }
        showReceipt(for: next.id, in: feed, resolve: resolve)
    }

    public mutating func inspect(_ position: Int, in feed: ReadingTranscript,
                                resolve: (ReadingTranscript.Entry) -> String?) {
        guard let row = feed.row(at: position), row.isActivity, row.isCurrent(using: resolve) else { return }
        number &+= 1
        inspectionVisit = Visit(position: row.id, number: number)
    }

    public mutating func inspect(_ match: ReadingTranscript.Match, in feed: ReadingTranscript,
                                 resolve: (ReadingTranscript.Entry) -> String?) {
        guard let row = match.resolve(in: feed, using: resolve) else { return }
        number &+= 1
        inspectionVisit = Visit(position: row.id, number: number, searchContent: feed.contentIdentity)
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
        let start = target ?? (following ? feed.displayed.last?.id : nil)
        guard let id = feed.step(from: start, by: amount), let row = feed.row(at: id),
              row.isCurrent(using: resolve) else { return nil }
        navigate(to: id, in: feed)
        return row.entry
    }

    public mutating func resume() { inspectionVisit = nil }
    public mutating func changeMode(_ mode: Mode) {
        if mode == .chat && inspectionVisit?.searchContent == nil { resume() }
    }
}

/// Limit native layout identities, not retained history. Keep a runway on
/// both sides of the cursor; move the window only near an edge or on a jump.
public struct ReadingWindow {
    public private(set) var start = 0
    public init() {}

    public func range(around index: Int, count: Int) -> Range<Int> {
        let capacity = 144
        guard count > capacity else { return 0..<count }
        let cursor = min(count - 1, max(index, 0))
        var lower = min(start, count - capacity)
        if cursor < lower + 32 || cursor >= lower + capacity - 32 {
            lower = min(max(0, cursor - capacity / 2), count - capacity)
        }
        return lower..<(lower + capacity)
    }

    public mutating func remember(_ range: Range<Int>) { start = range.lowerBound }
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
