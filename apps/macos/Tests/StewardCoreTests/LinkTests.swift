import Foundation
import XCTest
@testable import StewardCore

final class LinkTests: XCTestCase {
    func testOverlappingSleepWifiAndPrivateRouteLossResumeOneReadAndNeverResubmit() throws {
        typealias Reason = SessionReplica.Interruption
        let orders: [[Reason]] = [[.sleep, .wifi, .privateRoute], [.wifi, .privateRoute, .sleep],
                                  [.privateRoute, .sleep, .wifi]]
        for order in orders {
            let host = FictionalHost()
            let writer = try host.claim()
            let client = try ScratchCheckpoint().open(host.stream, fresh: true)
            try catchUp(client) { try host.read($0) }
            try client.edit("A", replacing: 0)
            let sent = try client.handOff(version: 1)
            try host.accept(sent, from: writer)
            let lost = try host.read(XCTUnwrap(client.requestRead()))
            for cause in orders[0] { XCTAssertNil(try client.setInterruption(cause, active: true)) }
            try client.edit("B", replacing: 2)
            host.publish(.insert(.tool, time: "10:00", text: "Activity while asleep"))
            try host.finish(sent.admission, from: writer)
            for cause in order.dropLast() {
                XCTAssertNil(try client.setInterruption(cause, active: false))
                XCTAssertNil(try client.requestRead())
                XCTAssertEqual(client.presentation(in: "mac").connection, .offline)
            }
            let only = try XCTUnwrap(client.setInterruption(order[2], active: false))
            XCTAssertEqual(only.lookup, sent.admission)
            XCTAssertEqual(only.after, 0)
            XCTAssertEqual(client.presentation(in: "mac").connection, .reconnecting)
            XCTAssertNil(try client.setInterruption(order[2], active: false))
            XCTAssertNil(try client.requestRead())
            assertReplicaError(.staleCallback, try client.receive(lost))
            XCTAssertNil(try client.receive(host.read(only)))
            let view = client.presentation(in: "mac")
            XCTAssertEqual(view.connection, .connected)
            XCTAssertEqual(view.receipts.first?.status, .settled)
            XCTAssertEqual(view.activity.first?.source, "Activity while asleep")
            XCTAssertEqual(view.draft.text, "B")
            XCTAssertTrue(view.canSubmit)
            XCTAssertEqual(host.calls, 1)
            XCTAssertEqual(host.claims, 1)
        }
    }

    func testStatusOnlyAccessPreservesDraftWithoutRevealingOrAcknowledgingMissedHistory() throws {
        let disk = try ScratchCheckpoint()
        let host = FictionalHost()
        let writer = try host.claim()
        host.publish(.insert(.answer, time: "08:30", text: "Cached sample"))
        var client = try disk.open(host.stream, fresh: true)
        try catchUp(client) { try host.read($0) }
        try client.edit("A", replacing: 0)
        let sent = try client.handOff(version: 1)
        try host.accept(sent, from: writer)
        client.disconnect()
        try client.edit("B", replacing: 2)
        host.publish(.erase(1))
        host.publish(.insert(.answer, time: "09:30", text: "Missed sample"))
        try host.finish(sent.admission, from: writer)
        host.grant = .withheld
        XCTAssertEqual(try catchUp(client) { try host.read($0) }, [1])
        let hidden = client.presentation(in: "chat")
        XCTAssertEqual(hidden.connection, .connected)
        XCTAssertTrue(hidden.attention)
        XCTAssertEqual(hidden.receipts.first?.status, .settled)
        XCTAssertFalse(hidden.historyVisible)
        XCTAssertFalse(hidden.canSubmit)
        XCTAssertTrue(hidden.events.isEmpty)
        XCTAssertEqual(hidden.draft.text, "B")
        XCTAssertFalse(try XCTUnwrap(String(data: disk.bytes(), encoding: .utf8)).contains("Missed sample"))
        client = try disk.open(host.stream)
        XCTAssertEqual(client.cursor, 1)
        host.grant = .currentConnection
        XCTAssertEqual(try catchUp(client) { try host.read($0, limit: 1) }, [1, 2, 3])
        let restored = client.presentation(in: "chat")
        XCTAssertEqual(restored.events.map(\.source), ["A", "Missed sample"])
        XCTAssertEqual(restored.draft, hidden.draft)
        XCTAssertTrue(restored.canSubmit)
        XCTAssertEqual(host.calls, 1)
    }

    func testOldEpochOrHeadCannotReauthorizeHistoryOnNewRequest() throws {
        let host = FictionalHost()
        let disk = try ScratchCheckpoint()
        host.restart()
        host.publish(.insert(.answer, time: "10:00", text: "New sample"))
        let initial = try disk.open(host.stream, fresh: true)
        try catchUp(initial) { try host.read($0) }
        for (epoch, head) in [(1, 1), (2, 0)] {
            let client = try disk.open(host.stream)
            let request = try XCTUnwrap(client.requestRead())
            let stale = ReplayPage(requestID: request.id, stream: host.stream, epoch: epoch, head: head,
                                   changes: [], receipt: nil, grant: .allowOffline, writerReady: true)
            assertReplicaError(.invalidHistory, try client.receive(stale))
            XCTAssertTrue(client.presentation(in: "mac").attention)
            XCTAssertFalse(client.presentation(in: "mac").historyVisible)
        }
    }
}
