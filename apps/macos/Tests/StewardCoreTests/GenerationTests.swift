import Foundation
import XCTest
@testable import StewardCore

final class GenerationTests: XCTestCase {
    func testSidebarPreviewAndAnchorUseDistinctLifetimes() throws {
        var desk = Desk()
        let index = desk.sessions.count - 1
        desk.select(index)
        desk.sessions[index].draft = "Unsent"
        let captured = desk.sessions[index]
        desk.select(0)
        XCTAssertFalse(desk.sessions[index].acceptsEditor(captured))
        desk.select(index)
        desk.sessions[index].updateDraft("Late", from: captured)
        let editor = desk.sessions[index]
        desk.sessions[index].preview = true
        desk.sessions[index].updateDraft("", from: editor)
        XCTAssertEqual(desk.sessions[index].draft, "Unsent")
        let menu = try XCTUnwrap(desk.sessions[index].exercise)
        desk.sessions[index].anchor = 1
        desk.sessions[index].simulate(.dropNextAck, from: menu)
        XCTAssertTrue(try XCTUnwrap(desk.sessions[index].exercise).dropNextAck)
    }
    private func fixture() -> FictionalHost {
        let host = FictionalHost()
        host.publish(.insert(.answer, time: "09:00", text: "First"))
        host.publish(.insert(.answer, time: "09:01", text: "Second"))
        host.publish(.erase(1))
        return host
    }

    func testLaterErasureCannotMaskBrokenEarlierPromiseAfterRestart() throws {
        for omitMark in [false, true] {
            let host = fixture(), disk = try ScratchCheckpoint()
            var client = try disk.open(host.stream, fresh: true)
            let initial = try XCTUnwrap(client.requestRead())
            XCTAssertNotNil(try client.receive(host.read(initial, limit: 2)))
            XCTAssertFalse(client.presentation(in: "desk").historyVisible)
            client = try disk.open(host.stream)
            let read = try XCTUnwrap(client.requestRead())
            host.publish(.erase(2))
            let substitute = Change(sequence: 3, identity: host.changes[2].identity,
                                    body: .insert(.answer, time: "09:02", text: "Third"))
            let bad = ReplayPage(requestID: read.id, stream: host.stream, epoch: 1, head: 4,
                                 changes: [substitute, host.changes[3]], receipt: nil, grant: .currentConnection,
                                 writerReady: true, latestErasure: omitMark ? nil : 4)
            let previous = try disk.bytes()
            assertReplicaError(.invalidHistory, try client.receive(bad))
            XCTAssertEqual(client.cursor, 2)
            XCTAssertEqual(try disk.bytes(), previous)
            XCTAssertTrue(client.presentation(in: "desk").events.isEmpty)
        }
    }

    func testSeveralPromisesAcrossWithdrawalDuplicatesMissingMarkAndLaterHead() throws {
        let host = fixture(), disk = try ScratchCheckpoint()
        var client = try disk.open(host.stream, fresh: true)
        host.grant = .withheld
        try catchUp(client) { try host.read($0) } // promise 3
        host.publish(.erase(2))
        for _ in 0..<3 { try catchUp(client) { try host.read($0) } } // repeat promise 4
        client = try disk.open(host.stream)
        let later = host.publish(.insert(.answer, time: "09:03", text: "Also removed"))
        host.publish(.erase(later))
        try catchUp(client) { try host.read($0) } // promise 6
        XCTAssertEqual(client.cursor, 0)
        client = try disk.open(host.stream)
        host.grant = .currentConnection
        let read = try XCTUnwrap(client.requestRead())
        let overlapping = ReplayPage(requestID: read.id, stream: host.stream, epoch: 1, head: 6,
                                     changes: Array(host.changes.prefix(3)) + [host.changes[2]], receipt: nil,
                                     grant: .currentConnection, writerReady: false)
        XCTAssertNotNil(try client.receive(overlapping))
        XCTAssertFalse(client.presentation(in: "desk").historyVisible)
        client = try disk.open(host.stream)
        host.publish(.insert(.answer, time: "09:04", text: "Survivor"))
        let next = try XCTUnwrap(client.requestRead())
        let missing = ReplayPage(requestID: next.id, stream: host.stream, epoch: 1, head: 7,
                                 changes: Array(host.changes[2...5]), receipt: nil, grant: .currentConnection,
                                 writerReady: false)
        let tail = try XCTUnwrap(client.receive(missing))
        XCTAssertFalse(client.presentation(in: "desk").historyVisible)
        XCTAssertNil(try client.receive(host.read(tail)))
        XCTAssertEqual(client.presentation(in: "desk").events.map(\.source), ["Survivor"])
    }

    func testPromiseBudgetCannotEvictOldEvidenceOrResetOnReopen() throws {
        let host = FictionalHost(), disk = try ScratchCheckpoint()
        host.grant = .withheld
        var client = try disk.open(host.stream, fresh: true)
        try client.edit("Draft", replacing: 0)
        for _ in 0..<Timeline.promiseLimit {
            let row = host.publish(.insert(.answer, time: "09:00", text: "Sample"))
            host.publish(.erase(row))
            try catchUp(client) { try host.read($0) }
        }
        client = try disk.open(host.stream)
        try catchUp(client) { try host.read($0) } // same promise is free
        let row = host.publish(.insert(.answer, time: "09:00", text: "Last"))
        host.publish(.erase(row))
        assertReplicaError(.resyncRequired, try catchUp(client) { try host.read($0) })
        client = try disk.open(host.stream)
        assertReplicaError(.unavailable, try client.requestRead())
        XCTAssertFalse(client.presentation(in: "desk").historyVisible)
        XCTAssertEqual(client.draft.text, "Draft")
    }

    func testOldReaderCannotReopenTickSubmitOrRevokeCurrentReader() throws {
        var current = try Conversation(exercise: DevelopmentExercise())
        current.draft = "A"
        var old = current
        current.simulate(.reloadReader)
        current.simulate(.tick)
        current.draft = "Current"
        old.simulate(.reloadReader)
        old.simulate(.tick)
        old.draft = "Late"
        old.postDemo(at: "09:00")
        current.draft = "Next"
        XCTAssertFalse(try XCTUnwrap(current.exercise).stopped)
        XCTAssertEqual(current.draft, "Next")
        XCTAssertTrue(old.events.isEmpty)
        current.postDemo(at: "09:00")
        var running = current
        let previous = try XCTUnwrap(current.exercise)
        current.simulate(.reloadReader)
        for action in [DevelopmentExercise.Action.tick, .toggleHistory, .interrupt, .reconnect, .rejectNext,
                       .dropNextAck, .reloadReader, .recover(UUID()), .tick] {
            running.simulate(action)
            current.simulate(action, from: previous) // callback resolves a live binding
        }
        for _ in 0..<9 { current.simulate(.tick) }
        current.draft = "Still here"
        current.simulate(.reloadReader)
        current.simulate(.tick)
        XCTAssertEqual(current.draft, "Still here")
        XCTAssertEqual(current.exercise?.confirmedRuns, 1)
        XCTAssertEqual(current.exercise?.stopped, false)
        XCTAssertTrue(current.canPost)
        XCTAssertEqual(current.events.filter { $0.kind == .owner }.map(\.source), ["Next"])
        XCTAssertEqual(current.activity.count, 2, "exactly one new tool row")
    }

    func testContinuousEditorCannotCrossSubmissionOrDisplaceRecoveredDraft() throws {
        var current = try Conversation(exercise: DevelopmentExercise())
        current.simulate(.rejectNext)
        let editing = current
        current.updateDraft("A", from: editing)
        current.updateDraft("AB", from: editing)
        XCTAssertEqual(current.draft, "AB")
        current.postDemo(at: "09:00")
        current.updateDraft("Late", from: editing)
        XCTAssertTrue(current.draft.isEmpty)
        let fresh = current
        current.simulate(.recover(try XCTUnwrap(current.exercise?.recoverable)))
        current.updateDraft("Later", from: fresh)
        XCTAssertEqual(current.draft, "AB")
    }

    func testCurrentBindingCannotReviveCapturedEditOrCopyAfterReloadOrRegrant() throws {
        for replace in [false, true] {
            var current = try Conversation(exercise: DevelopmentExercise())
            current.draft = "```swift\nlet kite = 4\n```"
            current.postDemo(at: "09:00")
            for _ in 0..<7 { current.simulate(.tick) }
            let answer = try XCTUnwrap(current.events.last)
            let code = try XCTUnwrap(current.events.first { $0.kind == .owner })
            XCTAssertEqual(current.code(for: code, block: 0), "let kite = 4")
            let editor = current
            current.simulate(replace ? .reloadReader : .toggleHistory)
            XCTAssertNil(current.source(for: answer))
            current.simulate(.tick)
            if !replace { current.simulate(.toggleHistory); current.simulate(.tick) }
            XCTAssertFalse(current.acceptsEditor(editor))
            current.updateDraft("Stale setter", from: editor)
            XCTAssertTrue(current.draft.isEmpty)
            XCTAssertNil(current.source(for: answer))
            XCTAssertNil(current.code(for: code, block: 0))
            XCTAssertFalse(current.startDraft(from: answer))
            let fresh = try XCTUnwrap(current.events.last)
            XCTAssertEqual(fresh.id, answer.id)
            XCTAssertEqual(current.source(for: fresh), answer.source)
            XCTAssertEqual(current.code(for: try XCTUnwrap(current.events.first { $0.kind == .owner }), block: 0), "let kite = 4")
            XCTAssertTrue(current.startDraft(from: fresh))
        }
    }
}
