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

// One ordered event list; no separate terminal history, submission queue or runtime.
// Anchor and disclosure state live outside the view hierarchy that changes modes.
public struct Conversation: Identifiable {
    public let id: String
    public let origin: Origin
    public let symbol: String
    public let title: String
    public private(set) var events: [Event]
    public var mode = Mode.chat
    public var anchor: Event.ID?
    public var expanded: Set<Event.ID> = []
    public var raw: Set<Event.ID> = []
    public var route = Route.scenic
    public var draft = ""
    public var preview = false
    public var canPost: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    public var activity: [Event] { events.filter { $0.kind == .tool } }

    init(_ id: String, _ origin: Origin, _ symbol: String, _ title: String, _ events: [Event]) {
        self.id = id
        self.origin = origin
        self.symbol = symbol
        self.title = title
        self.events = events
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

    public mutating func move(by offset: Int) {
        guard !events.isEmpty else { return }
        let index = events.firstIndex { $0.id == anchor } ?? 0
        anchor = events[max(0, min(index + offset, events.count - 1))].id
    }

    public mutating func reveal(_ event: Event) {
        guard event.kind == .tool, events.contains(event) else { return }
        expanded.insert(event.id)
        anchor = event.id
    }

    @discardableResult public mutating func startDraft(_ text: String) -> Bool {
        guard draft.isEmpty else { return false }
        preview = false
        draft = text
        return true
    }

    // Literal, synchronous and entirely fictional. A real submission needs
    // durable status and uncertainty handling, not a transport plugged in here.
    public mutating func postDemo(at time: String) {
        guard canPost else { return }
        let next = (events.last?.id ?? 0) + 1
        events.append(Event(next, time, .owner, draft))
        events.append(Event(next + 1, time, .tool, "In memory only · no network or command execution.", title: "Rendered local demo"))
        events.append(Event(next + 2, time, .answer, "Your note is in this **demo** until you quit. Nothing was sent."))
        draft = ""
        preview = false
        anchor = next
    }
}

public struct Desk {
    public private(set) var selected = 0
    public var sessions: [Conversation] = Conversation.examples
    public init() {}

    public mutating func select(_ index: Int) {
        if sessions.indices.contains(index) { selected = index }
    }
}
