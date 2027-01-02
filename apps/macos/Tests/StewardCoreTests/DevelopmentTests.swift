import Foundation
import XCTest
@testable import StewardCore

final class PersonalHostTests: XCTestCase {
    typealias Book = StaffBook
    private let origin = Book.Link("Lantern", "chart", 1)
    private let home = Book.Link("Personal", "week", 1)

    func testCompletionGraphRejectsDirectAndTransitiveMixedCyclesAtomically() throws {
        var book = Book()
        try book.register(home.project, charter: "Atlas")
        let a = try book.plan("A", from: home, level: .objective)
        let b = try book.plan("B", from: home, level: .objective)
        let c = try book.plan("C", from: home, level: .objective)
        let childB = try book.plan("B waits on A", from: home, parent: b, prerequisites: [a])
        let childC = try book.plan("C waits on B", from: home, parent: c, prerequisites: [b])
        let chain = try book.plan("After C", from: home, prerequisites: [c])
        let before = book.history
        for forbidden in [b, c, chain] {
            XCTAssertThrowsError(try book.plan("Close cycle", from: home, parent: a, prerequisites: [forbidden]))
            XCTAssertEqual(book.history, before)
            XCTAssertEqual(book.goals.count, 6)
        }
        let shared = try book.plan("Shared prerequisite", from: home)
        let childA = try book.plan("A waits on shared", from: home, parent: a, prerequisites: [shared])
        let sibling = try book.plan("B also waits on shared", from: home, parent: b, prerequisites: [shared])
        for key in [shared, childA, a, sibling, childB, b, childC, c, chain] { try book.progress(key, to: 100) }
        XCTAssertTrue(book.goals.allSatisfy { $0.percent == 100 })
    }

    func testDeepCompletionWalkFindsMixedCycleWithoutRecursing() throws {
        var book = Book()
        try book.register(home.project, charter: "Field guide")
        let root = try book.plan("Guide", from: home, level: .objective)
        var previous = root
        for i in 1...1024 {
            previous = try book.plan("Section \(i)", from: home, parent: previous)
        }
        let outer = try book.plan("After the guide", from: home, prerequisites: [root])
        let before = book.history.count
        XCTAssertThrowsError(try book.plan("Impossible", from: home, parent: previous, prerequisites: [outer]))
        XCTAssertEqual(book.history.count, before)
        let store = StaffArchive()
        try store.transaction(nil) { $0 = book }
        XCTAssertEqual(try store.read().1.goals.count, before)
    }

    func testRestoreRejectsMixedCycleWithoutChangingTheFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = StaffArchive(fixtureDirectory: directory)
        let (stamp, book) = try archive.transaction(nil) { value in
            try value.register(home.project, charter: "Atlas")
            let a = try value.plan("A", from: home, level: .objective)
            let b = try value.plan("B", from: home, level: .objective)
            try value.plan("child B", from: home, parent: b, prerequisites: [a])
            try value.plan("child A", from: home, parent: a)
        }
        XCTAssertEqual(try archive.read().0, stamp)
        let url = directory.appendingPathComponent("fictional-staff-v1.json")
        var image = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var value = try XCTUnwrap(image["value"] as? [String: Any])
        var goals = try XCTUnwrap(value["goals"] as? [[String: Any]])
        goals[3]["prerequisites"] = [book.goals[1].id.uuidString]
        value["goals"] = goals; image["value"] = value
        let damaged = try JSONSerialization.data(withJSONObject: image)
        try damaged.write(to: url)
        XCTAssertThrowsError(try archive.read())
        XCTAssertThrowsError(try archive.restart(stamp))
        XCTAssertEqual(try Data(contentsOf: url), damaged)
    }

    private func launched() throws -> Book {
        var book = Book()
        try book.register(origin.project, charter: "Fictional navigation")
        try book.register(home.project, charter: "Field guide")
        try book.chat("Fix the marker endpoint check", at: origin)
        let id = try book.plan("Marker bounds", from: origin, rank: 5)
        let team = try book.delegateFixture(id)
        XCTAssertThrowsError(try book.delegateFixture(id))
        try book.advance(team)
        try book.chat("Keep Saturday free", at: home)
        XCTAssertEqual(book.messages.count, 2)
        XCTAssertThrowsError(try book.packet(for: team, in: home.project))
        try book.advance(team)
        book.compactContext()
        return book
    }

    func testHostReplacementDecisionVersionsAndExactlyOneFictionalEffect() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let old = StaffArchive(fixtureDirectory: directory)
        let (first, original) = try old.transaction(nil) { $0 = try launched() }
        let team = try XCTUnwrap(original.missions.first)
        let cursor = try XCTUnwrap(original.history.last?.id)
        let fresh = StaffArchive(fixtureDirectory: directory)
        let (second, reviewed) = try fresh.transaction(first) { book in
            try book.advance(team.id)
            try book.advance(team.id)
        }
        XCTAssertThrowsError(try old.transaction(first) { $0 = original })
        let missed = reviewed.replay(origin.project, after: cursor)
        XCTAssertFalse(missed.isEmpty)
        XCTAssertTrue(reviewed.replay(origin.project, after: try XCTUnwrap(missed.last?.id)).isEmpty)
        XCTAssertGreaterThan(reviewed.contextBoundary, 0)
        XCTAssertEqual(reviewed.messages.count, 2)
        let v1 = try XCTUnwrap(reviewed.inbox.first)
        XCTAssertEqual(v1.evidence.map(\.role), [.coordinator, .researcher, .implementer, .reviewer, .tester])
        XCTAssertNotEqual(v1.evidence[2].worker, v1.evidence[3].worker)
        XCTAssertEqual(v1.evidence.last?.checks, 5)
        let (third, revised) = try fresh.transaction(second) { try $0.revise(v1, consequences: "Update one simulated endpoint") }
        XCTAssertThrowsError(try fresh.transaction(third) { try $0.decide(v1, accept: true) })
        let v2 = try XCTUnwrap(revised.inbox.last)
        let (fourth, reserved) = try fresh.transaction(third) { book in
            try book.decide(v2, accept: true)
            _ = try book.reserve(v2.id)
        }
        let operation = try XCTUnwrap(reserved.missions.first?.operation)
        let (fifth, _) = try fresh.transaction(fourth) { try $0.applyFixture(operation) }
        let (sixth, restored) = try old.restart(fifth)
        XCTAssertEqual(restored.missions.first?.phase, .finished)
        XCTAssertEqual(restored.goal(team.goal)?.percent, 100)
        XCTAssertEqual(restored.fixtureFiles[origin.project]?[v2.patch.path], v2.patch.after)
        XCTAssertThrowsError(try fresh.transaction(sixth) { try $0.applyFixture(operation) })
        XCTAssertEqual(try old.read().1.applied.count, 1)
        XCTAssertEqual(try old.read().0, sixth)
    }

    func testApprovalBindsExactConsequencesEvenWhenTextComparesEqual() throws {
        var book = try launched()
        let id = try XCTUnwrap(book.missions.first?.id)
        try book.advance(id); try book.advance(id)
        let old = try XCTUnwrap(book.inbox.first)
        try book.revise(old, consequences: "Café chart only")
        let current = try XCTUnwrap(book.inbox.last)
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(current)) as? [String: Any])
        fields["consequences"] = "Cafe\u{301} chart only"
        let imitation = try JSONDecoder().decode(Book.Decision.self, from: JSONSerialization.data(withJSONObject: fields))
        XCTAssertEqual(current.consequences, imitation.consequences)
        XCTAssertFalse(current.consequences.utf8.elementsEqual(imitation.consequences.utf8))
        let history = book.history
        XCTAssertThrowsError(try book.decide(imitation, accept: true))
        XCTAssertThrowsError(try book.revise(imitation, consequences: "Different"))
        XCTAssertEqual(book.history, history)
        XCTAssertNil(book.inbox.last?.answer)
        try book.decide(current, accept: false)
        XCTAssertThrowsError(try book.reserve(current.id))
    }

    func testReservationAndResultEachNeedTheirOwnDurableBoundary() throws {
        let store = StaffArchive()
        let (ready, book) = try store.transaction(nil) { value in
            value = try launched()
            let team = try XCTUnwrap(value.missions.first?.id)
            try value.advance(team); try value.advance(team)
            let proposal = try XCTUnwrap(value.inbox.first)
            try value.decide(proposal, accept: true)
        }
        let decision = try XCTUnwrap(book.inbox.first?.id)
        XCTAssertThrowsError(try store.transaction(ready) { value in
            let op = try value.reserve(decision)
            try value.applyFixture(op)
        })
        XCTAssertEqual(try store.read().0, ready)
        XCTAssertNil(try store.read().1.missions.first?.operation)
        let (reserved, pending) = try store.transaction(ready) { _ = try $0.reserve(decision) }
        let op = try XCTUnwrap(pending.missions.first?.operation)
        XCTAssertThrowsError(try store.transaction(reserved) { value in
            try value.applyFixture(op); try value.reconcile(op)
        })
        XCTAssertTrue(try store.read().1.applied.isEmpty)
        let (written, recorded) = try store.transaction(reserved) { try $0.applyFixture(op) }
        XCTAssertThrowsError(try store.transaction(written) { try $0.applyFixture(op) })
        let (done, first) = try store.restart(written)
        let (_, again) = try store.restart(done)
        XCTAssertEqual(first.history, again.history)
        XCTAssertEqual(again.applied, recorded.applied)
        XCTAssertEqual(again.missions.first?.receipt, recorded.applied[op])
        XCTAssertEqual(again.quota.consumed, book.quota.consumed + 1)
        var later = again
        let duplicate = try later.plan("Repeat the same marker change", from: origin)
        XCTAssertThrowsError(try later.delegateFixture(duplicate))
        XCTAssertEqual(later.quota.consumed, again.quota.consumed)
    }

    func testArchiveDeclineReleasesParentButDoesNotSatisfyAnExplicitDependency() throws {
        let archive = StaffArchive()
        let (stamp, saved) = try archive.transaction(nil) { book in
            try book.register(origin.project, charter: "Atlas")
            let parent = try book.plan("Finish chart", from: origin, level: .objective)
            let task = try book.plan("Marker change", from: origin, parent: parent)
            let requiresChange = try book.plan("Demonstrate new bounds", from: origin, prerequisites: [task])
            let team = try book.delegateFixture(task)
            for _ in 0..<4 { try book.advance(team) }
            try book.decide(XCTUnwrap(book.inbox.first), accept: false)
            XCTAssertThrowsError(try book.progress(parent, to: 100))
            try book.archiveDeclined(task)
            try book.progress(parent, to: 100)
            XCTAssertThrowsError(try book.progress(requiresChange, to: 100))
        }
        let (_, recovered) = try archive.restart(stamp)
        XCTAssertEqual(recovered.missions.first?.phase, .declined)
        XCTAssertEqual(recovered.goals[0].percent, 100)
        XCTAssertTrue(recovered.goals[1].archived)
        XCTAssertEqual(recovered.pending(recovered.goals[2]), [saved.goals[1].id])
        XCTAssertTrue(recovered.applied.isEmpty)
    }

    func testRestartKeepsUnresolvedCapacityReservedAgainstOtherProjects() throws {
        let store = StaffArchive()
        let (revision, reserved) = try store.transaction(nil) { book in
            book = try launched()
            let team = try XCTUnwrap(book.missions.first?.id)
            try book.advance(team); try book.advance(team)
            let offer = try XCTUnwrap(book.inbox.last)
            try book.decide(offer, accept: true)
            var quota = book.quota
            quota.limit = quota.consumed + quota.reserve + 1
            quota.concurrent = 1
            try book.configure(quota)
            _ = try book.reserve(offer.id)
        }
        let (_, restored) = try store.restart(revision)
        XCTAssertEqual(restored.missions.first?.phase, .unresolved)
        XCTAssertEqual(restored.quota.consumed, reserved.quota.consumed)
        XCTAssertEqual(restored.workCapacity, 0)
        XCTAssertEqual(restored.occupiedSlots, 1)
        var next = restored
        let task = try next.plan("Other illustration", from: home)
        XCTAssertThrowsError(try next.delegateFixture(task))
    }

    func testClosedDecisionAndForgottenFactSurvivePartialSnapshotReplacement() throws {
        typealias Object = [String: Any]
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("fictional-staff-v1.json")
        let store = StaffArchive(fixtureDirectory: directory)
        let (first, saved) = try store.transaction(nil) { book in
            book = try launched()
            let id = try XCTUnwrap(book.missions.first?.id)
            try book.advance(id); try book.advance(id)
            try book.decide(XCTUnwrap(book.inbox.first), accept: true)
            try book.remember("Lantern", relation: "paint", value: "Blue", category: .fact, basis: .confirmed, from: home)
        }
        let prior = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? Object)
        let (second, _) = try store.transaction(first) { try $0.forget(XCTUnwrap(saved.facts.first?.id)) }
        let image = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? Object)
        for change in ["consequences", "facts", "missing witness"] {
            var broken = image
            var value = try XCTUnwrap(image["value"] as? Object)
            if change == "facts" {
                value["facts"] = try XCTUnwrap(prior["value"] as? Object)["facts"]
            } else if change == "consequences" {
                var decisions = try XCTUnwrap(value["inbox"] as? [Object])
                decisions[0]["consequences"] = "A different proposal"
                value["inbox"] = decisions
            } else {
                var history = try XCTUnwrap(value["history"] as? [Object])
                for i in history.indices { history[i]["transition"] = nil }
                value["history"] = history
            }
            broken["value"] = value
            let bytes = try JSONSerialization.data(withJSONObject: broken)
            try bytes.write(to: url)
            XCTAssertThrowsError(try store.read(), change)
            XCTAssertThrowsError(try store.restart(second), change)
            XCTAssertEqual(try Data(contentsOf: url), bytes, change)
        }
    }

    func testErasedEdgeCannotBeInferredAgainFromUnchangedSources() throws {
        for correct in [false, true] {
            let store = StaffArchive()
            let (stamp, graph) = try store.transaction(nil) { book in
                try book.register(home.project, charter: "Field guide")
                let a = try book.remember("Boat", relation: "home", value: "Quay", category: .fact, basis: .confirmed, from: home)
                let b = try book.remember("Quay", relation: "town", value: "Bay", category: .fact, basis: .confirmed, from: home)
                try book.associate(a, b)
            }
            let edge = try XCTUnwrap(graph.facts.last)
            let (next, _) = try store.transaction(stamp) { book in
                if correct { try book.correct(edge.id, value: "Cove", from: home) }
                else { try book.forget(edge.id) }
                book.compactContext()
            }
            let (fresh, _) = try store.restart(next)
            XCTAssertThrowsError(try store.transaction(fresh) { book in
                try book.associate(graph.facts[0].id, graph.facts[1].id)
            })
            let context = try store.read().1.context(for: home.project, topic: "Boat")
            XCTAssertFalse(context.references.contains { $0.value == "Bay" })
            XCTAssertEqual(context.references.contains { $0.value == "Cove" }, correct)
        }
    }

    func testRestoreDoesNotInferAcceptanceFromARewrittenDecline() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StaffArchive(fixtureDirectory: directory)
        let (stamp, _) = try store.transaction(nil) { book in
            book = try launched()
            let team = try XCTUnwrap(book.missions.first?.id)
            try book.advance(team); try book.advance(team)
            let proposal = try XCTUnwrap(book.inbox.first)
            try book.decide(proposal, accept: false)
        }
        let url = directory.appendingPathComponent("fictional-staff-v1.json")
        var image = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var value = try XCTUnwrap(image["value"] as? [String: Any])
        var teams = try XCTUnwrap(value["missions"] as? [[String: Any]])
        var inbox = try XCTUnwrap(value["inbox"] as? [[String: Any]])
        var goals = try XCTUnwrap(value["goals"] as? [[String: Any]])
        teams[0]["phase"] = "authorized"; inbox[0]["answer"] = "accepted"; goals[0]["hold"] = nil
        value["missions"] = teams; value["inbox"] = inbox; value["goals"] = goals; image["value"] = value
        let damaged = try JSONSerialization.data(withJSONObject: image)
        try damaged.write(to: url)
        let fresh = StaffArchive(fixtureDirectory: directory)
        XCTAssertThrowsError(try fresh.read())
        XCTAssertThrowsError(try fresh.restart(stamp))
        XCTAssertEqual(try Data(contentsOf: url), damaged)
    }

    func testChangingPolicyCannotSpendOrSilentlySubstituteTheReviewedWorker() throws {
        let archive = StaffArchive()
        let (first, snapshot) = try archive.transaction(nil) { book in
            book = try launched()
            let id = try XCTUnwrap(book.missions.first?.id)
            try book.advance(id); try book.advance(id)
            let decision = try XCTUnwrap(book.inbox.last)
            try book.decide(decision, accept: true)
        }
        let decision = try XCTUnwrap(snapshot.inbox.first)
        let (restricted, _) = try archive.transaction(first) { book in
            var policy = book.quota; policy.reserve = policy.limit
            try book.configure(policy)
        }
        XCTAssertThrowsError(try archive.transaction(restricted) { $0 = snapshot }, "A prior policy cannot replace a newer one")
        XCTAssertThrowsError(try archive.transaction(restricted) { _ = try $0.reserve(decision.id) })
        let (held, waiting) = try archive.transaction(restricted) { book in
            try book.configure(snapshot.quota)
            _ = try book.reserve(decision.id)
        }
        let operation = try XCTUnwrap(waiting.missions.first?.operation)
        XCTAssertThrowsError(try archive.transaction(held) { _ = try $0.reserve(decision.id) })
        let (reassigned, _) = try archive.transaction(held) { book in
            try book.assign(.remoteFixture, to: .implementer, in: origin.project)
        }
        XCTAssertThrowsError(try archive.transaction(reassigned) { try $0.applyFixture(operation) })
        let (_, recovered) = try archive.restart(reassigned)
        XCTAssertEqual(recovered.missions.first?.phase, .unresolved)
        XCTAssertTrue(recovered.applied.isEmpty)
        XCTAssertEqual(recovered.quota.consumed, snapshot.quota.consumed)
    }

    func testLastWorkUnitIsHeldUntilReceiptAndPolicyIsRechecked() throws {
        var book = try launched()
        let id = try XCTUnwrap(book.missions.first?.id)
        try book.advance(id); try book.advance(id)
        let offer = try XCTUnwrap(book.inbox.first)
        try book.decide(offer, accept: true)
        var policy = book.quota
        policy.limit = policy.consumed + policy.reserve + 1
        policy.renewEvery = 3
        try book.configure(policy)
        let held = try book.reserve(offer.id)
        XCTAssertEqual(book.occupiedSlots, 1)
        XCTAssertEqual(book.workCapacity, 0)
        XCTAssertLessThan(book.occupiedSlots, book.quota.concurrent)
        let other = try book.plan("Check illustration bounds", from: home)
        XCTAssertThrowsError(try book.delegateFixture(other)) { error in
            XCTAssertEqual(error as? Book.Problem, .budget)
        }
        policy.localAvailable = false
        try book.configure(policy)
        XCTAssertThrowsError(try book.applyFixture(held))
        XCTAssertEqual(book.quota.consumed, policy.consumed)
        XCTAssertTrue(book.applied.isEmpty)
        try book.chat("Keep this draft separate", at: Book.Link(home.project, home.session, 3))
        policy.localAvailable = true
        try book.configure(policy)
        try book.applyFixture(held)
        XCTAssertEqual(book.occupiedSlots, 0)
        XCTAssertEqual(book.workCapacity, 0)
        XCTAssertEqual(book.quota.consumed, policy.consumed + 1)
        XCTAssertThrowsError(try book.applyFixture(held))
        try book.moveClock(to: 3)
        XCTAssertEqual(book.quota.consumed, 0)
        XCTAssertEqual(book.quota.resetsOn, 6)
        XCTAssertEqual(book.missions.count, 1, "Renewal cannot start deferred work")
    }

    func testExpiredDependencyCannotSupportANewInferenceOrCrossProjectRelease() throws {
        var book = try launched()
        let first = try book.remember("Vessel", relation: "member", value: "Club", category: .fact,
                                      basis: .confirmed, from: home, verifyIn: 1)
        let second = try book.remember("Club", relation: "dock", value: "Cove", category: .fact,
                                       basis: .confirmed, from: home)
        let edge = try book.associate(first, second)
        let third = try book.remember("Cove", relation: "district", value: "Bay", category: .fact,
                                      basis: .confirmed, from: home)
        try book.moveClock(to: 1)
        XCTAssertThrowsError(try book.associate(edge, third))
        XCTAssertFalse(book.context(for: home.project, topic: "Vessel").references.contains { $0.id == edge })
        XCTAssertThrowsError(try book.remember("Vessel", relation: "district", value: "Bay", category: .fact,
                                              basis: .inferred, from: origin, derivedFrom: [third]))
        let team = try XCTUnwrap(book.missions.first)
        XCTAssertThrowsError(try book.requestHelp(from: home, to: origin, question: String(repeating: "a", count: 241)))
        let request = try book.requestHelp(from: home, to: origin, question: "Which boundary is inclusive?")
        let packet = try book.packet(for: team.id, in: origin.project)
        XCTAssertTrue(packet.context.objectives.contains { $0.id == request })
        XCTAssertTrue(packet.context.references.isEmpty)
        XCTAssertTrue(packet.context.recent.allSatisfy { $0.link.project == origin.project })
        XCTAssertTrue(packet.context.messages.allSatisfy { $0.link.project == origin.project })
        XCTAssertEqual(book.missions.count, 1)
        XCTAssertTrue(book.inbox.isEmpty)
    }

    func testScopedCompactionAndErasureDoNotResurfaceAnOldSource() throws {
        var book = try launched()
        let link = Book.Link(home.project, home.session, 8)
        try book.chat("Earlier fictional location: reef", at: link)
        let item = try book.remember("Cabin", relation: "site", value: "reef", category: .fact, basis: .confirmed, from: link)
        for i in 2...110 { try book.chat("Lantern note", at: Book.Link(origin.project, origin.session, i)) }
        book.compactContext()
        XCTAssertFalse(book.context(for: home.project, topic: "reef").recent.isEmpty)
        XCTAssertTrue(book.context(for: origin.project, topic: "reef").references.isEmpty)
        try book.forget(item)
        let context = book.context(for: home.project, topic: "reef")
        XCTAssertTrue(context.references.isEmpty)
        XCTAssertFalse(context.messages.contains { $0.link == link })
        XCTAssertTrue(book.messages.contains { $0.link == link }, "Do not erase the underlying conversation")
    }

    func testDeclineAndInterruptedReservationAreNotApprovalOrRetry() throws {
        for accept in [false, true] {
            let archive = StaffArchive()
            let (stamp, snapshot) = try archive.transaction(nil) { book in
                book = try launched()
                let id = try XCTUnwrap(book.missions.first?.id)
                for _ in 0..<2 { try book.advance(id) }
                let proposal = try XCTUnwrap(book.inbox.first)
                try book.decide(proposal, accept: accept)
                if accept { _ = try book.reserve(proposal.id) }
            }
            let (current, result) = try archive.restart(stamp)
            let proposal = try XCTUnwrap(snapshot.inbox.first)
            XCTAssertEqual(result.missions.first?.phase, accept ? .unresolved : .declined)
            let mission = try XCTUnwrap(result.missions.first)
            XCTAssertThrowsError(try result.packet(for: mission.id, in: mission.project))
            XCTAssertFalse(result.context(for: mission.project, topic: "marker").objectives.contains { $0.id == mission.goal })
            if !accept { XCTAssertFalse(result.suggestions().contains { $0.id == mission.goal }) }
            XCTAssertThrowsError(try archive.transaction(current) { _ = try $0.reserve(proposal.id) })
            if let id = snapshot.missions.first?.operation {
                XCTAssertThrowsError(try archive.transaction(current) { try $0.applyFixture(id) })
            }
            XCTAssertTrue(try archive.read().1.fixtureFiles.isEmpty)
        }
    }

    func testScopedMemoryGraphCorrectionConflictStalenessAndCompaction() throws {
        var book = try launched()
        let a = try book.remember("Painter", relation: "member", value: "Studio", category: .person, basis: .confirmed, from: home)
        let b = try book.remember("Studio", relation: "located", value: "Bay", category: .organization, basis: .confirmed, from: home)
        let edge = try book.associate(a, b)
        XCTAssertEqual(book.related(to: "Painter", in: home.project).count, 2)
        XCTAssertTrue(book.context(for: origin.project, topic: "Painter").references.isEmpty)
        XCTAssertEqual(book.recall("Bay", in: home.project).first { $0.id == edge }?.basis, .inferred)
        let conflict = try book.remember("Studio", relation: "located", value: "Hill", category: .fact, basis: .confirmed, from: home)
        let contradiction = try book.remember("Studio", relation: "located", value: "Hill", category: .organization, basis: .confirmed, from: home)
        XCTAssertTrue(book.context(for: home.project, topic: "Bay").references.isEmpty)
        try book.forget(contradiction)
        try book.forget(conflict)
        book.compactContext()
        let fixed = try book.correct(b, value: "Quay", from: home)
        XCTAssertTrue(book.recall("Bay", in: home.project).isEmpty)
        XCTAssertFalse(book.facts.contains { $0.id == edge })
        XCTAssertThrowsError(try book.correct(fixed, value: "Other", from: origin))
        try book.moveClock(to: 100)
        XCTAssertTrue(book.context(for: home.project, topic: "Quay").references.isEmpty)
        XCTAssertTrue(book.suggestions(in: home.project).contains { $0.id == fixed })
        try book.forget(fixed)
        XCTAssertTrue(book.recall("Quay", in: home.project).isEmpty)
    }

    func testPersonalObjectiveDependencyRecurringAdviceAndProtectedCapacity() throws {
        var book = try launched()
        let root = try book.plan("Prepare a field guide", from: home, level: .objective)
        let sketch = try book.plan("Sketch the cove", from: home, parent: root, deadline: 2, every: 7)
        let proof = try book.plan("Proof the guide", from: home, parent: root, prerequisites: [sketch])
        XCTAssertThrowsError(try book.progress(proof, to: 100))
        XCTAssertThrowsError(try book.progress(root, to: 100))
        XCTAssertThrowsError(try book.plan("Cross-project edge", from: origin, prerequisites: [sketch]))
        try book.progress(sketch, to: 100)
        try book.progress(proof, to: 100)
        try book.progress(root, to: 100)
        var policy = book.quota
        policy.reserve = policy.limit
        try book.configure(policy)
        let team = try XCTUnwrap(book.missions.first)
        XCTAssertThrowsError(try book.advance(team.id))
        try book.chat("A different question", at: Book.Link(home.project, home.session, 2))
        try book.moveClock(to: 7)
        XCTAssertEqual(book.quota.consumed, 0)
        XCTAssertTrue(book.suggestions(in: home.project).contains { $0.id == sketch })
        XCTAssertEqual(book.missions.count, 1, "A suggestion does not schedule or delegate work")
        policy.reserve = 1; policy.estimatedRemoteFee = 1
        try book.configure(policy)
        try book.assign(.remoteFixture, to: .reviewer, in: origin.project)
        XCTAssertThrowsError(try book.advance(team.id))
        XCTAssertEqual(book.missions.first?.evidence, team.evidence)
        XCTAssertTrue(book.applied.isEmpty)
    }
}

final class DevelopmentTests: XCTestCase {
    func testDesktopSearchPageBoundaryAndResultOnlyTerm() throws {
        let rehearsal = DevelopmentHandoff()
        let session = try rehearsal.open(.init(build: 1))
        try rehearsal.exchange(.read)
        // Two introductory rows, followed by four per completed preview turn.
        for turn in 1...24 {
            try session.edit("Fictional survey \(turn)")
            try rehearsal.exchange(.claim)
            try rehearsal.exchange(.submit)
            for _ in 1...20 { try rehearsal.exchange(.read) }
            XCTAssertFalse(session.composing)
        }
        XCTAssertEqual(session.rows.count, 98)
        let first = session.findVisible("Sample check ·")
        let cursor = try XCTUnwrap(first.next)
        XCTAssertEqual(cursor, 96)
        let second = session.findVisible("Sample check ·", after: cursor)
        XCTAssertEqual((first.positions + second.positions).filter { $0 == 96 }, [96])
        XCTAssertNil(second.next)
        XCTAssertEqual(session.findVisible("finished", after: cursor).positions, [96])
        XCTAssertEqual(session.findVisible("started", after: cursor).positions, [])
        let short = session.findVisible("Sample check ·", limit: 20)
        let rest = session.findVisible("Sample check ·", after: try XCTUnwrap(short.next), limit: 20)
        XCTAssertEqual(short.positions.count, 20)
        XCTAssertEqual(short.positions + rest.positions, Array(stride(from: 4, through: 96, by: 4)))
        rehearsal.close()
        XCTAssertTrue(session.findVisible("finished", after: cursor).positions.isEmpty)
    }

    func testReplacementAndRollbackUseNewestBookmarkWithoutAnotherAdmission() throws {
        for drop in [false, true] {
            let drill = DevelopmentHandoff()
            let original = try drill.open(.init(build: 10))
            try drill.exchange(.read)
            try drill.exchange(.claim)
            try original.edit("Inspect the fictional orchard test")
            try drill.exchange(.submit, dropReply: drop)
            XCTAssertThrowsError(try drill.exchange(.submit))
            try original.edit("Next orchard note")
            XCTAssertThrowsError(try drill.open(.init(build: 12, wire: 2)))
            XCTAssertThrowsError(try drill.open(.init(build: 12, checkpoint: 2)))
            XCTAssertEqual(drill.build, 10)
            let newer = try drill.open(.init(build: 11))
            XCTAssertThrowsError(try original.edit("Stale"))
            try drill.exchange(.read)
            XCTAssertEqual(newer.outcome, .accepted)
            XCTAssertEqual(newer.draft, "Next orchard note")
            try newer.pin(3)
            try newer.edit("Newest unsent note")
            drill.close()
            try drill.advanceWhileClosed()
            let rollback = try drill.open(.init(build: 10))
            try drill.exchange(.read)
            try drill.exchange(.read)
            XCTAssertEqual(rollback.draft, "Newest unsent note")
            XCTAssertEqual(rollback.timelineAnchor, 3)
            XCTAssertEqual(rollback.outcome, .completed)
            XCTAssertEqual(rollback.timeline.map(\.seq), [1, 2, 3, 4, 6])
            XCTAssertEqual(rollback.findVisible("finished").positions, [4])
            XCTAssertEqual(drill.submissions, 1)
            drill.close()
            XCTAssertTrue(rollback.findVisible("orchard").positions.isEmpty)
        }
    }

    func testDevelopmentReportDoesNotPromoteLegacyLabelsOrCrossAnInterruption() throws {
        let session = try XCTUnwrap(Desk().sessions.first { $0.id == "recovery" })
        let feed = try XCTUnwrap(session.readingTranscript)
        XCTAssertEqual(DevelopmentRecord(try XCTUnwrap(feed.row(at: 2))).stage, .unverified)
        XCTAssertEqual(DevelopmentRecord(try XCTUnwrap(feed.row(at: 4))).stage, .unresolved)
        XCTAssertNotEqual(DevelopmentRecord(try XCTUnwrap(feed.row(at: 5))).stage, .completed)
        let record = DevelopmentRecord(try XCTUnwrap(feed.row(at: 7)))
        XCTAssertEqual(record.result, 7)
        XCTAssertEqual(record.stage, .unchanged)
        XCTAssertTrue(record.title.contains("no change"))
        XCTAssertNil(ReviewedChange(path: "../chart", before: "red", after: "blue"))
    }

    func testPairedStatusesAndPatchDecodingNeverInferSuccess() throws {
        let feed = try XCTUnwrap(Desk().sessions.first { $0.id == "receipts" }?.readingTranscript)
        for (alias, expected) in [(7, DevelopmentRecord.Stage.failed), (9, .declined)] {
            let record = DevelopmentRecord(try XCTUnwrap(feed.row(at: alias)))
            XCTAssertEqual(record.stage, expected)
            XCTAssertEqual(record.result, alias)
        }
        for row in feed.displayed {
            let record = DevelopmentRecord(row)
            if case .result(_, _, .runnerSucceeded, _)? = row.result?.evidence {
                XCTAssertEqual(record.stage, .recorded, "A runner exit is not a verified pass count")
            }
            if record.stage == .completed {
                XCTAssertEqual(row.entry.role, .tool)
                XCTAssertNotNil(row.result, "No successful execution without paired evidence")
            }
        }
        let plain = ReadingTranscript([.init(1, .proposal, "Completed"),
            .init(2, .tool, "Passed", evidence: .reserved(.check, .pending)),
            .init(3, .tool, "Finished", provisional: true)])
        XCTAssertEqual(plain.displayed.map { DevelopmentRecord($0).stage }, [.proposed, .reserved, .unverified])
        let change = try XCTUnwrap(ReviewedChange(path: "Chart/Mark.swift", before: "x", after: "Café"))
        let bytes = try JSONEncoder().encode(change)
        XCTAssertEqual(try JSONDecoder().decode(ReviewedChange.self, from: bytes), change)
        XCTAssertNotEqual(change, try XCTUnwrap(ReviewedChange(path: change.path, before: "x", after: "Cafe\u{301}")))
        let invalid = try JSONSerialization.data(withJSONObject: ["path": "../Chart", "before": "a", "after": "b"])
        XCTAssertThrowsError(try JSONDecoder().decode(ReviewedChange.self, from: invalid))
    }

    func testRollbackCanResolveLostAcknowledgementWithoutIntermediateClaim() throws {
        let host = DevelopmentHandoff()
        let old = try host.open(.init(build: 20))
        try host.exchange(.read); try host.exchange(.claim)
        try old.pin(2); try old.edit("Survey the edge")
        try host.exchange(.submit, dropReply: true)
        try old.edit("Unsent after loss")
        host.close()
        try host.advanceWhileClosed()
        let current = try host.open(.init(build: 19))
        XCTAssertFalse(current.canSend)
        try host.exchange(.read)
        XCTAssertEqual(current.outcome, .completed)
        XCTAssertEqual(current.timelineAnchor, 2)
        XCTAssertEqual(current.draft, "Unsent after loss")
        XCTAssertFalse(current.composing)
        XCTAssertEqual(host.submissions, 1)
    }

    func testNativeDeskPathLosesAckChangesSessionsAndReplacesReaderWithoutResending() throws {
        var desk = Desk()
        let i = try XCTUnwrap(desk.sessions.firstIndex { $0.exercise != nil })
        desk.select(i)
        desk.sessions[i].mode = .split
        desk.sessions[i].draft = "Inspect the fictional kite test"
        desk.sessions[i].simulate(.dropNextAck)
        desk.sessions[i].postDemo(at: "09:00")
        XCTAssertEqual(desk.sessions[i].exercise?.offline, true)
        XCTAssertEqual(desk.sessions[i].exercise?.confirmedRuns, 0, "lost acknowledgements disclose no run count")
        desk.sessions[i].draft = "B, not ready"
        XCTAssertFalse(desk.sessions[i].canPost)
        desk.sessions[i].postDemo(at: "09:01")
        desk.select(0)
        for _ in 0..<6 { desk.advanceLab() }
        XCTAssertEqual(desk.sessions[i].events.count, 2, "host completed while disconnected")
        desk.select(i)
        desk.sessions[i].simulate(.reloadReader)
        XCTAssertEqual(desk.sessions[i].draft, "B, not ready")
        XCTAssertFalse(desk.sessions[i].canPost)
        for _ in 0..<10 { desk.advanceLab() }
        XCTAssertFalse(desk.needsTick)
        for mode in Mode.allCases {
            desk.sessions[i].mode = mode
            XCTAssertEqual(desk.sessions[i].exercise?.confirmedRuns, 1)
            XCTAssertEqual(desk.sessions[i].exercise?.view.receipts.last?.status, .settled)
            XCTAssertEqual(desk.sessions[i].activity.last?.source, "2 sample checks passed")
            XCTAssertEqual(desk.sessions[i].events.filter { $0.kind == .owner }.count, 1)
            XCTAssertEqual(desk.sessions[i].draft, "B, not ready")
            XCTAssertTrue(desk.sessions[i].canPost)
        }
    }

    func testStreamAndPrivacyProjectionIncludeSearchAndExecution() throws {
        var session = try Conversation(exercise: DevelopmentExercise())
        session.draft = "Unique wind sample"
        session.postDemo(at: "09:00")
        session.simulate(.tick)
        let tool = try XCTUnwrap(session.activity.last)
        XCTAssertTrue(try XCTUnwrap(session.exercise).provisional.contains(tool.id))
        XCTAssertEqual(session.outputStatus(tool), "Provisional")
        let captured = try XCTUnwrap(session.events.first { $0.kind == .owner })
        XCTAssertEqual(session.source(for: captured), captured.source)
        session.reveal(tool)
        session.simulate(.toggleHistory)
        XCTAssertNil(session.source(for: captured))
        XCTAssertFalse(session.startDraft(from: captured))
        XCTAssertFalse(session.startDraft(captured.source))
        XCTAssertTrue(session.draft.isEmpty)
        session.draft = "Unsent"
        for _ in 0..<7 { session.simulate(.tick) }
        XCTAssertFalse(session.matches("Unique wind sample"))
        XCTAssertTrue(session.activity.isEmpty && session.events.isEmpty && session.expanded.isEmpty)
        XCTAssertNil(session.anchor)
        XCTAssertEqual(session.exercise?.view.receipts.last?.status, .settled)
        XCTAssertFalse(session.canPost)
        session.simulate(.toggleHistory)
        for _ in 0..<5 { session.simulate(.tick) }
        XCTAssertEqual(session.anchor, tool.id)
        XCTAssertNil(session.source(for: tool), "a stale provisional callback cannot copy a replaced row")
        XCTAssertEqual(session.outputStatus(try XCTUnwrap(session.activity.last)), "Final")
        XCTAssertTrue(session.matches("Unique wind sample"))
        XCTAssertTrue(session.canPost)
        XCTAssertEqual(session.draft, "Unsent")
    }

    func testCapturedDeskCannotActOnOldRowsOrOverwriteAfterReplacement() throws {
        var session = try Conversation(exercise: DevelopmentExercise())
        var captured = session
        let row = try XCTUnwrap(captured.events.last)
        session.simulate(.reloadReader)
        session.simulate(.tick)
        session.draft = "New version"
        XCTAssertNil(captured.source(for: row))
        XCTAssertFalse(captured.startDraft(from: row))
        captured.draft = "Late update"
        session.simulate(.reloadReader)
        XCTAssertEqual(session.draft, "New version")
    }

    func testExplicitRefusalRecoveryThroughDeskDoesNotRepeatOrOverwrite() throws {
        var session = try Conversation(exercise: DevelopmentExercise())
        session.simulate(.rejectNext)
        session.draft = "Rejected sample"
        session.postDemo(at: "09:00")
        XCTAssertEqual(session.exercise?.view.receipts.last?.status, .rejected)
        let id = try XCTUnwrap(session.exercise?.recoverable)
        session.draft = "B"
        session.simulate(.recover(id))
        XCTAssertEqual(session.draft, "B")
        session.draft = ""
        session.simulate(.recover(id))
        XCTAssertEqual(session.draft, "Rejected sample")
        XCTAssertNil(session.exercise?.recoverable)
        XCTAssertEqual(session.exercise?.confirmedRuns, 0)
        XCTAssertTrue(session.canPost)
    }

    func testReaderCannotInferSendFromWorkerAndRevocationBlocksAdmission() throws {
        let host = FictionalHost()
        let writer = try host.claim()
        let client = try ScratchCheckpoint().open(host.stream, fresh: true)
        host.maySubmit = false
        try catchUp(client) { try host.read($0) }
        try client.edit("A", replacing: 0)
        XCTAssertTrue(client.presentation(in: "a").historyVisible)
        assertReplicaError(.blocked, try client.handOff(version: 1))
        host.maySubmit = true
        try catchUp(client) { try host.read($0) }
        let submission = try client.handOff(version: 1)
        host.maySubmit = false
        assertReplicaError(.blocked, try host.accept(submission, from: writer))
        XCTAssertEqual(host.calls, 0)
    }

    func testBusyAuthorityAndStaleRunEmissionAreFenced() throws {
        let host = FictionalHost()
        let writer = try host.claim()
        let client = try ScratchCheckpoint().open(host.stream, fresh: true)
        try catchUp(client) { try host.read($0) }
        try client.edit("A", replacing: 0)
        let sent = try client.handOff(version: 1)
        try host.accept(sent, from: writer)
        let other = try ScratchCheckpoint().open(host.stream, fresh: true)
        try catchUp(other) { try host.read($0) }
        try other.edit("B", replacing: 0)
        assertReplicaError(.blocked, try other.handOff(version: 1))
        host.restart()
        assertReplicaError(.blocked, try host.emit(.insert(.answer, time: "09:01", text: "Late"), for: sent.admission, from: writer))
        XCTAssertEqual(host.changes.count, 1)
    }

    func testSameSequenceAndIdentityWithConflictingPayloadCannotSneakThrough() throws {
        let host = FictionalHost()
        host.publish(.insert(.answer, time: "09:00", text: "Original"))
        let client = try ScratchCheckpoint().open(host.stream, fresh: true)
        try catchUp(client) { try host.read($0) }
        let request = try XCTUnwrap(client.requestRead())
        let change = Change(sequence: 1, identity: host.changes[0].identity, body: .erase(1))
        let page = ReplayPage(requestID: request.id, stream: host.stream, epoch: host.epoch, head: 1,
                              changes: [change], receipt: nil, grant: .allowOffline, writerReady: true)
        assertReplicaError(.invalidHistory, try client.receive(page))
        XCTAssertFalse(client.presentation(in: "a").historyVisible)
    }

    func testDecodableButInconsistentCheckpointCannotRearmOrDuplicateRows() throws {
        let disk = try ScratchCheckpoint()
        let host = FictionalHost()
        _ = try host.claim()
        host.publish(.insert(.answer, time: "10:00", text: "Sample"))
        let client = try disk.open(host.stream, fresh: true)
        try catchUp(client) { try host.read($0) }
        try client.edit("A", replacing: 0)
        _ = try client.handOff(version: 1)
        let original = try XCTUnwrap(JSONSerialization.jsonObject(with: disk.bytes()) as? [String: Any])
        var edited = original
        edited["draft"] = ["version": 1, "text": "A"]
        var duplicated = original
        var timeline = try XCTUnwrap(original["timeline"] as? [String: Any])
        let rows = try XCTUnwrap(timeline["rows"] as? [[String: Any]])
        timeline["rows"] = rows + rows
        duplicated["timeline"] = timeline
        for invalid in [edited, duplicated] {
            let payload = try JSONSerialization.data(withJSONObject: invalid)
            assertReplicaError(.checkpoint, try SessionReplica(stream: host.stream, restoring: payload) { _ in })
        }
    }
}
