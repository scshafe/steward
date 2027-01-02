import Foundation

public enum Mode: String, CaseIterable {
    case chat = "Chat", terminal = "Terminal", split = "Split"
}

public enum Origin: String, CaseIterable {
    case personal = "Personal", project = "Project · Lantern"
    public var subtitle: String { self == .personal ? "Steward conversation" : "Lantern · Pi example" }
}

public enum Route: String, CaseIterable {
    case scenic = "Scenic", direct = "Direct"
    public var timing: String { self == .scenic ? "3.2 km · 46 min" : "2.1 km · 30 min" }
    public var stops: String { self == .scenic ? "Quay → Lookout → North Light" : "Quay → North Light" }
}

public struct Event: Identifiable, Equatable {
    public enum Kind: String, Codable { case owner = "You", answer = "Steward", tool = "Tool", proposal = "Suggestion" }
    // Ephemeral action provenance. Never restore a disclosure grant from disk.
    struct Origin: Equatable {
        let stream: SessionStream
        let reader: UUID
        let disclosure: UUID
    }
    struct Access: Equatable {
        let origin: Origin
        let insertion: UUID
        let revision: UUID
    }
    var access: Access?
    public let id: Int
    public let time: String
    public let kind: Kind
    public let title: String
    public let source: String
    // Literal Terminal, receipts, off-screen rows and provisional output need
    // no Markdown allocation. The visible reader owns its bounded block cache.
    public var blocks: [Block] { Block.parse(source) }
    public let hasMap: Bool

    init(_ id: Int, _ time: String, _ kind: Kind, _ source: String, title: String = "", map: Bool = false) {
        self.id = id
        self.time = time
        self.kind = kind
        self.source = source
        self.title = title
        self.hasMap = map
    }
}

// One ordered event list per session. The optional Development lab takes its
// rows, draft and reading anchor from the replica, never from the sample list.
public struct Conversation: Identifiable {
    public let id: String
    public let origin: Origin
    public let symbol: String
    public let title: String
    private var samples: [Event]
    private var projection: ReadingTranscript?
    public private(set) var mapID: Int?
    private let facts: [Int: ReadingTranscript.Evidence]
    private let interim: Set<Event.ID>
    public private(set) var readingIdentity = UUID()
    public private(set) var exercise: DevelopmentExercise?
    public var events: [Event] {
        guard let exercise else { return samples }
        return exercise.hidden ? [] : exercise.view.events
    }
    public var mode = Mode.chat
    public var group: String {
        if origin == .personal { return "Personal" }
        if exercise != nil { return "Development · lab" }
        return id == "recovery" ? "Project · Soundings" : origin.rawValue
    }
    public var working: Bool { exercise?.needsTick == true && exercise?.offline == false }
    public var attention: Bool {
        exercise?.stopped == true || exercise?.recoverable != nil || readingTranscript?.issues.isEmpty == false
    }
    public enum Enclosure: String, CaseIterable {
        case map = "Chart legend.txt", checklist = "Walk checklist.md"
        public var preview: String {
            self == .map ? "Blue: entrance · Amber: shoal" : "- Check the tide\n- Pack a notebook"
        }
    }
    public private(set) var enclosure: Enclosure?
    public mutating func stage(_ item: Enclosure?, from editor: Conversation) {
        guard acceptsEditor(editor), editor.enclosure == enclosure else { return }
        enclosure = item
        editorGeneration = UUID()
    }
    private var localAnchor: Event.ID?
    public var anchor: Event.ID? {
        get {
            if let exercise { return exercise.view.anchor }
            return localAnchor
        }
        set {
            if exercise == nil { localAnchor = newValue }
            else if let id = newValue { exercise?.pin(id) }
        }
    }
    public var expanded: Set<Event.ID> = []
    public var raw: Set<Event.ID> = []
    public var route = Route.scenic
    private var localDraft = ""
    public var draft: String {
        get { exercise?.view.draft.text ?? localDraft }
        set {
            if exercise == nil { localDraft = newValue } else { exercise?.edit(newValue) }
        }
    }
    private var editorGeneration = UUID()
    public var preview = false {
        didSet { if preview != oldValue { editorGeneration = UUID() } }
    }
    mutating func leave() {
        editorGeneration = UUID()
        readingIdentity = UUID()
    }
    public var canPost: Bool {
        // Neither transport advertises an attachment capability. Never drop a
        // staged item and silently submit just the text.
        guard enclosure == nil else { return false }
        if let exercise { return exercise.isCurrent && exercise.view.canSubmit && !exercise.stopped }
        return !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    public var activity: [Event] { events.filter { $0.kind == .tool } }

    init(_ id: String, _ origin: Origin, _ symbol: String, _ title: String, _ events: [Event],
         facts: [Int: ReadingTranscript.Evidence] = [:], anchor: Int? = nil, interim: Set<Event.ID> = []) {
        self.id = id
        self.origin = origin
        self.symbol = symbol
        self.title = title
        samples = events
        self.facts = facts
        self.interim = interim
        localAnchor = anchor
        mapID = events.first(where: \.hasMap)?.id
        projection = ReadingTranscript(events.map { readingEntry(for: $0) })
    }

    init(exercise: DevelopmentExercise) {
        self.init("development", .project, "hammer", "Development lab", [])
        self.exercise = exercise
        refreshLab()
    }

    // A lab replay may replace provisional text at the same position or
    // withdraw history. Only reuse an unchanged, still-visible prefix.
    private mutating func refreshLab(previous: SessionReplica.Presentation? = nil) {
        guard let exercise, !exercise.hidden else { projection = nil; mapID = nil; return }
        let values = exercise.view.events
        if let previous, let old = projection, old.eventCount == previous.events.count,
           previous.events.first?.access?.origin == values.first?.access?.origin {
            var cut = 0
            while cut < min(previous.events.count, values.count) {
                let prior = previous.events[cut], current = values[cut]
                guard prior == current, prior.source.utf8.elementsEqual(current.source.utf8),
                      previous.provisional.contains(prior.id) == exercise.provisional.contains(current.id) else { break }
                cut += 1
            }
            if cut == values.count && cut == old.eventCount { return }
            let start = cut < previous.events.count ? previous.events[cut].id : nil
            let tail = values.dropFirst(cut).map { readingEntry(for: $0) }
            if let changed = old.updating(tail, replacingFrom: start) {
                projection = changed
                mapID = values.first(where: \.hasMap)?.id
                return
            }
        }
        mapID = values.first(where: \.hasMap)?.id
        projection = ReadingTranscript(values.map { readingEntry(for: $0) })
    }

    public mutating func simulate(_ action: DevelopmentExercise.Action) {
        let wasVisible = exercise?.hidden == false
        let previous = wasVisible ? exercise?.view : nil
        exercise?.apply(action)
        if exercise != nil { refreshLab(previous: previous) }
        if exercise?.hidden == true {
            if wasVisible { readingIdentity = UUID() }
            raw.removeAll()
            expanded.removeAll()
        }
    }

    public mutating func simulate(_ action: DevelopmentExercise.Action, from reader: DevelopmentExercise) {
        guard exercise?.matches(reader) == true else { return }
        simulate(action)
    }

    // Continuous native editing can emit several keystrokes per render.
    // Reuse the binding only in the same reader, disclosure and composition.
    public mutating func updateDraft(_ text: String, from snapshot: Conversation) {
        guard snapshot.id == id, !preview, editorGeneration == snapshot.editorGeneration else { return }
        if let previous = snapshot.exercise {
            guard exercise?.sameComposition(as: previous) == true else { return }
        } else if exercise != nil { return }
        draft = text
    }

    public func acceptsEditor(_ snapshot: Conversation) -> Bool {
        guard snapshot.id == id, editorGeneration == snapshot.editorGeneration,
              snapshot.draft.utf8.elementsEqual(draft.utf8) else { return false }
        if let reader = snapshot.exercise { return exercise?.matches(reader) == true }
        return exercise == nil
    }

    public func label(for event: Event) -> String {
        if event.kind == .answer && origin == .project { return "Pi · sample" }
        return event.kind.rawValue
    }

    public func matches(_ query: String) -> Bool {
        query.isEmpty || title.localizedCaseInsensitiveContains(query) || events.contains {
            $0.title.localizedCaseInsensitiveContains(query) || $0.source.localizedCaseInsensitiveContains(query)
        }
    }

    public var readingTranscript: ReadingTranscript? {
        guard exercise?.hidden != true else { return nil }
        return projection
    }

    private func readingEntry(for event: Event) -> ReadingTranscript.Entry {
        let role: ReadingTranscript.Role
        switch event.kind {
        case .answer: role = .answer
        case .owner: role = .owner
        case .tool: role = .tool
        case .proposal: role = .proposal
        }
        return ReadingTranscript.Entry(event.id, role, event.source, evidence: facts[event.id],
            time: event.time, title: event.title, speaker: label(for: event),
            provisional: exercise?.provisional.contains(event.id) ?? interim.contains(event.id),
            lab: exercise != nil)
    }

    private func event(at id: Int) -> Event? {
        guard let index = readingTranscript?.eventOffset(id) else { return nil }
        let values = events
        guard values.indices.contains(index), values[index].id == id else { return nil }
        return values[index]
    }

    // Resolve the original event (including its disclosure and revision), not
    // a replacement that happens to have the same position or visible text.
    public func readingEvent(_ entry: ReadingTranscript.Entry, from snapshot: Conversation) -> Event? {
        guard id == snapshot.id, readingIdentity == snapshot.readingIdentity,
              let event = snapshot.event(at: entry.id),
              snapshot.readingEntry(for: event) == entry, readingEntry(for: event) == entry,
              let text = source(for: event), text.utf8.elementsEqual(entry.source.utf8) else { return nil }
        return event
    }

    public mutating func move(by offset: Int) {
        if let id = readingTranscript?.step(from: anchor, by: offset) { anchor = id }
    }

    public mutating func reveal(_ event: Event) {
        guard event.kind == .tool, self.event(at: event.id) == event else { return }
        expanded.insert(event.id)
        anchor = event.id
    }

    public func outputStatus(_ event: Event) -> String? {
        readingEntry(for: event).eventLabel
    }

    // Re-read the live projection on invocation, including delayed menus and
    // code-block copy buttons. A captured string is not disclosure authority.
    public func source(for event: Event) -> String? {
        if let exercise {
            guard let index = readingTranscript?.eventOffset(event.id) else { return nil }
            return exercise.visibleSource(for: event, offset: index)
        }
        guard let current = self.event(at: event.id), current == event,
              current.source.utf8.elementsEqual(event.source.utf8) else { return nil }
        return current.source
    }

    public func code(for event: Event, block index: Int) -> String? {
        guard let current = source(for: event) else { return nil }
        let blocks = Block.parse(current)
        guard blocks.indices.contains(index), case let .code(_, text) = blocks[index] else { return nil }
        return text
    }

    @discardableResult public mutating func startDraft(from event: Event, reply: Bool = false) -> Bool {
        guard draft.isEmpty, event.kind != .tool, let text = source(for: event) else { return false }
        preview = false
        editorGeneration = UUID()
        let next = reply ? "Regarding “\(event.title)”: " : text
        if exercise == nil { draft = next } else { exercise?.edit(next, newComposition: true) }
        return true
    }

    @discardableResult public mutating func startDraft(_ text: String) -> Bool {
        guard exercise == nil, draft.isEmpty else { return false }
        editorGeneration = UUID()
        preview = false
        draft = text
        return true
    }

    // The lab hands off a versioned draft. Other samples remain synchronous.
    // Neither route can invoke a model or execute the input.
    public mutating func postDemo(at time: String) {
        guard canPost else { return }
        editorGeneration = UUID()
        if exercise != nil {
            let previous = exercise?.view
            exercise?.submit()
            refreshLab(previous: previous)
            preview = false
            return
        }
        let next = (samples.last?.id ?? 0) + 1
        let additions = [Event(next, time, .owner, draft),
                         Event(next + 1, time, .tool, "In memory only · no network or command execution.", title: "Rendered local demo"),
                         Event(next + 2, time, .answer, "Your note is in this **demo** until you quit. Nothing was sent.")]
        guard let updated = projection?.updating(additions.map { readingEntry(for: $0) }) else { return }
        samples.append(contentsOf: additions)
        projection = updated
        draft = ""
        preview = false
        anchor = next
    }
}

public struct Desk {
    public private(set) var selected = 0
    public var sessions: [Conversation] = Conversation.examples
    public private(set) var labUnavailable = false
    public init() {
        do { sessions.append(Conversation(exercise: try DevelopmentExercise())) }
        catch { labUnavailable = true }
    }

    // One fictional host, independent of the selected session and inspector.
    // No copied Desk can overwrite its successor with an obsolete stamp.
    private let archive = StaffArchive()
    public private(set) var staff = StaffBook()
    public private(set) var revision: UUID?
    public private(set) var staffMessage: String?
    public private(set) var detachedRevision: UUID?
    public private(set) var missedCount = 0
    private var staffCursor = 0

    // These controls operate only the fictional host. A disconnected inspector
    // retains a cursor, not the visible book. Reconnection is a read, never
    // the next worker step, a reservation or a retry.
    public mutating func disconnectStaff(at expected: UUID) {
        guard revision == expected else { return }
        staffCursor = staff.history.count
        detachedRevision = expected; revision = nil; staff = StaffBook()
        staffMessage = nil; missedCount = 0
    }
    @discardableResult public mutating func advanceDetachedFixture(at expected: UUID) -> Bool {
        guard detachedRevision == expected else { return false }
        do {
            let (stamp, _) = try archive.transaction(expected) { book in
                guard sourcesAvailable(in: book), let team = book.missions.filter(\.active).max(by: {
                    (book.goal($0.goal)?.rank ?? 0) < (book.goal($1.goal)?.rank ?? 0)
                }) else { throw StaffBook.Problem.waiting }
                try book.advance(team.id)
            }
            detachedRevision = stamp; staffMessage = nil; return true
        } catch { staffMessage = "No eligible assigned step · reconnect to inspect"; return false }
    }
    @discardableResult public mutating func reconnectStaff() -> Bool {
        guard detachedRevision != nil else { return false }
        do {
            let (stamp, current) = try archive.read()
            guard let stamp, current.history.count >= staffCursor, sourcesAvailable(in: current) else {
                throw StaffBook.Problem.invalid
            }
            missedCount = current.history.count - staffCursor
            staff = current; revision = stamp; detachedRevision = nil; staffMessage = nil
            return true
        } catch { staffMessage = "Unable to verify saved workspace"; return false }
    }
    @discardableResult public mutating func restartFictionalStaff(at expected: UUID) -> Bool {
        guard revision == expected, sourcesAvailable(in: staff) else { return false }
        do {
            let (next, current) = try archive.restart(expected)
            revision = next; staff = current; staffMessage = nil; return true
        } catch { staffMessage = "Recovery blocked · inspect the fictional checkpoint"; return false }
    }

    @discardableResult public mutating func organize(at expected: UUID?, _ change: (inout StaffBook) throws -> Void) -> Bool {
        do {
            guard detachedRevision == nil, expected == revision else { throw StaffBook.Problem.outdated }
            let (next, book) = try archive.transaction(expected) { candidate in
                try change(&candidate)
                guard sourcesAvailable(in: candidate) else { throw StaffBook.Problem.outdated }
            }
            staff = book; revision = next; staffMessage = nil
            return true
        } catch StaffBook.Problem.budget { staffMessage = "Deferred · chat reserve or concurrent work limit" }
        catch StaffBook.Problem.waiting { staffMessage = "Waiting on another task, resource or review" }
        catch StaffBook.Problem.forbidden { staffMessage = "Outside the current policy · no action" }
        catch { staffMessage = "Changed or unavailable · review the current record" }
        return false
    }
    // A link is a coordinate, not proof. Resolve both halves of a folded row
    // against the current sample; never import the Development lab's history.
    private func sampleSource(_ link: StaffBook.Link) -> ReadingTranscript.Entry? {
        guard let item = sessions.first(where: { $0.id == link.session && $0.group == link.project }),
              item.exercise == nil, let row = item.readingTranscript?.row(at: link.position),
              row.id == link.position, !row.entry.provisional, row.result?.provisional != true,
              row.isCurrent(using: { item.readingEvent($0, from: item)?.source }) else { return nil }
        return row.entry
    }
    private func ownerSource(_ link: StaffBook.Link) -> String? {
        guard let entry = sampleSource(link), entry.role == .owner else { return nil }
        return entry.source
    }
    private func sourcesAvailable(in book: StaffBook) -> Bool {
        guard book.messages.allSatisfy({ ownerSource($0.link)?.utf8.elementsEqual($0.text.utf8) == true }) else { return false }
        // Include the requesting side of any explicitly released question,
        // not just the destination task and currently retained facts.
        return Set(book.history.map(\.link)).allSatisfy { sampleSource($0) != nil }
    }
    private func firstOwner(in id: String, group: String) -> (StaffBook.Link, String)? {
        guard let item = sessions.first(where: { $0.id == id && $0.group == group && $0.exercise == nil }),
              let row = item.readingTranscript?.displayed.first(where: { $0.entry.role == .owner && !$0.entry.provisional }) else { return nil }
        let link = StaffBook.Link(item.group, item.id, row.id)
        guard let text = ownerSource(link) else { return nil }
        return (link, text)
    }

    public mutating func openStaff() {
        guard revision == nil, detachedRevision == nil else { return }
        guard let (chart, original) = firstOwner(in: "playback", group: Origin.project.rawValue),
              let (home, personal) = firstOwner(in: "brief", group: Origin.personal.rawValue) else {
            staffMessage = "Fictional source unavailable · no work created"; return
        }
        let groups = sessions.map(\.group)
        organize(at: nil) { book in
            for group in groups where !book.projects.contains(where: { $0.id == group }) {
                try book.register(group, charter: group == "Personal" ? "Plan and review personal objectives" : "Work only in " + group)
            }
            let objective = try book.plan("Protect quiet mornings for the field guide", from: home, level: .objective)
            let walk = try book.plan("Sketch the north light", from: home, parent: objective, deadline: 2, every: 7)
            try book.plan("Review the illustration", from: home, parent: objective, prerequisites: [walk], deadline: 5)
            // The guide and marker tasks are sample suggestions, not quotes.
            try book.chat(original, at: chart)
            try book.chat(personal, at: home)
            try book.remember("Field guide", relation: "possible writing time", value: "Morning", category: .preference,
                              basis: .inferred, from: home, rationale: "Sample planning idea · not confirmed by the owner", confidence: 40)
            try book.plan("Fix the failing marker endpoint check", from: chart, rank: 5, deadline: 1)
        }
    }
    public var currentLink: StaffBook.Link? {
        let item = sessions[selected]
        guard let feed = item.readingTranscript, let position = item.anchor ?? feed.displayed.first?.id,
              let row = feed.row(at: position) else { return nil }
        let link = StaffBook.Link(item.group, item.id, row.id)
        return sampleSource(link) == nil ? nil : link
    }
    // An explicit owner gesture can link another fictional message. Use the
    // live source for provenance; the task title is never the source text.
    @discardableResult public mutating func planLinked(_ title: String, source: StaffBook.Link,
                                                       reader: UUID, at stamp: UUID?) -> Bool {
        guard source == currentLink, reader == sessions[selected].readingIdentity,
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let owner = ownerSource(source)
        return organize(at: stamp) { book in
            if let owner, !book.messages.contains(where: { $0.link == source }) { try book.chat(owner, at: source) }
            try book.plan(title, from: source)
        }
    }
    @discardableResult public mutating func locate(_ source: StaffBook.Link) -> Bool {
        guard detachedRevision == nil, sampleSource(source) != nil else { return false }
        if let message = staff.messages.first(where: { $0.link == source }),
           ownerSource(source)?.utf8.elementsEqual(message.text.utf8) != true { return false }
        guard let session = sessions.first(where: { $0.group == source.project && $0.id == source.session }),
              let feed = session.readingTranscript, let row = feed.row(at: source.position) else { return false }
        return visit(Match(session: session.id, revision: feed.revision, reader: session.readingIdentity, position: row.id))
    }

    public enum Shelf: String, CaseIterable {
        case all = "All", recent = "Recent", pinned = "Pinned", active = "Working", attention = "Attention", drafts = "Drafts", unread = "Unread"
    }
    public private(set) var pins: Set<String> = []
    private var recentIDs: [String] = []
    private var seen: [String: Int] = [:]
    private var returnPoint: (session: String, reader: UUID, content: UUID, position: Int?)?
    public var canReturn: Bool {
        guard let point = returnPoint else { return false }
        return sessions.contains {
            $0.id == point.session && $0.readingIdentity == point.reader && $0.readingTranscript?.contentIdentity == point.content
        }
    }

    public mutating func togglePin(_ id: String) {
        guard sessions.contains(where: { $0.id == id }) else { return }
        if !pins.insert(id).inserted { pins.remove(id) }
    }

    public func unread(_ index: Int) -> Int {
        let item = sessions[index]
        guard selected != index, let count = item.readingTranscript?.eventCount else { return 0 }
        return max(0, count - (seen[item.id] ?? count))
    }

    public func needsAttention(_ index: Int) -> Bool {
        let item = sessions[index]
        return item.attention || staff.missions.contains {
            ($0.phase == .decision || $0.phase == .unresolved) && staff.goal($0.goal)?.link.session == item.id
        }
    }

    public func indices(on shelf: Shelf) -> [Int] {
        if shelf == .recent {
            let current = sessions[selected].id
            return ([current] + recentIDs.filter { $0 != current }).compactMap { id in sessions.firstIndex { $0.id == id } }
        }
        return sessions.indices.filter { index in
            let item = sessions[index]
            switch shelf {
            case .all, .recent: return true
            case .pinned: return pins.contains(item.id)
            case .active: return item.working || staff.missions.contains { $0.active && staff.goal($0.goal)?.link.session == item.id }
            case .attention: return needsAttention(index)
            case .drafts: return !item.draft.isEmpty || item.enclosure != nil
            case .unread: return unread(index) > 0
            }
        }
    }

    private var restoredMode = false
    public mutating func openWorkspace(preferred: Mode) {
        guard !restoredMode else { return }
        restoredMode = true
        sessions[selected].mode = preferred
    }

    public mutating func leaveWorkspace() {
        // An unselected sample can still have a reference window. Expire its
        // retained callbacks as well as those of the authoritative composer.
        for index in sessions.indices { sessions[index].leave() }
        returnPoint = nil
    }

    public var needsTick: Bool { sessions.last?.exercise?.needsTick == true }
    public mutating func advanceLab() {
        if needsTick {
            let last = sessions.count - 1, key = sessions[last].id
            if seen[key] == nil { seen[key] = sessions[last].readingTranscript?.eventCount }
            sessions[last].simulate(.tick)
            if sessions[last].readingTranscript == nil { seen[key] = nil }
        }
    }

    public mutating func select(_ index: Int) {
        if sessions.indices.contains(index), index != selected {
            let key = sessions[selected].id
            seen[key] = sessions[selected].readingTranscript?.eventCount
            recentIDs.removeAll { $0 == key }
            recentIDs.insert(key, at: 0)
            sessions[selected].leave()
            returnPoint = nil
            selected = index
        }
    }

    // Keep only coordinates, never excerpts or disclosure credentials. The
    // displayed row and BOTH original sources are checked again at activation.
    public struct Match: Identifiable {
        public let session: String
        public let revision, reader: UUID
        public let position: Int
        public var id: String { "\(session):\(position)" }
    }
    public struct Scan {
        public let query: String
        private let scope: [String]
        private var session = 0, row = 0
        private var reader: UUID?, revision: UUID?
        public var finished: Bool { session == scope.count || query.isEmpty }
        public init(query: String, scope: [String]) {
            self.query = query.trimmingCharacters(in: .whitespacesAndNewlines)
            var visited = Set<String>()
            self.scope = scope.filter { visited.insert($0).inserted }
        }
        public mutating func page(in desk: Desk, limit: Int = 20) -> [Match] {
            var page: [Match] = [], budget = 96
            while !finished, budget > 0, page.count < min(20, limit) {
                let candidate = desk.sessions.first { $0.id == scope[session] }
                if row > 0, candidate?.readingIdentity != reader || candidate?.readingTranscript?.revision != revision {
                    session = scope.count; return []
                }
                guard let item = candidate, let feed = item.readingTranscript, row < feed.displayed.count else {
                    if row == 0 { budget -= 1 }
                    session += 1; row = 0; continue
                }
                if row == 0 { reader = item.readingIdentity; revision = feed.revision }
                let record = feed.displayed[row]
                row += 1; budget -= 1
                if record.entry.source.localizedCaseInsensitiveContains(query) ||
                    record.entry.title.localizedCaseInsensitiveContains(query) ||
                    record.result?.source.localizedCaseInsensitiveContains(query) == true ||
                    record.result?.title.localizedCaseInsensitiveContains(query) == true ||
                    record.status?.detail.localizedCaseInsensitiveContains(query) == true ||
                    record.status?.title.localizedCaseInsensitiveContains(query) == true {
                    guard record.isCurrent(using: { item.readingEvent($0, from: item)?.source }) else { continue }
                    page.append(Match(session: item.id, revision: feed.revision,
                                      reader: item.readingIdentity, position: record.id))
                }
            }
            return page
        }
    }

    public func resolve(_ hit: Match) -> ReadingTranscript.Row? {
        guard let item = sessions.first(where: { $0.id == hit.session }), item.readingIdentity == hit.reader,
              let feed = item.readingTranscript, feed.revision == hit.revision,
              let row = feed.row(at: hit.position), row.id == hit.position,
              row.isCurrent(using: { item.readingEvent($0, from: item)?.source }) else { return nil }
        return row
    }

    @discardableResult public mutating func visit(_ hit: Match) -> Bool {
        guard let row = resolve(hit), let index = sessions.firstIndex(where: { $0.id == hit.session }) else { return false }
        let previous = selected, current = sessions[previous]
        select(index)
        if let feed = current.readingTranscript {
            let position = current.anchor ?? feed.displayed.first?.id
            returnPoint = (current.id, sessions[previous].readingIdentity, feed.contentIdentity, position)
        } else { returnPoint = nil }
        sessions[index].anchor = row.id
        return true
    }

    public mutating func goBack() {
        guard let point = returnPoint else { return }
        returnPoint = nil
        guard let index = sessions.firstIndex(where: { $0.id == point.session && $0.readingIdentity == point.reader }),
              let feed = sessions[index].readingTranscript, feed.contentIdentity == point.content else { return }
        let item = sessions[index]
        if let id = point.position {
            guard let row = feed.row(at: id), row.isCurrent(using: { item.readingEvent($0, from: item)?.source }) else { return }
        }
        select(index)
        sessions[index].anchor = point.position
    }
}
