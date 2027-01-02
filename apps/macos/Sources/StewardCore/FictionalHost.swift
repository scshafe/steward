import Foundation

// MARK: - Model-independent fictional personal workspace
// Only an owner holds this value. Project workers receive a scoped packet,
// not the book, its decision methods, or a reference to a supervisor.
public struct StaffBook: Codable {
    public enum Problem: Error { case invalid, outdated, waiting, budget, forbidden }
    public struct Link: Codable, Hashable {
        public let project, session: String
        public let position: Int
        public init(_ project: String, _ session: String, _ position: Int) {
            self.project = project; self.session = session; self.position = position
        }
    }
    public struct Project: Identifiable, Codable {
        public let id, charter: String
        public var models: [String: String]
    }
    public struct Goal: Identifiable, Codable {
        public enum Level: String, Codable { case objective, task, step }
        public let id: UUID
        public let name: String
        public let level: Level
        public let link: Link
        public let parent: UUID?
        public let prerequisites: [UUID]
        public let rank: Int
        public let deadline: Int?
        public let interval: Int?
        public var updated: Int
        public var percent = 0
        public var hold: String?
        public var archived = false
    }
    public struct Event: Identifiable, Codable, Equatable {
        public let id, day: Int
        public let link: Link
        public let subject: UUID
        public let summary: String
        // Owner decisions and simulated effects have typed witnesses. Never
        // reconstruct an authorization or a receipt from the display summary.
        fileprivate enum Transition: Codable, Equatable {
            case accepted(UUID, Int, Data), declined(UUID, Int, Data), reserved(UUID)
            case recorded(UUID), unresolved, reconciled(UUID)
            case learned([UUID]), removed([UUID])
        }
        fileprivate let transition: Transition?
    }
    public private(set) var projects: [Project] = []
    public private(set) var goals: [Goal] = []
    public private(set) var history: [Event] = []
    public private(set) var today = 0
    public private(set) var contextBoundary = 0
    public private(set) var facts: [Knowledge] = []
    public private(set) var missions: [Mission] = []
    public private(set) var quota = Allowance()
    public private(set) var inbox: [Decision] = []
    public private(set) var applied: [UUID: UUID] = [:]
    public private(set) var fixtureFiles: [String: [String: String]] = [:]
    public private(set) var messages: [Message] = []
    // Suppress memory-source messages from derived context. The original
    // conversation is separate; a correction must not quote stale raw text.
    private var referenceOnly: Set<Link> = []
    // Optional for pre-stamp v1 images. Prevent an edit closure from replacing
    // a newer policy-only revision with a stale value of equal history length.
    fileprivate var archiveRevision: UUID?
    public init() {}

    private func permits(_ link: Link) -> Bool {
        link.position > 0 && !link.session.isEmpty && projects.contains { $0.id == link.project }
    }
    private mutating func note(_ subject: UUID, _ link: Link, _ summary: String, _ transition: Event.Transition? = nil) {
        history.append(Event(id: history.count + 1, day: today, link: link, subject: subject,
                             summary: summary, transition: transition))
    }
    public func replay(_ project: String, after: Int) -> [Event] {
        guard after >= 0 && after < history.count else { return [] }
        return Array(history[after...].lazy.filter { $0.link.project == project }.prefix(64))
    }
    public mutating func compactContext() { contextBoundary = max(0, history.count - 6) }
    public mutating func register(_ name: String, charter: String) throws {
        guard !name.isEmpty, !charter.isEmpty, !projects.contains(where: { $0.id == name }) else { throw Problem.invalid }
        projects.append(Project(id: name, charter: charter, models: [:]))
    }
}

// MARK: - A bounded fictional failing-test workflow. A conversation is data,
// never permission to delegate, change files, run command text or decide.
extension StaffBook {
    public struct Message: Identifiable, Codable {
        public let id: UUID
        public let link: Link
        public let text: String
    }
    public mutating func chat(_ text: String, at link: Link) throws {
        guard permits(link), !text.isEmpty, text.utf8.count <= 32_000,
              !messages.contains(where: { $0.link == link }) else { throw Problem.invalid }
        let message = Message(id: UUID(), link: link, text: text)
        messages.append(message); note(message.id, link, "Conversation entry")
    }
    @discardableResult public mutating func delegateFixture(_ key: UUID) throws -> UUID {
        guard let target = goal(key), target.level == .task, target.percent == 0,
              pending(target).isEmpty, target.hold == nil,
              // Each chart has only one marker. A new task ID cannot reset
              // the fixture's before-image or reopen its original decision.
              !missions.contains(where: { $0.project == target.link.project }),
              !goals.contains(where: { $0.parent == key }),
              let brain = projects.first(where: { $0.id == target.link.project }) else { throw Problem.waiting }
        guard occupiedSlots < quota.concurrent else { throw Problem.budget }
        let engine = try available(.coordinator, brain, units: 1)
        var next = self, parts: [UUID] = []
        for step in ["Reproduce endpoint failure", "Propose a change", "Independent review", "Check edge cases"] {
            let part = try next.plan(step, from: target.link, level: .step, parent: key,
                                     prerequisites: Array(parts.suffix(1)), rank: target.rank)
            parts.append(part)
        }
        var team = Mission(id: UUID(), goal: key, parts: parts, project: brain.id)
        team.evidence.append(Evidence(id: UUID(), role: .coordinator, worker: brain.id + "/lead", engine: engine,
            estimated: 1, actual: 1, checks: 0, failures: 0, result: "Four dependent assignments"))
        next.quota.consumed += 1
        next.missions.append(team); next.note(key, target.link, "Project team assigned")
        self = next
        return team.id
    }
    public mutating func advance(_ id: UUID) throws {
        guard let index = missions.firstIndex(where: { $0.id == id }), missions[index].active else { throw Problem.outdated }
        var team = missions[index]
        let request = try packet(for: id, in: team.project)
        let task = request.task
        guard team.parts.count == 4, task.hold == nil, !missions.contains(where: { other in
            other.active && other.id != id && (goal(other.goal)?.rank ?? 0) > task.rank
        }) else { throw Problem.waiting }
        let role: Role, part: Int, cost: Int, description: String
        var checks = 0, failures = 0
        switch team.phase {
        case .investigating:
            role = .researcher; part = 0; cost = 1
            let values = [-1, 0, 1, 2]
            checks = values.count
            failures = values.filter { !(0...1).contains($0) }.count
            description = "2 reproducible failures: −1 and 2 fall outside 0…1"
            team.phase = .implementing
        case .implementing:
            role = .implementer; part = 1; cost = 3
            guard team.evidence.last?.failures == 2,
                  let change = ReviewedChange(path: "Chart/Marker.swift", before: "return tick", after: "return min(1, max(0, tick))") else { throw Problem.invalid }
            team.change = change; description = "Proposed one hunk · no file written"; team.phase = .reviewing
        case .reviewing:
            role = .reviewer; part = 2; cost = 2
            guard let change = team.change, change.path == "Chart/Marker.swift", change.before == "return tick",
                  change.after == "return min(1, max(0, tick))", team.evidence.last?.role == .implementer,
                  team.evidence.last?.worker != team.project + "/reviewer" else { throw Problem.forbidden }
            description = "Independent fixture review · allowed path and bounded expression only"
            team.phase = .checking
        case .checking:
            role = .tester; part = 3; cost = 2
            guard team.evidence.last?.role == .reviewer, team.change != nil else { throw Problem.waiting }
            // Evaluate a fixed operation, not source text from the proposed patch.
            let samples = [(-2, 0), (0, 0), (1, 1), (2, 1), (42, 1)]
            checks = samples.count
            failures = samples.filter { min(1, max(0, $0.0)) != $0.1 }.count
            description = "\(checks) simulated boundary checks · \(failures) failed"
            team.phase = failures == 0 ? .decision : .blocked
        default: throw Problem.outdated
        }
        let estimate = cost + 1
        let engine = try available(role, request.project, units: estimate)
        let evidence = Evidence(id: UUID(), role: role, worker: team.project + "/" + role.rawValue,
            engine: engine, estimated: estimate, actual: cost, checks: checks, failures: failures, result: description)
        var next = self
        team.evidence.append(evidence)
        next.quota.consumed += cost
        try next.mark(team.parts[part], 100)
        try next.mark(team.goal, 20 * (part + 1), team.phase == .decision ? "Owner decision" : nil)
        next.missions[index] = team
        next.note(team.goal, task.link, description)
        if team.phase == .decision, let patch = team.change {
            next.inbox.append(Decision(id: UUID(), mission: id, version: 1, patch: patch, evidence: team.evidence,
                consequences: "Apply one simulated marker change. No repository or external action.",
                alternative: "Decline and keep the original fictional marker."))
        }
        self = next
    }

    // Text equality in Swift permits canonical Unicode equivalents. Approval
    // covers the bytes the owner saw, including consequences and evidence.
    private func reviewIndex(_ presented: Decision) throws -> Int {
        guard let index = inbox.firstIndex(where: { $0.id == presented.id }), inbox[index].answer == nil else {
            throw Problem.outdated
        }
        guard presented.answer == nil, try presented.reviewBytes() == inbox[index].reviewBytes() else { throw Problem.outdated }
        return index
    }

    // Changing even the proposed consequences needs a fresh owner decision.
    public mutating func revise(_ reviewed: Decision, consequences: String) throws {
        let index = try reviewIndex(reviewed)
        guard !consequences.isEmpty, consequences.utf8.count <= 2048, reviewed.version < Int.max,
              !consequences.utf8.elementsEqual(reviewed.consequences.utf8),
              let team = missions.first(where: { $0.id == reviewed.mission && $0.phase == .decision }),
              let target = goal(team.goal) else { throw Problem.outdated }
        inbox[index].answer = .superseded
        inbox.append(Decision(id: UUID(), mission: reviewed.mission, version: reviewed.version + 1,
            patch: reviewed.patch, evidence: reviewed.evidence, consequences: consequences, alternative: reviewed.alternative))
        note(team.goal, target.link, "Decision superseded")
    }
    public mutating func decide(_ reviewed: Decision, accept: Bool) throws {
        let i = try reviewIndex(reviewed)
        guard let m = missions.firstIndex(where: { $0.id == reviewed.mission && $0.phase == .decision }),
              missions[m].change == reviewed.patch, missions[m].evidence == reviewed.evidence,
              let target = goal(missions[m].goal) else { throw Problem.outdated }
        let witness = replayDigest(try reviewed.reviewBytes())
        try mark(target.id, target.percent, accept ? nil : "Declined · no change authorized")
        inbox[i].answer = accept ? .accepted : .declined
        missions[m].phase = accept ? .authorized : .declined
        note(reviewed.id, target.link, accept ? "Owner accepted this version" : "Owner declined · no action",
             accept ? .accepted(reviewed.mission, reviewed.version, witness) : .declined(reviewed.mission, reviewed.version, witness))
    }
    // Commit this reservation before any simulated effect. A reader reconnect
    // cannot reserve, complete or clear an outstanding operation.
    public mutating func reserve(_ decision: UUID) throws -> UUID {
        guard let chosen = inbox.first(where: { $0.id == decision && $0.answer == .accepted }),
              let i = missions.firstIndex(where: { $0.id == chosen.mission && $0.phase == .authorized }),
              missions[i].operation == nil, let target = goal(missions[i].goal) else { throw Problem.forbidden }
        guard let project = projects.first(where: { $0.id == target.link.project }),
              !missions.contains(where: { $0.project == target.link.project && [.reserved, .unresolved].contains($0.phase) }),
              (fixtureFiles[target.link.project]?[chosen.patch.path] ?? "return tick").utf8.elementsEqual(chosen.patch.before.utf8)
              else { throw Problem.waiting }
        guard occupiedSlots < quota.concurrent else { throw Problem.budget }
        let engine = try available(.implementer, project, units: 1)
        guard chosen.evidence == missions[i].evidence, chosen.patch == missions[i].change,
              chosen.evidence.first(where: { $0.role == .implementer })?.engine == engine else { throw Problem.outdated }
        let operation = UUID()
        missions[i].operation = operation; missions[i].phase = .reserved
        note(operation, target.link, "Simulated change reserved", .reserved(decision))
        return operation
    }
    public mutating func applyFixture(_ operation: UUID) throws {
        guard let m = missions.first(where: { $0.operation == operation && $0.phase == .reserved }),
              applied[operation] == nil, let target = goal(m.goal) else { throw Problem.outdated }
        guard let patch = m.change, (fixtureFiles[m.project]?[patch.path] ?? "return tick").utf8.elementsEqual(patch.before.utf8),
              let brain = projects.first(where: { $0.id == m.project }) else { throw Problem.waiting }
        let engine = try available(.implementer, brain, units: 1, usingReservation: true)
        guard m.evidence.first(where: { $0.role == .implementer })?.engine == engine,
              inbox.contains(where: { $0.mission == m.id && $0.answer == .accepted && $0.patch == patch && $0.evidence == m.evidence })
        else { throw Problem.outdated }
        quota.consumed += 1
        fixtureFiles[m.project, default: [:]][patch.path] = patch.after
        let receipt = UUID()
        applied[operation] = receipt
        note(operation, target.link, "Fictional result recorded", .recorded(receipt))
    }
    public mutating func reconcile(_ operation: UUID) throws {
        guard let i = missions.firstIndex(where: { $0.operation == operation && [.reserved, .unresolved].contains($0.phase) }),
              let task = goal(missions[i].goal) else { throw Problem.outdated }
        guard let receipt = applied[operation] else {
            if missions[i].phase == .reserved {
                try mark(task.id, task.percent, "Unresolved operation · reconcile without retry")
                missions[i].phase = .unresolved
                note(operation, task.link, "Missing result · do not retry", .unresolved)
            }
            return
        }
        try mark(task.id, 100)
        missions[i].phase = .finished; missions[i].receipt = receipt
        note(operation, task.link, "Matched original receipt", .reconciled(receipt))
    }
}

// MARK: - Deterministic teams and fixed-cost resource policy
extension StaffBook {
    public enum Role: String, Codable, CaseIterable { case coordinator, researcher, implementer, reviewer, tester }
    public enum Engine: String, Codable, CaseIterable { case localRules, remoteFixture }
    public struct Allowance: Codable {
        public var limit = 40, reserve = 8, concurrent = 2, renewEvery = 7
        public var remoteAvailable = true, localAvailable = true, subscriptionActive = true
        public var estimatedRemoteFee = 0
        public fileprivate(set) var consumed = 0, resetsOn = 7
        public init() {}
        public var freeForWork: Int { max(0, limit - reserve - consumed) }
    }
    public struct Evidence: Codable, Identifiable, Equatable {
        public let id: UUID
        public let role: Role
        public let worker: String
        public let engine: Engine
        public let estimated, actual, checks, failures: Int
        public let result: String
    }
    public struct Mission: Codable, Identifiable {
        public enum Phase: String, Codable { case investigating, implementing, reviewing, checking, decision, authorized, reserved, unresolved, declined, finished, blocked }
        public let id: UUID
        public let goal: UUID
        public let parts: [UUID]
        public let project: String
        public var phase = Phase.investigating
        public var evidence: [Evidence] = []
        public var change: ReviewedChange?
        public var operation: UUID?
        public var receipt: UUID?
        public var active: Bool { [.investigating, .implementing, .reviewing, .checking].contains(phase) }
    }
    public struct Decision: Codable, Identifiable, Equatable {
        public enum Answer: String, Codable { case accepted, declined, superseded }
        public let id, mission: UUID
        public let version: Int
        public let patch: ReviewedChange
        public let evidence: [Evidence]
        public let consequences, alternative: String
        public fileprivate(set) var answer: Answer?

        fileprivate func reviewBytes() throws -> Data {
            var presented = self
            presented.answer = nil
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return try encoder.encode(presented)
        }
    }
    public struct Packet {
        public let project: Project, task: Goal, context: Context
        public let evidence: [Evidence]
    }
    // An outstanding fixture write holds a slot and one unit. The result
    // consumes the unit once; uncertainty retains the hold without charging it.
    private var heldUnits: Int {
        missions.filter { team in
            guard team.phase == .reserved || team.phase == .unresolved, let operation = team.operation else { return false }
            return applied[operation] == nil
        }.count
    }
    public var workCapacity: Int { max(0, quota.freeForWork - heldUnits) }
    public var occupiedSlots: Int { missions.filter(\.active).count + heldUnits }

    public mutating func configure(_ policy: Allowance) throws {
        guard (1...1_000_000).contains(policy.limit), (1...policy.limit).contains(policy.reserve),
              (1...64).contains(policy.concurrent), (1...365).contains(policy.renewEvery),
              policy.estimatedRemoteFee >= 0 else { throw Problem.invalid }
        guard occupiedSlots <= policy.concurrent else { throw Problem.waiting }
        var next = policy
        next.consumed = quota.consumed
        next.resetsOn = policy.renewEvery == quota.renewEvery ? quota.resetsOn : today + policy.renewEvery
        quota = next
    }
    public mutating func assign(_ engine: Engine, to role: Role, in project: String) throws {
        guard let index = projects.firstIndex(where: { $0.id == project }) else { throw Problem.invalid }
        projects[index].models[role.rawValue] = engine.rawValue
    }
    public mutating func moveClock(to day: Int) throws {
        guard (today...1_000_000).contains(day) else { throw Problem.invalid }
        today = day
        if today >= quota.resetsOn {
            quota.consumed = 0
            quota.resetsOn += ((today - quota.resetsOn) / quota.renewEvery + 1) * quota.renewEvery
        }
    }
    private func available(_ role: Role, _ project: Project, units: Int, usingReservation: Bool = false) throws -> Engine {
        let model: Engine
        if let configured = project.models[role.rawValue] {
            guard let selected = Engine(rawValue: configured) else { throw Problem.forbidden }
            model = selected
        } else { model = .localRules }
        let otherHolds = heldUnits - (usingReservation ? 1 : 0)
        guard otherHolds >= 0, units + otherHolds <= quota.freeForWork else { throw Problem.budget }
        switch model {
        case .localRules: guard quota.localAvailable else { throw Problem.waiting }
        case .remoteFixture:
            guard quota.subscriptionActive, quota.remoteAvailable, quota.estimatedRemoteFee == 0 else { throw Problem.forbidden }
        }
        return model
    }
    public func packet(for mission: UUID, in project: String) throws -> Packet {
        guard let team = missions.first(where: { $0.id == mission && $0.project == project && $0.active }),
              let task = goal(team.goal), task.link.project == project,
              let brain = projects.first(where: { $0.id == project }) else { throw Problem.forbidden }
        return Packet(project: brain, task: task, context: context(for: project, topic: task.name), evidence: team.evidence)
    }
    /// Explicitly release a bounded question only. No project context, draft,
    /// model output or permission crosses into the receiving project.
    public mutating func requestHelp(from link: Link, to destination: Link, question: String) throws -> UUID {
        guard permits(link), permits(destination), link.project != destination.project,
              !question.isEmpty, question.utf8.count <= 240 else { throw Problem.forbidden }
        let id = try plan(question, from: destination)
        note(id, link, "Owner requested outside input")
        return id
    }
}

// MARK: - Source-linked knowledge. No text is copied to the event ledger.
extension StaffBook {
    public struct Knowledge: Codable, Identifiable {
        public enum Category: String, Codable { case fact, preference, decision, person, organization, project, relationship }
        public enum Basis: String, Codable { case confirmed, inferred }
        public let id: UUID
        public let link: Link
        public let category: Category
        public let subject, relation, value, rationale: String
        public let basis: Basis
        public let confidence, observed, verifyAfter: Int
        public let derivedFrom: [UUID]
    }
    public struct Context {
        public let recent: [Event]
        public let messages: [Message]
        public let objectives: [Goal]
        public let references: [Knowledge] // data only; never decoded as requests
    }
    @discardableResult public mutating func remember(_ subject: String, relation: String, value: String,
        category: Knowledge.Category, basis: Knowledge.Basis, from link: Link, rationale: String = "",
        confidence: Int = 100, verifyIn: Int = 90, derivedFrom: [UUID] = []) throws -> UUID {
        guard permits(link), [subject, relation, value].allSatisfy({ !$0.isEmpty && $0.utf8.count <= 2048 }),
              (0...100).contains(confidence), (1...3650).contains(verifyIn),
              category != .decision || !rationale.isEmpty,
              derivedFrom.allSatisfy({ id in facts.contains { $0.id == id && $0.link.project == link.project } }),
              derivedFrom.isEmpty || (basis == .inferred && withheld(in: link.project).isDisjoint(with: derivedFrom)
                  && !retiredInference(derivedFrom))
              else { throw Problem.invalid }
        let id = UUID()
        facts.append(Knowledge(id: id, link: link, category: category, subject: subject, relation: relation,
            value: value, rationale: rationale, basis: basis, confidence: confidence, observed: today,
            verifyAfter: today + verifyIn, derivedFrom: derivedFrom))
        referenceOnly.insert(link)
        note(id, link, "Knowledge added · " + basis.rawValue, .learned(derivedFrom))
        return id
    }
    public func conflicts(_ fact: Knowledge) -> Bool {
        facts.contains { $0.link.project == fact.link.project && $0.subject.caseInsensitiveCompare(fact.subject) == .orderedSame &&
            $0.relation.caseInsensitiveCompare(fact.relation) == .orderedSame && $0.category == fact.category &&
            $0.value.caseInsensitiveCompare(fact.value) != .orderedSame }
    }
    // Keep only identifiers in the tombstone. An unchanged pair of sources
    // cannot recreate a forgotten or corrected inference during consolidation.
    private func retiredInference(_ sources: [UUID]) -> Bool {
        history.contains {
            guard case let .removed(ids)? = $0.transition else { return false }
            return Set(ids) == Set(sources)
        }
    }

    public mutating func forget(_ id: UUID) throws {
        guard facts.contains(where: { $0.id == id }) else { throw Problem.outdated }
        var retired: Set<UUID> = [id]
        for fact in facts where !retired.isDisjoint(with: fact.derivedFrom) { retired.insert(fact.id) }
        for fact in facts where retired.contains(fact.id) {
            note(fact.id, fact.link, "Knowledge removed", .removed(fact.derivedFrom))
        }
        facts.removeAll { retired.contains($0.id) }
    }
    @discardableResult public mutating func correct(_ id: UUID, value: String, from link: Link) throws -> UUID {
        guard let old = facts.first(where: { $0.id == id }), link.project == old.link.project else { throw Problem.forbidden }
        var revision = self
        try revision.forget(id)
        let newID = try revision.remember(old.subject, relation: old.relation, value: value, category: old.category,
            basis: .confirmed, from: link, rationale: "Owner correction")
        self = revision
        return newID
    }
    public func related(to entity: String, in project: String) -> [Knowledge] {
        facts.filter { $0.link.project == project && ($0.subject == entity || $0.value == entity) }
    }
    public typealias Rank = (String, Knowledge) -> Int
    public static func lexical(_ query: String, _ fact: Knowledge) -> Int {
        func terms(_ text: String) -> Set<String> {
            Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        }
        let target = terms(query)
        if target.isEmpty { return 1 }
        return target.intersection(terms(fact.subject + " " + fact.relation + " " + fact.value)).count
    }
    public func recall(_ query: String, in project: String, rank: Rank = StaffBook.lexical) -> [Knowledge] {
        facts.filter { $0.link.project == project }.map { ($0, rank(query, $0)) }
            .filter { $0.1 > 0 }.sorted { a, b in
                if a.1 != b.1 { return a.1 > b.1 }
                if a.0.basis != b.0.basis { return a.0.basis == .confirmed }
                return a.0.confidence > b.0.confidence
            }.map { $0.0 }
    }
    // Facts are inserted after their dependencies. A single forward pass
    // quarantines all downstream inferences, even if their own dates are fresh.
    private func withheld(in project: String) -> Set<UUID> {
        var excluded = Set<UUID>()
        for fact in facts where fact.link.project == project {
            if fact.verifyAfter <= today || conflicts(fact) || !excluded.isDisjoint(with: fact.derivedFrom) { excluded.insert(fact.id) }
        }
        return excluded
    }
    public func context(for project: String, topic: String) -> Context {
        let excluded = withheld(in: project)
        let matches = recall(topic, in: project).filter { !excluded.contains($0.id) }
        let closed = Set(missions.filter { !$0.active }.map(\.goal))
        // Activity in another project cannot evict this brain's recent turns.
        let width = contextBoundary > 0 ? 6 : 96
        let window = Array(history.reversed().lazy.filter { $0.link.project == project }.prefix(width).reversed())
        let recentIDs = Set(window.map(\.subject))
        let recentMessages = messages.reversed().lazy.filter {
            $0.link.project == project && recentIDs.contains($0.id) && !self.referenceOnly.contains($0.link)
        }.prefix(6)
        return Context(recent: Array(window.suffix(6)), messages: Array(recentMessages.reversed()),
                       objectives: Array(goals.lazy.filter {
                           $0.link.project == project && $0.percent < 100 && !closed.contains($0.id)
                       }.prefix(12)),
                       references: Array(matches.prefix(8)))
    }
    // A simulated consolidation pass produces a reviewable inference only.
    @discardableResult public mutating func associate(_ a: UUID, _ b: UUID) throws -> UUID {
        guard let x = facts.first(where: { $0.id == a }), let y = facts.first(where: { $0.id == b }),
              a != b, x.value == y.subject, x.link.project == y.link.project,
              !facts.contains(where: { $0.derivedFrom == [a, b] }) else { throw Problem.invalid }
        return try remember(x.subject, relation: "associated with", value: y.value, category: .relationship,
            basis: .inferred, from: x.link, rationale: "Two sourced edges", confidence: min(75, min(x.confidence, y.confidence)),
            derivedFrom: [a, b])
    }
}

extension StaffBook {
    public func goal(_ key: UUID) -> Goal? { goals.first { $0.id == key } }
    public func pending(_ goal: Goal) -> [UUID] {
        goal.prerequisites.filter { self.goal($0)?.percent != 100 }
    }
    // A parent waits for each child, just as a task waits for its explicit
    // prerequisites. Peel ready vertices iteratively; any remainder is a cycle.
    // The same check runs on decoded state, independent of insertion order.
    private func completionGraphIsValid(adding candidate: Goal? = nil) -> Bool {
        var waits: [UUID: Int] = [:], dependents: [UUID: [UUID]] = [:]
        func include(_ node: Goal) -> Bool {
            guard waits.updateValue(node.prerequisites.count, forKey: node.id) == nil else { return false }
            for prerequisite in node.prerequisites { dependents[prerequisite, default: []].append(node.id) }
            if let parent = node.parent { dependents[node.id, default: []].append(parent) }
            return true
        }
        for node in goals { guard include(node) else { return false } }
        if let candidate, !include(candidate) { return false }
        for node in goals {
            if let parent = node.parent { waits[parent, default: 0] += 1 }
        }
        if let parent = candidate?.parent { waits[parent, default: 0] += 1 }
        var ready = waits.compactMap { $0.value == 0 ? $0.key : nil }
        var remaining = waits.count
        while let id = ready.popLast() {
            remaining -= 1
            for dependent in dependents[id] ?? [] {
                waits[dependent, default: 0] -= 1
                if waits[dependent] == 0 { ready.append(dependent) }
            }
        }
        return remaining == 0
    }

    @discardableResult public mutating func plan(_ name: String, from link: Link,
        level: Goal.Level = .task, parent: UUID? = nil, prerequisites: [UUID] = [],
        rank: Int = 3, deadline: Int? = nil, every: Int? = nil) throws -> UUID {
        guard permits(link), !name.isEmpty, name.utf8.count <= 512, (1...5).contains(rank),
              (0...1_000_000).contains(deadline ?? 0), (1...3650).contains(every ?? 1),
              level != .step || parent != nil, level != .objective || parent == nil,
              Set(prerequisites).count == prerequisites.count, prerequisites.allSatisfy({ goal($0)?.link.project == link.project }) else { throw Problem.invalid }
        if let parent {
            guard let p = goal(parent), p.percent < 100, p.link.project == link.project,
                  !missions.contains(where: { $0.goal == parent || $0.parts.contains(parent) }) else { throw Problem.invalid }
        }
        let id = UUID()
        let candidate = Goal(id: id, name: name, level: level, link: link, parent: parent,
                             prerequisites: prerequisites, rank: rank, deadline: deadline, interval: every, updated: today)
        // Only a new node with both incoming and outgoing edges can close a cycle.
        if parent != nil && !prerequisites.isEmpty && !completionGraphIsValid(adding: candidate) { throw Problem.invalid }
        goals.append(candidate)
        note(id, link, "Added \(level.rawValue)")
        return id
    }
    public mutating func progress(_ key: UUID, to percent: Int, waitingOn reason: String? = nil) throws {
        guard !missions.contains(where: { $0.goal == key || $0.parts.contains(key) }) else { throw Problem.forbidden }
        try mark(key, percent, reason)
    }
    private mutating func mark(_ key: UUID, _ percent: Int, _ hold: String? = nil) throws {
        guard let i = goals.firstIndex(where: { $0.id == key }), goals[i].percent < 100,
              (goals[i].percent...100).contains(percent), percent == 0 || pending(goals[i]).isEmpty,
              percent != 100 || (hold == nil && !goals.contains { $0.parent == key && !$0.archived && $0.percent < 100 }) else { throw Problem.waiting }
        goals[i].updated = today; goals[i].hold = hold; goals[i].percent = percent
        note(key, goals[i].link, hold == nil ? "\(percent)% complete" : "Waiting for input")
    }
    public mutating func fileCompleted(_ key: UUID) throws {
        guard let i = goals.firstIndex(where: { $0.id == key && $0.percent == 100 && !$0.archived }) else { throw Problem.invalid }
        goals[i].archived = true
        note(key, goals[i].link, "Filed")
    }
    // An owner may remove a declined child from the scope of an objective.
    // It never satisfies an explicit prerequisite or becomes a successful task.
    public mutating func archiveDeclined(_ key: UUID) throws {
        guard let i = goals.firstIndex(where: { $0.id == key && !$0.archived }),
              missions.contains(where: { $0.goal == key && $0.phase == .declined }) else { throw Problem.invalid }
        goals[i].archived = true
        note(key, goals[i].link, "Declined task archived without completion")
    }
}

// MARK: - Read-only suggestions. No timer, inferred grant or auto-dispatch.
extension StaffBook {
    public struct Suggestion: Identifiable {
        public let id: UUID
        public let link: Link
        public let next, because: String
    }
    public func suggestions(in domain: String? = nil) -> [Suggestion] {
        var result: [Suggestion] = []
        for task in goals.sorted(by: { $0.rank > $1.rank }) where domain == nil || task.link.project == domain {
            if task.archived { continue }
            if let team = missions.first(where: { $0.goal == task.id }) {
                switch team.phase {
                case .declined: continue
                case .unresolved, .reserved:
                    result.append(Suggestion(id: task.id, link: task.link, next: "Inspect the original reservation",
                                             because: "Reconcile its receipt · never repeat an uncertain change"))
                    continue
                case .decision:
                    result.append(Suggestion(id: task.id, link: task.link, next: "Review the marker proposal",
                                             because: "Only an explicit decision can authorize the displayed version"))
                    continue
                default: break
                }
            }
            let reason: String
            if task.percent == 100 {
                guard let interval = task.interval, today - task.updated >= interval else { continue }
                reason = "Recurring review due · last finished day \(task.updated)"
            } else if let hold = task.hold { reason = hold }
            else if let dependency = pending(task).first, let required = goal(dependency) { reason = "Waiting on " + required.name }
            else if let due = task.deadline, due <= today + 3 { reason = "Deadline day \(due) · today \(today)" }
            else if task.updated + 7 <= today { reason = "No progress recorded for \(today - task.updated) days" }
            else if task.level == .objective && !goals.contains(where: { $0.parent == task.id }) { reason = "Objective has no next step" }
            else { continue }
            result.append(Suggestion(id: task.id, link: task.link, next: task.name, because: reason))
        }
        for fact in facts where domain == nil || fact.link.project == domain {
            let reason: String
            if conflicts(fact) { reason = "Conflicting sourced values" }
            else if fact.verifyAfter <= today { reason = "Verification expired on day \(fact.verifyAfter)" }
            else if domain == nil && facts.contains(where: { $0.link.project != fact.link.project && $0.subject == fact.subject }) {
                reason = "Shared subject across projects · consider asking before sharing"
            } else { continue }
            result.append(Suggestion(id: fact.id, link: fact.link, next: "Review " + fact.subject, because: reason))
        }
        return result
    }
    public var overview: String {
        let open = goals.filter { $0.percent < 100 && !$0.archived }
        let waiting = open.filter { $0.hold != nil || !pending($0).isEmpty }
        return "\(open.count) open · \(waiting.count) waiting · \(inbox.filter { $0.answer == nil }.count) decisions"
    }
    public var resourceAdvice: String {
        if !quota.localAvailable { return "Local fixture paused · no automatic fallback" }
        if workCapacity < 4 { return "Defer nonurgent work until day \(quota.resetsOn) · chat reserve protected" }
        if !quota.subscriptionActive || !quota.remoteAvailable || quota.estimatedRemoteFee != 0 {
            return "Review remote assignments · no additional spend or automatic fallback"
        }
        let measurements = missions.flatMap(\.evidence).filter { $0.role == .tester }
        let failures = measurements.reduce(0) { $0 + $1.failures }
        return failures > 0 ? "Review tester assignment · failed checks" : "\(measurements.count) measured test runs · no automatic model changes"
    }
}

/// Single-process fictional host storage. The caller must supply a dedicated,
/// private fixture directory. Never open a live vault, enrollment or runtime
/// store here. The application lab uses the memory-only initializer.
public final class StaffArchive {
    private struct Snapshot: Codable { let schema: Int; let stamp: UUID; let value: StaffBook }
    private static let lock = NSRecursiveLock()
    private let file: URL?
    private var memory: Data?
    private var busy = false
    public init(fixtureDirectory: URL? = nil) {
        file = fixtureDirectory?.appendingPathComponent("fictional-staff-v1.json")
    }
    private func latest() throws -> Snapshot? {
        let bytes: Data
        if let file {
            do { bytes = try Data(contentsOf: file) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
        } else if let memory { bytes = memory } else { return nil }
        let saved = try JSONDecoder().decode(Snapshot.self, from: bytes)
        var restored = saved.value
        guard saved.schema == 1, restored.validSnapshot,
              restored.archiveRevision == nil || restored.archiveRevision == saved.stamp else { throw StaffBook.Problem.invalid }
        restored.archiveRevision = saved.stamp
        return Snapshot(schema: saved.schema, stamp: saved.stamp, value: restored)
    }
    public func read() throws -> (UUID?, StaffBook) {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard let saved = try latest() else { return (nil, StaffBook()) }
        return (saved.stamp, saved.value)
    }
    @discardableResult public func transaction(_ stamp: UUID?, _ body: (inout StaffBook) throws -> Void) throws -> (UUID, StaffBook) {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard !busy else { throw StaffBook.Problem.outdated }
        busy = true; defer { busy = false }
        let previous = try latest()
        guard previous?.stamp == stamp else { throw StaffBook.Problem.outdated }
        var book = previous?.value ?? StaffBook()
        try body(&book)
        guard book.archiveRevision == stamp, try latest()?.stamp == stamp else { throw StaffBook.Problem.outdated }
        guard book.validSnapshot, book.history.starts(with: previous?.value.history ?? []) else { throw StaffBook.Problem.invalid }
        // A reservation must be recoverable before the effect. Likewise a
        // recorded result must survive a crash before reconciliation.
        let prior = previous?.value ?? StaffBook()
        let reserved = Set(prior.missions.compactMap { $0.phase == .reserved ? $0.operation : nil })
        guard prior.applied.allSatisfy({ book.applied[$0.key] == $0.value }),
              book.applied.keys.allSatisfy({ prior.applied[$0] != nil || reserved.contains($0) }),
              book.missions.allSatisfy({ team in
                  guard let receipt = team.receipt, let operation = team.operation else { return true }
                  return prior.applied[operation] == receipt
              }) else { throw StaffBook.Problem.invalid }
        let nextStamp = UUID()
        book.archiveRevision = nextStamp
        let next = Snapshot(schema: 1, stamp: nextStamp, value: book)
        let bytes = try JSONEncoder().encode(next)
        if let file { try bytes.write(to: file, options: .atomic) } else { memory = bytes }
        return (next.stamp, book)
    }
    /// Explicit host recovery only, never invoked by a client read. Reconcile
    /// known receipts and quarantine every unmatched outstanding reservation.
    @discardableResult public func restart(_ stamp: UUID) throws -> (UUID, StaffBook) {
        try transaction(stamp) { book in
            for team in book.missions where team.phase == .reserved {
                guard let operation = team.operation else { throw StaffBook.Problem.invalid }
                try book.reconcile(operation)
            }
        }
    }
}

extension StaffBook {
    // Validate the entire fictional evidence chain before a restored decision
    // can be displayed, reserved or reconciled. Never repair a torn snapshot.
    private func validTeam(_ team: Mission, tasks: [UUID: Goal], decisions: [Decision]) -> Bool {
        guard let target = tasks[team.goal], target.level == .task, target.link.project == team.project,
              target.prerequisites.allSatisfy({ tasks[$0]?.percent == 100 }),
              team.parts.count == 4, Set(team.parts).count == 4 else { return false }
        let done: Int
        switch team.phase {
        case .investigating: done = 0
        case .implementing: done = 1
        case .reviewing: done = 2
        case .checking: done = 3
        default: done = 4
        }
        let waiting = [Mission.Phase.decision, .declined, .unresolved].contains(team.phase)
        guard target.percent == (team.phase == .finished ? 100 : done * 20), waiting == (target.hold != nil),
              team.evidence.count == done + 1, (team.change != nil) == (done >= 2) else { return false }
        for (i, part) in team.parts.enumerated() {
            guard let job = tasks[part], job.parent == team.goal, job.level == .step, job.link == target.link,
                  job.hold == nil, job.rank == target.rank, job.percent == (i < done ? 100 : 0),
                  job.prerequisites == (i == 0 ? [] : [team.parts[i - 1]]) else { return false }
        }
        if let change = team.change {
            guard change.path == "Chart/Marker.swift", change.before == "return tick",
                  change.after == "return min(1, max(0, tick))" else { return false }
        }
        let roles: [Role] = [.coordinator, .researcher, .implementer, .reviewer, .tester]
        for (index, e) in team.evidence.enumerated() {
            let role = roles[index]
            guard e.role == role, e.worker == team.project + "/" + (index == 0 ? "lead" : role.rawValue),
                  e.actual == [1, 1, 3, 2, 2][index], e.estimated == [1, 2, 4, 3, 3][index],
                  e.checks == [0, 4, 0, 0, 5][index], e.failures == (index == 1 ? 2 : 0), !e.result.isEmpty else { return false }
        }
        let needsOperation = [Mission.Phase.reserved, .unresolved, .finished].contains(team.phase)
        guard needsOperation == (team.operation != nil), (team.phase == .finished) == (team.receipt != nil) else { return false }
        if done < 4 { return decisions.isEmpty }
        guard let latest = decisions.last else { return false }
        for (i, decision) in decisions.enumerated() {
            guard decision.version == i + 1, decision.patch == team.change, decision.evidence == team.evidence,
                  !decision.consequences.isEmpty, decision.consequences.utf8.count <= 2048, !decision.alternative.isEmpty,
                  decision.id == latest.id || decision.answer == .superseded else { return false }
        }
        switch team.phase {
        case .decision: return latest.answer == nil
        case .declined: return latest.answer == .declined
        case .authorized, .reserved, .unresolved, .finished: return latest.answer == .accepted
        default: return false
        }
    }

    // Match the exact order of decision → reservation → result → reconciliation.
    // A missing witness (including in an older image) is not permission.
    private func witnessed(_ team: Mission, at link: Link, last: Decision?, traces: inout [UUID: [Event]]) -> Bool {
        guard let decision = last, let answer = decision.answer else { return team.operation == nil }
        guard let bytes = try? decision.reviewBytes() else { return false }
        let digest = replayDigest(bytes)
        let expected: Event.Transition = answer == .accepted ? .accepted(team.id, decision.version, digest)
                                                            : .declined(team.id, decision.version, digest)
        guard let choices = traces.removeValue(forKey: decision.id), choices.count == 1,
              let choice = choices.first, choice.link == link, choice.transition == expected else { return false }
        guard let op = team.operation else { return true }
        var steps: [Event.Transition] = [.reserved(decision.id)]
        if let receipt = applied[op] { steps.append(.recorded(receipt)) }
        if let receipt = team.receipt { steps.append(.reconciled(receipt)) }
        if team.phase == .unresolved { steps.append(.unresolved) }
        guard let trace = traces.removeValue(forKey: op), trace.allSatisfy({ $0.link == link && $0.id > choice.id }) else { return false }
        return trace.compactMap(\.transition) == steps
    }

    fileprivate var validSnapshot: Bool {
        guard (0...1_000_000).contains(today), (0...history.count).contains(contextBoundary),
              (1...1_000_000).contains(quota.limit), (1...quota.limit).contains(quota.reserve),
              (1...365).contains(quota.renewEvery), (1...64).contains(quota.concurrent),
              (0...1_000_000).contains(quota.consumed), ((today + 1)...(today + quota.renewEvery)).contains(quota.resetsOn),
              occupiedSlots <= quota.concurrent,
              Set(missions.map(\.id)).count == missions.count, Set(missions.map(\.project)).count == missions.count,
              Set(inbox.map(\.id)).count == inbox.count,
              quota.estimatedRemoteFee >= 0, Set(messages.map(\.link)).count == messages.count,
              Set(messages.map(\.id)).count == messages.count,
              messages.allSatisfy({ permits($0.link) && !$0.text.isEmpty && $0.text.utf8.count <= 32_000 }),
              referenceOnly.allSatisfy(permits),
              projects.allSatisfy({ project in
                  !project.id.isEmpty && !project.charter.isEmpty && project.models.allSatisfy {
                      Role(rawValue: $0.key) != nil && Engine(rawValue: $0.value) != nil
                  }
              }),
              Set(projects.map(\.id)).count == projects.count,
              completionGraphIsValid(), Set(facts.map(\.id)).count == facts.count,
              history.enumerated().allSatisfy({ index, event in
                  index + 1 == event.id && permits(event.link) && (0...today).contains(event.day) &&
                      (index == 0 || history[index - 1].day <= event.day)
              }) else { return false }
        // The original ledger coordinate must survive compaction and restart.
        // A released question can have a later note in the requesting domain.
        var origins: [UUID: Link] = [:], knowledge: [UUID: [UUID]] = [:], traces: [UUID: [Event]] = [:]
        var retired = Set<Set<UUID>>()
        for event in history {
            let id = event.subject
            switch event.transition {
            case let .learned(sources):
                guard origins[id] == nil, referenceOnly.contains(event.link),
                      !retired.contains(Set(sources)) else { return false }
                knowledge[id] = sources
            case let .removed(sources):
                guard knowledge.removeValue(forKey: id) == sources, origins[id] == event.link else { return false }
                if !sources.isEmpty { retired.insert(Set(sources)) }
            case nil: break
            default: traces[id, default: []].append(event)
            }
            if origins[id] == nil { origins[id] = event.link }
        }
        guard messages.allSatisfy({ origins[$0.id] == $0.link }),
              facts.count == knowledge.count,
              facts.allSatisfy({ origins[$0.id] == $0.link && knowledge[$0.id] == $0.derivedFrom }) else { return false }
        // completionGraphIsValid has already established unique IDs.
        let tasks = Dictionary(uniqueKeysWithValues: goals.map { ($0.id, $0) })
        var children: [UUID: Set<UUID>] = [:]
        for task in goals {
            guard origins[task.id] == task.link, permits(task.link), (0...100).contains(task.percent), (0...today).contains(task.updated),
                  !task.name.isEmpty, task.name.utf8.count <= 512, (1...5).contains(task.rank),
                  (0...1_000_000).contains(task.deadline ?? 0), (1...3650).contains(task.interval ?? 1),
                  task.level != .objective || task.parent == nil, task.level != .step || task.parent != nil,
                  !task.archived || task.percent == 100 || missions.contains(where: { $0.goal == task.id && $0.phase == .declined }),
                  task.percent < 100 || task.hold == nil,
                  Set(task.prerequisites).count == task.prerequisites.count,
                  task.prerequisites.allSatisfy({ tasks[$0]?.link.project == task.link.project &&
                      (task.percent == 0 || tasks[$0]?.percent == 100) }) else { return false }
            if let parent = task.parent {
                guard let owner = tasks[parent], owner.link.project == task.link.project,
                      owner.percent < 100 || task.percent == 100 || task.archived else { return false }
                children[parent, default: []].insert(task.id)
            }
        }
        var known: [UUID: String] = [:]
        for fact in facts {
            guard permits(fact.link), referenceOnly.contains(fact.link),
                  [fact.subject, fact.relation, fact.value].allSatisfy({ !$0.isEmpty && $0.utf8.count <= 2048 }),
                  fact.category != .decision || !fact.rationale.isEmpty,
                  (0...100).contains(fact.confidence), (0...today).contains(fact.observed),
                  ((fact.observed + 1)...(fact.observed + 3650)).contains(fact.verifyAfter),
                  fact.derivedFrom.isEmpty || fact.basis == .inferred,
                  fact.derivedFrom.allSatisfy({ known[$0] == fact.link.project }) else { return false }
            known[fact.id] = fact.link.project
        }
        var versions = Dictionary(grouping: inbox, by: \.mission)
        var operations = Set<UUID>(), outstanding = Set<String>(), evidenceIDs = Set<UUID>()
        var files: [String: [String: String]] = [:]
        guard Set(missions.map(\.goal)).count == missions.count,
              Set(applied.values).count == applied.count else { return false }
        for team in missions {
            let decisions = versions.removeValue(forKey: team.id) ?? []
            guard let task = tasks[team.goal], children[team.goal] == Set(team.parts),
                  team.parts.allSatisfy({ children[$0] == nil }), validTeam(team, tasks: tasks, decisions: decisions),
                  witnessed(team, at: task.link, last: decisions.last, traces: &traces),
                  team.evidence.allSatisfy({ evidenceIDs.insert($0.id).inserted }) else { return false }
            guard let op = team.operation else { continue }
            guard operations.insert(op).inserted, let patch = team.change else { return false }
            if team.phase != .finished, !outstanding.insert(team.project).inserted { return false }
            if let recorded = applied[op] {
                guard team.phase == .reserved || (team.phase == .finished && team.receipt == recorded),
                      files[team.project]?[patch.path] == nil else { return false }
                files[team.project, default: [:]][patch.path] = patch.after
            } else if team.receipt != nil { return false }
        }
        return versions.isEmpty && traces.isEmpty && operations.isSuperset(of: applied.keys) && files == fixtureFiles
    }
}

// In-memory device simulator. No access to a shell, Pi, network or real files.
// Only accept() increments the possible-effect counter. Reconnect reads only.
final class FictionalHost {
    struct Writer: Equatable {
        let id = UUID()
        let epoch: Int
    }
    let stream = SessionStream(domain: UUID(), session: "paper-kites", branch: UUID(), incarnation: UUID())
    private(set) var changes: [Change] = []
    private(set) var calls = 0
    private(set) var epoch = 1
    private(set) var claims = 0
    private var active: Writer?
    private var unfenced: Writer?
    private var running: Admission?
    private var receipts: [UUID: Receipt] = [:]
    private var refused: [UUID: String] = [:]
    private var latestErasure = 0
    var grant = HistoryGrant.currentConnection
    var maySubmit = true

    // Injection point for invented history only. Run updates use emit instead.
    @discardableResult func publish(_ body: Change.Body) -> Int {
        let seq = changes.count + 1
        changes.append(Change(sequence: seq, identity: UUID(), body: body))
        if case .erase = body { latestErasure = seq }
        return seq
    }

    func read(_ request: ReadRequest, limit: Int = 4) throws -> ReplayPage {
        guard request.stream == stream else { throw ReplicaError.wrongStream }
        let receipt = request.lookup.flatMap { receipts[$0.id] }
        if let receipt, receipt.admission != request.lookup { throw ReplicaError.invalidHistory }
        let recovery = grant == .withheld ? nil : receipt.flatMap { refused[$0.admission.id] }
        let history = grant == .withheld ? [] : Array(changes.dropFirst(request.after).prefix(limit))
        return ReplayPage(requestID: request.id, stream: stream, epoch: epoch, head: changes.count,
                          changes: history, receipt: receipt, grant: grant, writerReady: active != nil,
                          maySubmit: maySubmit, busy: running != nil, latestErasure: latestErasure,
                          rejectedText: recovery)
    }

    func claim() throws -> Writer {
        guard active == nil, unfenced == nil, running == nil else { throw ReplicaError.blocked }
        let writer = Writer(epoch: epoch)
        active = writer
        claims += 1
        return writer
    }

    func accept(_ message: Submission, from writer: Writer) throws {
        let entry = message.admission
        guard active == writer, entry.stream == stream, receipts[entry.id] == nil,
              Submission.permits(message.text) else { throw ReplicaError.blocked }
        // Only the current controller can make a final, pre-execution denial.
        // A stale writer, transport error or absent record cannot release a hold.
        guard maySubmit, grant != .withheld, entry.epoch == epoch,
              entry.head == changes.count, running == nil else {
            receipts[entry.id] = Receipt(admission: entry, status: .rejected)
            refused[entry.id] = message.text
            throw ReplicaError.blocked
        }
        running = entry
        receipts[entry.id] = Receipt(admission: entry, status: .accepted)
        publish(.insert(.owner, time: "09:00", text: message.text))
        calls += 1
    }

    @discardableResult func emit(_ body: Change.Body, for entry: Admission, from writer: Writer) throws -> Int {
        guard active == writer, running == entry else { throw ReplicaError.blocked }
        return publish(body)
    }

    func finish(_ entry: Admission, from writer: Writer) throws {
        guard active == writer, running == entry else { throw ReplicaError.blocked }
        settle(entry)
    }

    // Losing a controller is not proof that a previous writer is fenced.
    func expireAuthority() {
        if let active { unfenced = active }
        active = nil
        epoch += 1
    }

    func restart() { expireAuthority() }

    func proveFence(_ old: Writer) throws {
        guard unfenced == old else { throw ReplicaError.blocked }
        unfenced = nil
    }

    // Explicit test interventions only, never a UI action or status lookup.
    func proveOrphanCompleted(_ entry: Admission) throws {
        guard active == nil, unfenced == nil, running == entry else { throw ReplicaError.blocked }
        settle(entry)
    }

    private func settle(_ entry: Admission) {
        receipts[entry.id] = Receipt(admission: entry, status: .settled)
        running = nil
    }
}
