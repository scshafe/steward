// Standalone Mac acceptance exercise. No app target, enrollment, provider or
// external worker. Each transition starts with an empty address space.
import Foundation

private enum Scenario: String, CaseIterable { case accept, decline, missing }
private enum Phase: String, CaseIterable {
    case start, away, review, decide, record, restart, reconnect
}

private func rejected(_ attempt: () throws -> Void) throws {
    do { try attempt() } catch is StaffBook.Problem { return }
    preconditionFailure("Unexpected acceptance")
}

private func exercise(_ phase: Phase, _ scenario: Scenario, in directory: URL) throws {
    let chart = StaffBook.Link("Atlas of Lights", "chart", 1)
    let home = StaffBook.Link("Personal", "week", 1)
    let archive = StaffArchive(fixtureDirectory: directory)
    let cursor = directory.appendingPathComponent("reader")
    let (revision, book) = try archive.read()
    switch phase {
    case .start:
        precondition(revision == nil && book.history.isEmpty)
        let (_, first) = try archive.transaction(nil) { host in
            try host.register(chart.project, charter: "Draw an example chart")
            try host.register(home.project, charter: "Protect time to illustrate")
            try host.chat("Fix the failing marker endpoint check", at: chart)
            try host.chat("Keep time for a field guide", at: home)
            let goal = try host.plan("Illustrate a field guide", from: home, level: .objective)
            try host.plan("Choose three sketches", from: home, parent: goal, deadline: 3)
            try host.remember("Guide", relation: "medium", value: "gouache", category: .preference,
                              basis: .confirmed, from: home)
            let target = try host.plan("Fix the failing marker endpoint check", from: chart, rank: 5)
            let team = try host.delegateFixture(target)
            try host.advance(team)
        }
        try String(first.history.count).write(to: cursor, atomically: true, encoding: .utf8)
    case .away:
        let id = book.missions[0].id
        try rejected { _ = try book.packet(for: id, in: home.project) }
        try archive.transaction(revision) { host in
            try host.advance(id)
            try host.chat("Plan another walk", at: .init(home.project, home.session, 2))
            host.compactContext()
            try host.advance(id)
            try host.advance(id)
        }
    case .review:
        let after = Int(try String(contentsOf: cursor, encoding: .utf8))!
        let missed = book.replay(chart.project, after: after)
        precondition(!missed.isEmpty && missed.allSatisfy { $0.link.project == chart.project && $0.id > after })
        precondition(book.replay(chart.project, after: missed.last!.id).isEmpty)
        precondition(book.contextBoundary > 0 && book.messages.count == 3 && book.inbox.count == 1)
        precondition(book.context(for: home.project, topic: "Guide").references.count == 1)
        precondition(book.context(for: chart.project, topic: "Guide").references.isEmpty)
        let proposal = book.inbox[0]
        precondition(proposal.evidence.map(\.role) == [.coordinator, .researcher, .implementer, .reviewer, .tester])
        precondition(proposal.evidence[2].worker != proposal.evidence[3].worker)
        precondition(proposal.evidence.last!.checks > 0 && proposal.evidence.last!.failures == 0)
        try archive.transaction(revision) { try $0.revise(proposal, consequences: "Use the new chart bounds") }
    case .decide:
        let proposal = book.inbox.last!
        precondition(proposal.version == 2 && proposal.answer == nil)
        try rejected { try archive.transaction(revision) { try $0.decide(book.inbox[0], accept: true) } }
        try archive.transaction(revision) { host in
            try host.decide(proposal, accept: scenario != .decline)
            if scenario != .decline { _ = try host.reserve(proposal.id) }
        }
    case .record:
        // The process exits with a receipt but no conversation-level acknowledgement.
        precondition(scenario == .accept && book.missions[0].phase == .reserved)
        try archive.transaction(revision) { try $0.applyFixture(book.missions[0].operation!) }
    case .restart:
        try archive.restart(revision!)
    case .reconnect:
        let team = book.missions[0], proposal = book.inbox.last!
        let expected: StaffBook.Mission.Phase = scenario == .accept ? .finished : scenario == .decline ? .declined : .unresolved
        precondition(team.phase == expected)
        try rejected { try archive.transaction(revision) { _ = try $0.reserve(proposal.id) } }
        if let id = team.operation {
            try rejected { try archive.transaction(revision) { try $0.applyFixture(id) } }
        }
        try rejected { try archive.transaction(revision) { try $0.decide(proposal, accept: true) } }
        try rejected { try archive.transaction(revision) { _ = try $0.delegateFixture(team.goal) } }
        if scenario == .accept {
            precondition(book.applied.count == 1 && team.receipt != nil && book.applied[team.operation!] == team.receipt)
            precondition(book.fixtureFiles[chart.project]?[proposal.patch.path] == proposal.patch.after)
        } else {
            precondition(book.applied.isEmpty && book.fixtureFiles.isEmpty && team.receipt == nil)
        }
        let (latest, _) = try archive.read()
        precondition(latest == revision)
    }
}

private func run() throws {
    let files = FileManager.default
    let args = CommandLine.arguments
    if args.count == 4, let phase = Phase(rawValue: args[1]), let scenario = Scenario(rawValue: args[2]),
       let id = UUID(uuidString: args[3]) {
        let directory = URL(fileURLWithPath: files.currentDirectoryPath, isDirectory: true)
        precondition(directory.lastPathComponent == "staff-fixture-" + id.uuidString)
        try exercise(phase, scenario, in: directory)
        return
    }
    precondition(args.count == 1)
    var count = 0
    for choice in Scenario.allCases {
        let id = UUID()
        let lab = files.temporaryDirectory.appendingPathComponent("staff-fixture-" + id.uuidString)
        try files.createDirectory(at: lab, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: lab) }
        func contents() throws -> [String: Data] {
            var result: [String: Data] = [:]
            for name in try files.contentsOfDirectory(atPath: lab.path) {
                result[name] = try Data(contentsOf: lab.appendingPathComponent(name))
            }
            return result
        }
        for phase in Phase.allCases + [.reconnect] where phase != .record || choice == .accept {
            let before = phase == .reconnect ? try contents() : nil
            let child = Process()
            child.executableURL = Bundle.main.executableURL!
            child.currentDirectoryURL = lab
            child.arguments = [phase.rawValue, choice.rawValue, id.uuidString]
            child.environment = [:]
            try child.run()
            child.waitUntilExit()
            precondition(child.terminationReason == .exit && child.terminationStatus == 0, "\(choice) · \(phase)")
            if let before {
                let after = try contents()
                precondition(after == before, "Reconnection changed the archive")
            }
            count += 1
        }
    }
    precondition(count == 22)
    print("22 fictional host processes passed: accepted, declined, missing receipt.")
}

try run()
