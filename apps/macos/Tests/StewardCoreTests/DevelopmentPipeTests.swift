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
    let writerReady: Bool
    let maySubmit: Bool
    let busy: Bool

    func decoded(version expected: Int) throws -> ReplayPage {
        guard version == expected else { throw ReplicaError.invalidHistory }
        return ReplayPage(requestID: requestID, stream: stream, epoch: epoch, head: head,
                          changes: try changes.map { try $0.decode() }, receipt: receipt,
                          grant: .currentConnection, writerReady: writerReady, maySubmit: maySubmit, busy: busy)
    }
}

final class DevelopmentPipeTests: XCTestCase {
    func testSwiftReaderOverIndependentNodeHostThroughUpdateAndRollback() throws {
        let host = Process()
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        host.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        host.arguments = ["node", root.appendingPathComponent("fixtures/development-pipe.mjs").path]
        host.environment = ["PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin"]
        let input = Pipe(), output = Pipe()
        host.standardInput = input
        host.standardOutput = output
        try host.run()
        defer {
            try? input.fileHandleForWriting.close()
            host.waitUntilExit()
            XCTAssertEqual(host.terminationStatus, 0)
        }
        func send<T: Encodable>(_ kind: String, _ value: T) throws {
            var frame = try JSONEncoder().encode(Packet(kind: kind, value: value))
            frame.append(10)
            try input.fileHandleForWriting.write(contentsOf: frame)
        }
        func receive<T: Decodable>(_ type: T.Type) throws -> T {
            var buffer = Data()
            while buffer.count < 65536, let byte = try output.fileHandleForReading.read(upToCount: 1)?.first {
                if byte == 10 { return try JSONDecoder().decode(type, from: buffer) }
                buffer.append(byte)
            }
            throw ReplicaError.invalidHistory
        }
        let stream = try receive(SessionStream.self)
        let disk = try ScratchCheckpoint()
        var client: SessionReplica? = try disk.open(stream, fresh: true)
        try catchUp(XCTUnwrap(client)) { read in
            try send("read", read)
            return try receive(Page.self).decoded(version: 2)
        }
        try client?.edit("Fictional instruction\n/never execute", replacing: 0)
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
}
#endif
