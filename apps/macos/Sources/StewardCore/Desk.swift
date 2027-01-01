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
    public let blocks: [Block]
    public let hasMap: Bool

    init(_ id: Int, _ time: String, _ kind: Kind, _ source: String, title: String = "", map: Bool = false) {
        self.id = id
        self.time = time
        self.kind = kind
        self.source = source
        self.title = title
        self.hasMap = map
        blocks = Block.parse(source)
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
    private let facts: [Int: ReadingTranscript.Evidence]
    private let interim: Set<Event.ID>
    public private(set) var readingIdentity = UUID()
    public private(set) var exercise: DevelopmentExercise?
    public var events: [Event] {
        guard let exercise else { return samples }
        return exercise.hidden ? [] : exercise.view.events
    }
    public var mode = Mode.chat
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
    }

    init(exercise: DevelopmentExercise) {
        self.init("development", .project, "hammer", "Development lab", [])
        self.exercise = exercise
    }

    public mutating func simulate(_ action: DevelopmentExercise.Action) {
        let wasVisible = exercise?.hidden == false
        exercise?.apply(action)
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
        return ReadingTranscript(events.map { readingEntry(for: $0) })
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
            blocks: event.blocks, lab: exercise != nil)
    }

    // Resolve the original event (including its disclosure and revision), not
    // a replacement that happens to have the same position or visible text.
    public func readingEvent(_ entry: ReadingTranscript.Entry, from snapshot: Conversation) -> Event? {
        guard id == snapshot.id, readingIdentity == snapshot.readingIdentity,
              let event = snapshot.events.first(where: { $0.id == entry.id }),
              snapshot.readingEntry(for: event) == entry, readingEntry(for: event) == entry,
              let text = source(for: event), text.utf8.elementsEqual(entry.source.utf8) else { return nil }
        return event
    }

    public mutating func move(by offset: Int) {
        if let id = readingTranscript?.step(from: anchor, by: offset) { anchor = id }
    }

    public mutating func reveal(_ event: Event) {
        guard event.kind == .tool, events.contains(event) else { return }
        expanded.insert(event.id)
        anchor = event.id
    }

    public func outputStatus(_ event: Event) -> String? {
        readingEntry(for: event).eventLabel
    }

    // Re-read the live projection on invocation, including delayed menus and
    // code-block copy buttons. A captured string is not disclosure authority.
    public func source(for event: Event) -> String? {
        if let exercise { return exercise.visibleSource(for: event) }
        return samples.contains(event) ? event.source : nil
    }

    public func code(for event: Event, block index: Int) -> String? {
        guard source(for: event) != nil, event.blocks.indices.contains(index),
              case let .code(_, text) = event.blocks[index] else { return nil }
        return text
    }

    @discardableResult public mutating func startDraft(from event: Event, reply: Bool = false) -> Bool {
        guard draft.isEmpty, event.kind != .tool, let text = source(for: event) else { return false }
        preview = false
        let next = reply ? "Regarding “\(event.title)”: " : text
        if exercise == nil { draft = next } else { exercise?.edit(next, newComposition: true) }
        return true
    }

    @discardableResult public mutating func startDraft(_ text: String) -> Bool {
        guard exercise == nil, draft.isEmpty else { return false }
        preview = false
        draft = text
        return true
    }

    // The lab hands off a versioned draft. Other samples remain synchronous.
    // Neither route can invoke a model or execute the input.
    public mutating func postDemo(at time: String) {
        guard canPost else { return }
        if exercise != nil {
            exercise?.submit()
            preview = false
            return
        }
        let next = (samples.last?.id ?? 0) + 1
        samples.append(Event(next, time, .owner, draft))
        samples.append(Event(next + 1, time, .tool, "In memory only · no network or command execution.", title: "Rendered local demo"))
        samples.append(Event(next + 2, time, .answer, "Your note is in this **demo** until you quit. Nothing was sent."))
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

    private var restoredMode = false
    public mutating func openWorkspace(preferred: Mode) {
        guard !restoredMode else { return }
        restoredMode = true
        sessions[selected].mode = preferred
    }

    public mutating func leaveWorkspace() {
        // The sidebar can keep the same selection across a workspace switch.
        sessions[selected].leave()
    }

    public var needsTick: Bool { sessions.last?.exercise?.needsTick == true }
    public mutating func advanceLab() {
        if needsTick { sessions[sessions.count - 1].simulate(.tick) }
    }

    public mutating func select(_ index: Int) {
        if sessions.indices.contains(index), index != selected {
            sessions[selected].leave()
            selected = index
        }
    }
}
