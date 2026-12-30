#if os(Linux)
import Foundation
import XCTest
@testable import StewardCore

// End-to-end Linux test only. Neither the Mac executable nor its tests
// launch a subprocess. No transport or credential discovery in the app.
private struct Packet<Value: Encodable>: Encodable {
    let kind: String
    let value: Value
}

private struct Page: Decodable {
    struct Item: Decodable {
        struct Body: Decodable {
            let type: String
            let target: Int?
            let text: String
        }
        let sequence: Int
        let identity: UUID
        let body: Body

        func decode() throws -> Change {
            let event: Change.Body
            switch (body.type, body.target) {
            case ("owner", nil): event = .insert(.owner, time: "09:00", text: body.text)
            case ("tool", nil): event = .insert(.tool, time: "09:01", text: body.text, title: "Sample check", partial: true)
            case ("answer", nil): event = .insert(.answer, time: "09:02", text: body.text, partial: true)
            case ("delta", let id?): event = .appendAnswer(id, body.text)
            case ("finish", let id?): event = .finish(id, body.text)
            default: throw ReplicaError.invalidHistory
            }
            return Change(sequence: sequence, identity: identity, body: event)
        }
    }
    let version: Int
    let requestID: UUID
    let stream: SessionStream
    let epoch: Int
    let head: Int
    let changes: [Item]
    let receipt: Receipt?
    let latestErasure: Int
    let rejectedText: String?
    let writerReady: Bool
    let maySubmit: Bool
    let busy: Bool

    func decoded(version expected: Int) throws -> ReplayPage {
        guard version == expected else { throw ReplicaError.invalidHistory }
        return ReplayPage(requestID: requestID, stream: stream, epoch: epoch, head: head,
                          changes: try changes.map { try $0.decode() }, receipt: receipt,
                          grant: .currentConnection, writerReady: writerReady, maySubmit: maySubmit, busy: busy,
                          latestErasure: latestErasure, rejectedText: rejectedText)
    }
}

final class DevelopmentPipeTests: XCTestCase {
    private let frameBytes = 512 * 1024
    private let input = Pipe(), output = Pipe()
    private var buffer = Data()

    private func send<T: Encodable>(_ kind: String, _ value: T) throws {
        var frame = try JSONEncoder().encode(Packet(kind: kind, value: value))
        frame.append(10)
        guard frame.count <= frameBytes else { throw ReplicaError.invalidHistory }
        try input.fileHandleForWriting.write(contentsOf: frame)
    }

    private func receive<T: Decodable>(_ type: T.Type) throws -> T {
        while buffer.count < frameBytes {
            let chunk = output.fileHandleForReading.availableData
            guard !chunk.isEmpty else { break }
            buffer.append(chunk)
            if buffer.last == 10, buffer.count <= frameBytes {
                defer { buffer.removeAll(keepingCapacity: true) }
                return try JSONDecoder().decode(type, from: buffer)
            }
        }
        throw ReplicaError.invalidHistory
    }

    private func withHost(_ body: (SessionStream) throws -> Void) throws {
        let host = Process()
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        host.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        host.arguments = ["node", root.appendingPathComponent("fixtures/development-pipe.mjs").path]
        host.environment = ["PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin"]
        host.standardInput = input
        host.standardOutput = output
        try host.run()
        defer {
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
            host.waitUntilExit()
            XCTAssertEqual(host.terminationStatus, 0)
        }
        try body(receive(SessionStream.self))
    }

    func testSwiftReaderOverIndependentNodeHostThroughUpdateAndRollback() throws {
        try withHost(checkRollback)
    }

    private func checkRollback(_ stream: SessionStream) throws {
        let disk = try ScratchCheckpoint()
        var client: SessionReplica? = try disk.open(stream, fresh: true)
        try catchUp(XCTUnwrap(client)) { read in
            try send("read", read)
            return try receive(Page.self).decoded(version: 2)
        }
        try client?.edit(String(repeating: "風", count: 24_000) + "\n/never execute", replacing: 0)
        let a = try XCTUnwrap(client?.handOff(version: 1))
        try send("loseAck", a)
        XCTAssertEqual(try receive([String: Bool].self)["disconnected"], true)
        client?.disconnect()
        try client?.edit("Draft B", replacing: 2)
        client = nil
        try send("whileAway", false)
        XCTAssertEqual(try receive([String: Bool].self)["idle"], true)
        // A broken candidate must not initialize a new cache over the old one.
        assertReplicaError(.wrongStream, try disk.open(FictionalHost().stream))
        try send("rollbackReader", false)
        XCTAssertEqual(try receive([String: Bool].self)["attached"], true)
        let rollback = try disk.open(stream)
        let positions = try catchUp(rollback) { read in
            try send("read", read)
            return try receive(Page.self).decoded(version: 1)
        }
        XCTAssertEqual(positions, [0, 2, 4])
        let screen = rollback.presentation(in: "mac")
        XCTAssertEqual(screen.draft.text, "Draft B")
        XCTAssertEqual(screen.receipts, [Receipt(admission: a.admission, status: .settled)])
        XCTAssertEqual(screen.events.map(\.kind), [.owner, .tool, .answer])
        XCTAssertEqual(screen.events.first?.source, a.text)
        XCTAssertTrue(screen.provisional.isEmpty)
        XCTAssertFalse(screen.canSubmit, "rollback reader has no composing lease")
    }

    func testMixedCaseDefiniteRejectionRecoveredWithoutOverwritingNewDraft() throws {
        try withHost { stream in
            let disk = try ScratchCheckpoint()
            var client = try disk.open(stream, fresh: true)
            func sync() throws {
                try catchUp(client) { read in
                    try send("read", read)
                    return try receive(Page.self).decoded(version: 2)
                }
            }
            try sync()
            let text = String(repeating: "🪁", count: 16_000)
            try client.edit(text, replacing: 0)
            let refused = try client.handOff(version: 1)
            try send("advanceFirst", refused)
            XCTAssertEqual(try receive(Receipt.self), Receipt(admission: refused.admission, status: .rejected))
            try client.edit("Draft B", replacing: 2)
            client = try disk.open(stream)
            try sync()
            XCTAssertEqual(client.presentation(in: "desk").receipts.last?.status, .rejected)
            XCTAssertEqual(client.draft.text, "Draft B")
            try client.edit("", replacing: 3)
            try client.restoreRejected(refused.admission.id, replacing: 4)
            XCTAssertEqual(client.draft.text, text)
            XCTAssertFalse(client.presentation(in: "desk").canSubmit, "other run still active")
        }
    }

    func testLowercaseRefusalCannotBecomeAnUppercaseExecutionAtItsExpectedHead() throws {
        try withHost { stream in
            let id = try XCTUnwrap(UUID(uuidString: "abcdefab-0000-4000-8000-000000000001"))
            let request = Admission(id: id, stream: stream, epoch: 1, head: 6, draftVersion: 1)
            try send("futureRefusal", Submission(admission: request, text: "Never admitted"))
            XCTAssertEqual(try receive(Receipt.self), Receipt(admission: request, status: .rejected))
            try send("read", ReadRequest(stream: stream, after: 6, lookup: request))
            let page = try receive(Page.self).decoded(version: 2)
            XCTAssertEqual(page.head, 6)
            XCTAssertFalse(page.busy)
            XCTAssertEqual(page.receipt?.status, .rejected)
        }
    }
}
#endif
