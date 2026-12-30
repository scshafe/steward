import Foundation
import XCTest
@testable import StewardCore

final class ReplayTests: XCTestCase {
    func testIndependentWindowAnchorsThroughPagingRestartAndSuccessiveErasures() throws {
        let host = FictionalHost()
        let disk = try ScratchCheckpoint()
        var client = try disk.open(host.stream, fresh: true)
        for title in ["Kite", "Ribbon", "Erased field note", "Cloud", "Sky"] {
            host.publish(.insert(.answer, time: "09:00", text: title))
        }
        try catchUp(client) { try host.read($0) }
        try client.pin(3, in: "left")
        try client.pin(5, in: "right")
        client.disconnect()
        host.publish(.erase(3))
        host.publish(.insert(.answer, time: "09:21", text: "New tail"))
        client = try disk.open(host.stream)
        XCTAssertNil(client.presentation(in: "left").anchor)
        let positions = try catchUp(client) { try host.read($0, limit: 1) }
        XCTAssertEqual(positions, [5, 6])
        XCTAssertEqual(client.presentation(in: "left").anchor, 2)
        XCTAssertEqual(client.presentation(in: "right").anchor, 5)
        XCTAssertFalse(try XCTUnwrap(String(data: disk.bytes(), encoding: .utf8)).contains("Erased field note"))
        assertReplicaError(.staleCallback, try client.pin(3, in: "left"))
        try client.pin(1, in: "left")
        host.publish(.erase(1))
        try catchUp(client) { try host.read($0) }
        XCTAssertEqual(client.presentation(in: "left").anchor, 2, "first surviving successor")
        XCTAssertEqual(client.presentation(in: "right").anchor, 5)
        for id in [2, 4, 5, 7] { host.publish(.erase(id)) }
        try catchUp(client) { try host.read($0, limit: 1) }
        XCTAssertNil(client.presentation(in: "left").anchor)
        XCTAssertNil(client.presentation(in: "right").anchor)
        XCTAssertTrue(client.presentation(in: "right").events.isEmpty)
    }

    func testMissedStreamingAndToolSnapshotsConvergeWithoutDuplicateRows() throws {
        let host = FictionalHost()
        let disk = try ScratchCheckpoint()
        var client = try disk.open(host.stream, fresh: true)
        let text = host.publish(.insert(.answer, time: "10:05", text: "Wind", partial: true))
        let tool = host.publish(.insert(.tool, time: "10:06", text: "1 of 3", title: "Sample check", partial: true))
        host.publish(.appendAnswer(text, " from the north"))
        host.publish(.replaceTool(tool, "2 of 3"))
        try catchUp(client) { try host.read($0) }
        let partial = client.presentation(in: "chat")
        XCTAssertEqual(partial.provisional, [text, tool])
        XCTAssertEqual(partial.events.map(\.source), ["Wind from the north", "2 of 3"])
        try client.pin(text, in: "chat")
        client.disconnect()
        host.publish(.appendAnswer(text, "…"))
        host.publish(.finish(tool, "3 complete"))
        host.publish(.finish(text, "**Wind** from the west."))
        let first = try XCTUnwrap(client.requestRead())
        XCTAssertEqual(first.after, 4)
        XCTAssertNil(try client.requestRead(), "concurrent wake signal joins the outstanding read")
        let next = try XCTUnwrap(client.receive(host.read(first, limit: 1)))
        XCTAssertEqual(next.after, 5)
        XCTAssertEqual(client.presentation(in: "chat").connection, .reconnecting)
        XCTAssertFalse(client.presentation(in: "chat").historyVisible)
        client = try disk.open(host.stream) // app stopped before the next page arrived
        let positions = try catchUp(client) { request in
            // Another event arrives between the first high-water mark and tail.
            if request.after == 6 { host.publish(.insert(.proposal, time: "10:07", text: "Pack the kite?")) }
            return try host.read(request, limit: 1)
        }
        XCTAssertEqual(positions, [5, 6, 7])
        let view = client.presentation(in: "chat")
        XCTAssertEqual(view.anchor, text)
        XCTAssertTrue(view.provisional.isEmpty)
        XCTAssertEqual(view.events.map(\.source), ["**Wind** from the west.", "3 complete", "Pack the kite?"])
        XCTAssertEqual(view.activity.map(\.id), [tool])
        let newReader = try ScratchCheckpoint().open(host.stream, fresh: true)
        try catchUp(newReader) { try host.read($0, limit: 32) }
        XCTAssertEqual(newReader.presentation(in: "other").events, view.events)
        XCTAssertEqual(host.calls, 0)
    }

    func testOfflineVisibilityExpiresIndependentlyOfDraftReceiptsAndConnection() throws {
        let disk = try ScratchCheckpoint()
        let host = FictionalHost()
        _ = try host.claim()
        host.publish(.insert(.tool, time: "10:00", text: "Synthetic result", title: "Activity"))
        var client = try disk.open(host.stream, fresh: true)
        try catchUp(client) { try host.read($0) }
        try client.pin(1, in: "feed")
        try client.edit("Paper kite", replacing: 0)
        let admission = try client.handOff(version: 1).admission
        client.disconnect()
        try client.edit("Unsent sketch", replacing: 2)
        let offline = client.presentation(in: "feed")
        XCTAssertEqual(offline.connection, .offline)
        XCTAssertFalse(offline.historyVisible)
        XCTAssertTrue(offline.events.isEmpty && offline.activity.isEmpty && offline.provisional.isEmpty)
        XCTAssertNil(offline.anchor)
        XCTAssertEqual(offline.draft.text, "Unsent sketch")
        XCTAssertEqual(offline.receipts.first?.admission, admission)
        assertReplicaError(.blocked, try client.pin(1, in: "feed"))
        host.grant = .allowOffline
        try catchUp(client) { try host.read($0) }
        client.disconnect()
        XCTAssertEqual(client.presentation(in: "feed").activity.count, 1)
        XCTAssertFalse(client.presentation(in: "feed").canSubmit)
        client.expireHistoryAccess()
        XCTAssertFalse(client.presentation(in: "feed").historyVisible)
        try catchUp(client) { try host.read($0) }
        let stale = try host.read(XCTUnwrap(client.requestRead()))
        client.expireHistoryAccess()
        assertReplicaError(.staleCallback, try client.receive(stale))
        let hidden = client.presentation(in: "feed")
        XCTAssertEqual(hidden.connection, .connected)
        XCTAssertFalse(hidden.historyVisible)
        XCTAssertEqual(hidden.draft, offline.draft)
        XCTAssertEqual(hidden.receipts, offline.receipts)
        try catchUp(client) { try host.read($0) }
        client = try disk.open(host.stream)
        XCTAssertFalse(client.presentation(in: "feed").historyVisible, "offline grant cannot survive relaunch")
        XCTAssertEqual(client.draft, offline.draft)
    }

    func testDuplicatesGapsAndConflictingIdentitiesDoNotOverwriteAcceptedHistory() throws {
        let host = FictionalHost()
        let disk = try ScratchCheckpoint()
        var client = try disk.open(host.stream, fresh: true)
        host.publish(.insert(.answer, time: "11:00", text: "Kite"))
        try catchUp(client) { try host.read($0) }
        host.publish(.insert(.tool, time: "11:01", text: "Paper"))
        func deliver(_ changes: [Change], head: Int) throws {
            let id = try XCTUnwrap(client.requestRead()).id
            let page = ReplayPage(requestID: id, stream: host.stream, epoch: host.epoch, head: head,
                                  changes: changes, receipt: nil, grant: .currentConnection, writerReady: false)
            _ = try client.receive(page)
        }
        try deliver(host.changes + [host.changes[1]], head: 2)
        XCTAssertEqual(client.presentation(in: "a").events.count, 2)
        let before = try disk.bytes()
        let invalid: [[Change]] = [
            [Change(sequence: 1, identity: UUID(), body: .erase(2))],
            [Change(sequence: 3, identity: host.changes[0].identity, body: .erase(2))],
            [Change(sequence: 4, identity: UUID(), body: .erase(1))],
            [Change(sequence: 3, identity: UUID(), body: .erase(2)),
             Change(sequence: 4, identity: UUID(), body: .replaceTool(2, "Revived"))],
            [Change(sequence: 3, identity: UUID(), body: .appendAnswer(1, "late"))],
            []
        ]
        for changes in invalid {
            client = try disk.open(host.stream)
            assertReplicaError(.invalidHistory, try deliver(changes, head: 4))
            XCTAssertTrue(client.presentation(in: "a").attention)
            XCTAssertFalse(client.presentation(in: "a").historyVisible)
            XCTAssertEqual(client.cursor, 2)
            XCTAssertEqual(try disk.bytes(), before)
        }
    }

    func testInterruptedPageReplacementResumesOnlyFromDurablePosition() throws {
        for failure in [ScratchCheckpoint.Failure.beforeReplace, .afterReplace] {
            let host = FictionalHost()
            let disk = try ScratchCheckpoint()
            var client = try disk.open(host.stream, fresh: true)
            host.publish(.insert(.owner, time: "10:00", text: "Fictional"))
            try catchUp(client) { try host.read($0) }
            try client.edit("Unsent", replacing: 0)
            host.publish(.erase(1))
            host.publish(.insert(.answer, time: "10:05", text: "Blue sky"))
            disk.fail = failure
            let page = try host.read(XCTUnwrap(client.requestRead()), limit: 1)
            assertReplicaError(.checkpoint, try client.receive(page))
            XCTAssertFalse(client.presentation(in: "first").historyVisible)
            disk.fail = nil
            client = try disk.open(host.stream)
            XCTAssertEqual(client.cursor, failure == .beforeReplace ? 1 : 2)
            try catchUp(client) { try host.read($0) }
            XCTAssertEqual(client.presentation(in: "first").events.map(\.source), ["Blue sky"])
            XCTAssertEqual(client.draft.text, "Unsent")
        }
    }

    func testCheckpointAndDeliveryCannotSwitchStreamsOrSilentlyReset() throws {
        let disk = try ScratchCheckpoint()
        let host = FictionalHost()
        let other = FictionalHost()
        let client = try disk.open(host.stream, fresh: true)
        try client.edit("Scoped draft", replacing: 0)
        assertReplicaError(.wrongStream, try disk.open(other.stream))
        assertReplicaError(.checkpoint, try SessionReplica(stream: host.stream, restoring: Data([1])) { _ in })
        let request = try XCTUnwrap(client.requestRead())
        let wrong = ReplayPage(requestID: request.id, stream: other.stream, epoch: 1, head: 0,
                               changes: [], receipt: nil, grant: .allowOffline, writerReady: true)
        assertReplicaError(.wrongStream, try client.receive(wrong))
        XCTAssertTrue(client.presentation(in: "window").attention)
        XCTAssertEqual(try disk.open(host.stream).draft.text, "Scoped draft")
    }
}
