import Foundation
import XCTest
@testable import StewardCore

final class ControllerTests: XCTestCase {
    func testRestartWithOrphanNeedsFenceAndSeparateOutcomeEvenAfterReaderRecovery() throws {
        let host = FictionalHost()
        let writer = try host.claim()
        assertReplicaError(.blocked, try host.claim())
        let disk = try ScratchCheckpoint()
        var client = try disk.open(host.stream, fresh: true)
        try catchUp(client) { try host.read($0) }
        try client.edit("A", replacing: 0)
        let a = try client.handOff(version: 1)
        try host.accept(a, from: writer)
        let old = try host.read(XCTUnwrap(client.requestRead()))
        client.disconnect()
        try client.edit("B", replacing: 2)
        host.restart()
        host.restart() // a second reboot cannot forget the first unfenced controller
        assertReplicaError(.blocked, try host.claim())
        assertReplicaError(.blocked, try host.finish(a.admission, from: writer))
        assertReplicaError(.blocked, try host.proveOrphanCompleted(a.admission))
        client = try disk.open(host.stream)
        for _ in 0..<3 {
            try catchUp(client) { try host.read($0) }
            let view = client.presentation(in: "desk")
            XCTAssertEqual(view.connection, .connected)
            XCTAssertTrue(view.attention)
            XCTAssertFalse(view.canSubmit)
            XCTAssertEqual(view.receipts.first?.status, .accepted)
            XCTAssertEqual(view.draft.text, "B")
            assertReplicaError(.staleCallback, try client.receive(old))
            client.disconnect()
        }
        XCTAssertEqual(host.claims, 1)
        assertReplicaError(.blocked, try host.proveFence(FictionalHost.Writer(epoch: 1)))
        try host.proveFence(writer)
        assertReplicaError(.blocked, try host.claim())
        try host.proveOrphanCompleted(a.admission)
        try catchUp(client) { try host.read($0) }
        XCTAssertEqual(client.presentation(in: "desk").receipts.first?.status, .settled)
        XCTAssertFalse(client.presentation(in: "desk").canSubmit, "a read cannot install a writer")
        let replacement = try host.claim()
        XCTAssertNotEqual(writer.epoch, replacement.epoch)
        assertReplicaError(.blocked, try host.claim())
        try catchUp(client) { try host.read($0) }
        let b = try client.handOff(version: 3)
        assertReplicaError(.blocked, try host.accept(b, from: writer))
        assertReplicaError(.blocked, try host.accept(a, from: replacement))
        XCTAssertEqual(host.calls, 1)
        try host.accept(b, from: replacement)
        XCTAssertEqual(host.calls, 2)
    }

    func testExpiredAuthorityCannotBeRenewedByReconnectOrInvokeFromStaleCallback() throws {
        let host = FictionalHost()
        let writer = try host.claim()
        let client = try ScratchCheckpoint().open(host.stream, fresh: true)
        try catchUp(client) { try host.read($0) }
        try client.edit("Attempt before expiry", replacing: 0)
        let late = try client.handOff(version: 1)
        let lost = try host.read(XCTUnwrap(client.requestRead()))
        host.expireAuthority()
        client.disconnect()
        let current = try XCTUnwrap(client.requestRead())
        assertReplicaError(.staleCallback, try client.receive(lost))
        XCTAssertNil(try client.receive(host.read(current)))
        XCTAssertFalse(client.presentation(in: "desk").canSubmit)
        assertReplicaError(.blocked, try host.accept(late, from: writer))
        assertReplicaError(.blocked, try host.claim())
        try host.proveFence(writer)
        let newWriter = try host.claim()
        assertReplicaError(.blocked, try host.accept(late, from: newWriter))
        XCTAssertEqual(host.calls, 0)
        XCTAssertTrue(client.presentation(in: "desk").attention, "a new controller is not a rejection receipt")
    }

    func testCompetingReadersCannotRebaseTwoCommandsOntoOneHead() throws {
        let host = FictionalHost()
        let writer = try host.claim()
        let left = try ScratchCheckpoint().open(host.stream, fresh: true)
        let right = try ScratchCheckpoint().open(host.stream, fresh: true)
        for client in [left, right] {
            try catchUp(client) { try host.read($0) }
            try client.edit("Sketch", replacing: 0)
        }
        let a = try left.handOff(version: 1)
        let competing = try right.handOff(version: 1)
        try host.accept(a, from: writer)
        assertReplicaError(.blocked, try host.accept(competing, from: writer))
        try host.finish(a.admission, from: writer)
        assertReplicaError(.blocked, try host.accept(competing, from: writer))
        try catchUp(right) { try host.read($0) }
        XCTAssertEqual(right.presentation(in: "desk").receipts.first?.status, .rejected)
        XCTAssertEqual(right.presentation(in: "desk").recoverable, [competing.admission.id])
        XCTAssertEqual(host.calls, 1)
        XCTAssertEqual(host.claims, 1)
    }

    func testLatePageFromReplacedClientCannotOverwriteANewerDraft() throws {
        let host = FictionalHost()
        let disk = try ScratchCheckpoint()
        let first = try disk.open(host.stream, fresh: true)
        try first.edit("Draft one", replacing: 0)
        let delayed = try host.read(XCTUnwrap(first.requestRead()))
        let second = try disk.open(host.stream)
        try second.edit("Draft two", replacing: 1)
        assertReplicaError(.checkpoint, try first.receive(delayed))
        XCTAssertEqual(try disk.open(host.stream).draft.text, "Draft two")
    }
}
