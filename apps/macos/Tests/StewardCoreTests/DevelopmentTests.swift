import Foundation
import XCTest
@testable import StewardCore

final class DevelopmentTests: XCTestCase {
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
