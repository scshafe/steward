import Foundation
import XCTest
@testable import StewardCore

final class HandoffTests: XCTestCase {
    func testLostAcknowledgementForAWhileDraftBChangesAcrossTwoRestarts() throws {
        let disk = try ScratchCheckpoint()
        let host = FictionalHost()
        let writer = try host.claim()
        var client = try disk.open(host.stream, fresh: true)
        try catchUp(client) { try host.read($0) }
        try client.edit("First fictional kite", replacing: 0)
        let a = try client.handOff(version: 1)
        XCTAssertFalse(try XCTUnwrap(String(data: disk.bytes(), encoding: .utf8)).contains(a.text))
        try host.accept(a, from: writer)
        let lost = try host.read(XCTUnwrap(client.requestRead()))
        try client.edit("Next drawing", replacing: 2)
        client.disconnect()
        try client.edit("Next drawing, blue", replacing: 3)
        let b = client.draft
        assertReplicaError(.staleCallback, try client.receive(lost))
        client = try disk.open(host.stream)
        XCTAssertEqual(client.draft, b)
        let offline = client.presentation(in: "main")
        XCTAssertFalse(offline.canSubmit)
        XCTAssertTrue(offline.attention)
        XCTAssertEqual(offline.receipts, [Receipt(admission: a.admission, status: .unknown)])
        try catchUp(client) { try host.read($0) }
        XCTAssertEqual(client.presentation(in: "other").receipts.first?.status, .accepted)
        assertReplicaError(.blocked, try client.handOff(version: b.version))
        host.publish(.insert(.answer, time: "09:02", text: "First diagram complete"))
        try host.finish(a.admission, from: writer)
        client = try disk.open(host.stream)
        try catchUp(client) { try host.read($0) }
        let view = client.presentation(in: "main")
        XCTAssertEqual(view.draft, b)
        XCTAssertEqual(view.receipts, [Receipt(admission: a.admission, status: .settled)])
        XCTAssertEqual(view.events.map(\.source), [a.text, "First diagram complete"])
        XCTAssertTrue(view.canSubmit)
        assertReplicaError(.staleDraft, try client.handOff(version: a.admission.draftVersion))
        assertReplicaError(.blocked, try host.accept(a, from: writer))
        for _ in 0..<3 { client.disconnect(); try catchUp(client) { try host.read($0) } }
        XCTAssertEqual(host.calls, 1)
        let explicitB = try client.handOff(version: b.version)
        XCTAssertEqual(explicitB.text, b.text)
        XCTAssertNotEqual(explicitB.admission.id, a.admission.id)
        try host.accept(explicitB, from: writer)
        XCTAssertEqual(host.calls, 2)
    }

    func testNoRecordIsNotRejectionAndCannotRearmHandoff() throws {
        let disk = try ScratchCheckpoint()
        let host = FictionalHost()
        _ = try host.claim()
        var client = try disk.open(host.stream, fresh: true)
        try catchUp(client) { try host.read($0) }
        try client.edit("A", replacing: 0)
        let a = try client.handOff(version: 1) // crash before any proven dispatch
        client = try disk.open(host.stream)
        try client.edit("B", replacing: 2)
        try catchUp(client) { request in
            XCTAssertEqual(request.lookup, a.admission)
            return try host.read(request)
        }
        let view = client.presentation(in: "main")
        XCTAssertEqual(view.connection, .connected)
        XCTAssertTrue(view.attention)
        XCTAssertEqual(view.draft.text, "B")
        XCTAssertFalse(view.canSubmit)
        XCTAssertEqual(view.receipts.first?.status, .unknown)
        assertReplicaError(.blocked, try client.handOff(version: 3))
        XCTAssertEqual(host.calls, 0)
    }

    func testAtomicReplacementFailureBeforeOrAfterCommitNeverReturnsCommand() throws {
        for failure in [ScratchCheckpoint.Failure.beforeReplace, .afterReplace] {
            let disk = try ScratchCheckpoint()
            let host = FictionalHost()
            _ = try host.claim()
            var client = try disk.open(host.stream, fresh: true)
            try catchUp(client) { try host.read($0) }
            try client.edit("Invented tailwind", replacing: 0)
            disk.fail = failure
            assertReplicaError(.checkpoint, try client.handOff(version: 1))
            disk.fail = nil
            assertReplicaError(.unavailable, try client.edit("stale", replacing: 1))
            client = try disk.open(host.stream)
            let view = client.presentation(in: "main")
            if failure == .beforeReplace {
                XCTAssertEqual(view.draft, Draft(version: 1, text: "Invented tailwind"))
                XCTAssertTrue(view.receipts.isEmpty)
            } else {
                XCTAssertEqual(view.draft, Draft(version: 2, text: ""))
                XCTAssertEqual(view.receipts.first?.status, .unknown)
                XCTAssertEqual(view.receipts.first?.admission.draftVersion, 1)
            }
            XCTAssertEqual(host.calls, 0)
        }
    }

    func testTwoComposersCannotOverwriteOrSubmitTheOtherVersion() throws {
        let host = FictionalHost()
        _ = try host.claim()
        let client = try ScratchCheckpoint().open(host.stream, fresh: true)
        try catchUp(client) { try host.read($0) }
        try client.edit("Red", replacing: 0)
        let firstWindow = client.presentation(in: "first").draft
        try client.edit("Green", replacing: firstWindow.version)
        assertReplicaError(.staleDraft, try client.edit("Blue", replacing: firstWindow.version))
        assertReplicaError(.staleDraft, try client.handOff(version: firstWindow.version))
        XCTAssertEqual(client.presentation(in: "second").draft.text, "Green")
        _ = try client.handOff(version: client.draft.version)
        assertReplicaError(.staleDraft, try client.handOff(version: 2))
        XCTAssertEqual(client.presentation(in: "first").receipts.count, 1)
    }

    func testWrongReceiptCannotApplyOtherChangesOrClearHold() throws {
        let host = FictionalHost()
        _ = try host.claim()
        let client = try ScratchCheckpoint().open(host.stream, fresh: true)
        try catchUp(client) { try host.read($0) }
        try client.edit("A", replacing: 0)
        let a = try client.handOff(version: 1)
        let wrong = Admission(id: a.admission.id, stream: host.stream, epoch: 1, head: 0, draftVersion: 2)
        let request = try XCTUnwrap(client.requestRead())
        host.publish(.insert(.answer, time: "09:01", text: "Unrelated text"))
        let page = ReplayPage(requestID: request.id, stream: host.stream, epoch: host.epoch, head: 1,
                              changes: host.changes, receipt: Receipt(admission: wrong, status: .settled),
                              grant: .allowOffline, writerReady: true)
        assertReplicaError(.invalidHistory, try client.receive(page))
        XCTAssertEqual(client.cursor, 0)
        XCTAssertEqual(client.presentation(in: "main").receipts.first?.status, .unknown)
        XCTAssertFalse(client.presentation(in: "main").historyVisible)
    }
}
