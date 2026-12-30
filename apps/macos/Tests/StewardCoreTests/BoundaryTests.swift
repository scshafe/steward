import Foundation
import XCTest
@testable import StewardCore

final class BoundaryTests: XCTestCase {
    func testMovingHeadCrossesFixedBoundaryAndKeepsDeliveringInOrder() throws {
        let host = FictionalHost()
        _ = try host.claim()
        let client = try ScratchCheckpoint().open(host.stream, fresh: true)
        let row = host.publish(.insert(.answer, time: "09:00", text: "", partial: true))
        try catchUp(client) { try host.read($0) }
        try client.pin(row, in: "desk")
        try client.edit("Unsent", replacing: 0)
        for _ in 0..<5 { host.publish(.appendAnswer(row, "a")) }
        var read = try XCTUnwrap(client.requestRead())
        for page in 1...40 {
            read = try XCTUnwrap(client.receive(host.read(read, limit: 4)))
            for _ in 0..<4 { host.publish(.appendAnswer(row, "a")) }
            let view = client.presentation(in: "desk")
            XCTAssertEqual(client.cursor, 1 + page * 4)
            XCTAssertEqual(view.draft.text, "Unsent")
            XCTAssertTrue(view.behind)
            XCTAssertFalse(view.canSubmit, "never submit against a lagging head")
            XCTAssertEqual(view.historyVisible, page >= 2)
            if page >= 2 {
                XCTAssertEqual(view.connection, .connected)
                XCTAssertEqual(view.anchor, row)
                XCTAssertEqual(view.events.first?.source, String(repeating: "a", count: page * 4))
            }
        }
        XCTAssertEqual(client.cursor, 161)
        XCTAssertEqual(host.changes.count, 166)
        while let next = try client.receive(host.read(read)) { read = next }
        XCTAssertEqual(client.cursor, 166)
        XCTAssertTrue(client.presentation(in: "desk").canSubmit)
        XCTAssertEqual(host.calls, 0)
    }

    func testFutureErasureAndWithdrawalOverrideFrozenBoundary() throws {
        let host = FictionalHost()
        let client = try ScratchCheckpoint().open(host.stream, fresh: true)
        host.publish(.insert(.owner, time: "09:00", text: "Withdrawn"))
        host.publish(.insert(.answer, time: "09:01", text: "Keep"))
        let first = try XCTUnwrap(client.requestRead())
        let second = try XCTUnwrap(client.receive(host.read(first, limit: 1)))
        host.publish(.erase(1))
        let third = try XCTUnwrap(client.receive(host.read(second, limit: 1)))
        XCTAssertFalse(client.presentation(in: "desk").historyVisible)
        let delayed = try host.read(third)
        client.expireHistoryAccess()
        assertReplicaError(.staleCallback, try client.receive(delayed))
        host.grant = .withheld
        try catchUp(client) { try host.read($0) }
        XCTAssertEqual(client.cursor, 2)
        XCTAssertTrue(client.presentation(in: "desk").events.isEmpty)
        host.grant = .currentConnection
        try catchUp(client) { try host.read($0) }
        XCTAssertEqual(client.presentation(in: "desk").events.map(\.source), ["Keep"])
    }

    func testRegressedOrUnfulfilledErasureWatermarkStopsDisclosure() throws {
        let host = FictionalHost()
        host.publish(.insert(.owner, time: "09:00", text: "First"))
        host.publish(.erase(1))
        for contradict in [true, false] {
            let client = try ScratchCheckpoint().open(host.stream, fresh: true)
            let first = try XCTUnwrap(client.requestRead())
            let second = try XCTUnwrap(client.receive(host.read(first, limit: 1)))
            let falseChange = Change(sequence: 2, identity: host.changes[1].identity,
                                     body: .insert(.answer, time: "09:01", text: "Not an erasure"))
            let bad = ReplayPage(requestID: second.id, stream: host.stream, epoch: 1, head: 2,
                                 changes: [falseChange], receipt: nil, grant: .allowOffline, writerReady: true,
                                 latestErasure: contradict ? 2 : 0)
            assertReplicaError(.invalidHistory, try client.receive(bad))
            XCTAssertEqual(client.cursor, 1)
            XCTAssertFalse(client.presentation(in: "desk").historyVisible)
        }
    }

    func testAllHistoricalChangeKindsCanRepeatAfterErasureAndRestartButCannotChange() throws {
        let disk = try ScratchCheckpoint()
        let host = FictionalHost()
        var client = try disk.open(host.stream, fresh: true)
        let row = host.publish(.insert(.answer, time: "09:00", text: "First part", partial: true))
        host.publish(.appendAnswer(row, " more"))
        host.publish(.finish(row, "First final"))
        let tool = host.publish(.insert(.tool, time: "09:01", text: "Start", partial: true))
        host.publish(.replaceTool(tool, "Middle"))
        host.publish(.finish(tool, "Done"))
        host.publish(.erase(row))
        try catchUp(client) { try host.read($0) }
        func repeatChange(_ value: Change) throws {
            let request = try XCTUnwrap(client.requestRead())
            let page = ReplayPage(requestID: request.id, stream: host.stream, epoch: 1, head: 7,
                                  changes: [value], receipt: nil, grant: .currentConnection, writerReady: false)
            _ = try client.receive(page)
        }
        for change in host.changes {
            client = try disk.open(host.stream)
            try repeatChange(change)
            XCTAssertEqual(client.presentation(in: "desk").events.map(\.source), ["Done"])
            let data = try XCTUnwrap(String(data: disk.bytes(), encoding: .utf8))
            for text in ["First part", "First final", "Middle"] { XCTAssertFalse(data.contains(text)) }
            let conflict = Change(sequence: change.sequence, identity: change.identity, body: .finish(tool, "Different"))
            assertReplicaError(.invalidHistory, try repeatChange(conflict))
            XCTAssertFalse(client.presentation(in: "desk").historyVisible)
        }
    }

    func testOnlyExactAdmissionReturnsStatusEvenWithoutHistory() throws {
        let host = FictionalHost()
        let writer = try host.claim()
        let a = Admission(id: UUID(), stream: host.stream, epoch: 1, head: 0, draftVersion: 1)
        try host.accept(Submission(admission: a, text: "A"), from: writer)
        host.grant = .withheld
        let other = FictionalHost().stream
        for wrong in [Admission(id: a.id, stream: other, epoch: 99, head: 99, draftVersion: 99),
                      Admission(id: a.id, stream: a.stream, epoch: 1, head: 0, draftVersion: 2),
                      Admission(id: a.id, stream: a.stream, epoch: 1, head: 1, draftVersion: 1),
                      Admission(id: a.id, stream: a.stream, epoch: 2, head: 0, draftVersion: 1)] {
            assertReplicaError(.invalidHistory, try host.read(ReadRequest(stream: host.stream, after: 0, lookup: wrong)))
        }
        let page = try host.read(ReadRequest(stream: host.stream, after: 0, lookup: a))
        XCTAssertEqual(page.receipt?.status, .accepted)
        XCTAssertTrue(page.changes.isEmpty)
    }

    func testRacingHandoffDenialSurvivesRelaunchWithoutArmingAOrOverwritingB() throws {
        let host = FictionalHost()
        let writer = try host.claim()
        let disk = try ScratchCheckpoint()
        let left = try ScratchCheckpoint().open(host.stream, fresh: true)
        var right = try disk.open(host.stream, fresh: true)
        for client in [left, right] { try catchUp(client) { try host.read($0) } }
        try left.edit("Winner", replacing: 0)
        try right.edit("Refused draft", replacing: 0)
        let a = try left.handOff(version: 1)
        try host.accept(a, from: writer)
        let b = try right.handOff(version: 1)
        assertReplicaError(.blocked, try host.accept(b, from: writer))
        try host.finish(a.admission, from: writer)
        right = try disk.open(host.stream)
        host.grant = .withheld
        try catchUp(right) { try host.read($0) }
        XCTAssertEqual(right.presentation(in: "desk").receipts.last?.status, .rejected)
        XCTAssertFalse(try XCTUnwrap(String(data: disk.bytes(), encoding: .utf8)).contains(b.text))
        assertReplicaError(.blocked, try right.restoreRejected(b.admission.id, replacing: 2))
        try right.edit("B", replacing: 2)
        right = try disk.open(host.stream)
        host.grant = .currentConnection
        try catchUp(right) { try host.read($0) }
        XCTAssertTrue(right.presentation(in: "desk").canSubmit)
        assertReplicaError(.blocked, try right.restoreRejected(b.admission.id, replacing: 3))
        XCTAssertEqual(right.draft.text, "B")
        try right.edit("", replacing: 3)
        right = try disk.open(host.stream)
        try catchUp(right) { try host.read($0) }
        XCTAssertFalse(right.presentation(in: "desk").canSubmit)
        try right.restoreRejected(b.admission.id, replacing: 4)
        XCTAssertEqual(right.draft, Draft(version: 5, text: b.text))
        XCTAssertEqual(host.calls, 1)
        XCTAssertNotEqual(try right.handOff(version: 5).admission.id, b.admission.id)
    }

    func testFalseDenialOrMismatchedBodyCannotRearm() throws {
        for accepted in [true, false] {
            let host = FictionalHost()
            let writer = try host.claim()
            let client = try ScratchCheckpoint().open(host.stream, fresh: true)
            try catchUp(client) { try host.read($0) }
            try client.edit("Sample", replacing: 0)
            let sent = try client.handOff(version: 1)
            if accepted {
                try host.accept(sent, from: writer)
                try catchUp(client) { try host.read($0) }
            }
            let request = try XCTUnwrap(client.requestRead())
            let page = ReplayPage(requestID: request.id, stream: host.stream, epoch: 1, head: client.cursor,
                                  changes: [], receipt: Receipt(admission: sent.admission, status: .rejected),
                                  grant: .currentConnection, writerReady: true, rejectedText: accepted ? sent.text : "Changed")
            assertReplicaError(.invalidHistory, try client.receive(page))
            XCTAssertTrue(client.presentation(in: "desk").recoverable.isEmpty)
            XCTAssertFalse(client.presentation(in: "desk").canSubmit)
        }
    }

    func testOversizeDraftNeverRetiresItsVersion() throws {
        let host = FictionalHost()
        _ = try host.claim()
        let client = try ScratchCheckpoint().open(host.stream, fresh: true)
        try catchUp(client) { try host.read($0) }
        let large = String(repeating: "🪁", count: 16_001)
        try client.edit(large, replacing: 0)
        assertReplicaError(.blocked, try client.handOff(version: 1))
        XCTAssertEqual(client.draft.text, large)
        try client.edit(" \u{0085}\u{FEFF}\u{3000}", replacing: 1)
        assertReplicaError(.blocked, try client.handOff(version: 2))
        XCTAssertTrue(client.presentation(in: "desk").receipts.isEmpty)
    }
}
