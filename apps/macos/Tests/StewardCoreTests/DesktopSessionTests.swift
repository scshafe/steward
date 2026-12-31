import XCTest
import Foundation
@testable import StewardCore

final class DesktopSessionTests: XCTestCase {
    func testSnapshotVerifiesEveryByteAndTheStreamBeforeDisclosure() throws {
        let stream = try XCTUnwrap(UUID(uuidString: "0D0D0D0D-1234-4321-ABCD-FFFFFFFFFFFF"))
        let pin = try XCTUnwrap(Data(base64Encoded: "wzoWrmb0GPgFHfiIHubEFCw3GV+sXDLC4530nMYsZ18="))
        for (id, answer) in [(UUID(), "Brisè"), (stream, "Brise\u{0300}"), (stream, "Brisè")] {
            var saves = 0
            let client = try DesktopSession(stream: id, checkpoint: nil, snapshot: pin) { _ in saves += 1 }
            func page(_ n: Int, _ claim: Bool = false) throws {
                let query = try XCTUnwrap(JSONSerialization.jsonObject(with: client.begin(.read)) as? [String:Any])
                let row: [String:Any] = ["seq":n,"kind":n == 1 ? "owner" : "answer","body":n == 1 ? "Wind?" : answer]
                let response: [String:Any] = ["v":1,"stream":id.uuidString,"request":try XCTUnwrap(query["request"]),
                    "epoch":1,"head":2,"rows":[row],"status":"idle","composing":false,"mayClaim":claim,"progress":""]
                try client.receive(JSONSerialization.data(withJSONObject: response))
            }
            XCTAssertThrowsError(try client.begin(.claim))
            XCTAssertThrowsError(try client.edit("No input"))
            try page(1)
            XCTAssertTrue(client.behind)
            XCTAssertTrue(client.rows.isEmpty)
            XCTAssertEqual(saves, 1)
            if id == stream && answer.utf8.count == 6 {
                try page(2)
                XCTAssertEqual(client.rows.map(\.body), ["Wind?", answer])
                XCTAssertEqual(saves, 2)
                client.disconnect()
                XCTAssertThrowsError(try page(1, true))
                XCTAssertTrue(client.rows.isEmpty)
            } else {
                XCTAssertThrowsError(try page(2))
                XCTAssertTrue(client.rows.isEmpty)
                XCTAssertEqual(saves, 1)
            }
        }
    }

    func testReadEnrollmentNeverUpgradesDuringCatchupOrReconnect() throws {
        let stream = UUID()
        var bookmark: Data?
        func reader() throws -> DesktopSession {
            try DesktopSession(stream: stream, checkpoint: bookmark, readOnly: true) { bookmark = $0 }
        }
        var client = try reader()
        for epoch in 1...2 {
            for page in 0..<6 {
                let request = try XCTUnwrap(JSONSerialization.jsonObject(with: client.begin(.read)) as? [String:Any])
                let rows: [[String:Any]] = (1...96).map { ["seq":page * 96 + $0, "kind":"answer", "body":"Fiction"] }
                let response: [String:Any] = ["v":1, "stream":stream.uuidString, "request":try XCTUnwrap(request["request"]),
                    "epoch":epoch, "head":576, "status":page == 5 ? "idle" : "offline",
                    "rows":rows, "composing":false, "mayClaim":page == 5, "progress":""]
                try client.receive(JSONSerialization.data(withJSONObject: response))
                XCTAssertEqual(client.rows.count, page == 5 ? 576 : 0)
                XCTAssertFalse(client.mayClaim)
                XCTAssertThrowsError(try client.begin(.claim))
                XCTAssertThrowsError(try client.begin(.submit))
            }
            client.disconnect()
            client = try reader()
        }
    }

    func testRejectedDraftSurvivesANewerDraftAndRelaunch() throws {
        let preview = DesktopSession.Preview()
        var disk: Data?
        func open() throws -> DesktopSession {
            try DesktopSession(stream: preview.stream, checkpoint: disk) { disk = $0 }
        }
        var client = try open()
        func drive(_ action: DesktopSession.Action) throws { try client.receive(preview.exchange(client.begin(action))) }
        try drive(.read)
        try drive(.claim)
        try client.edit("A")
        let query = try XCTUnwrap(JSONSerialization.jsonObject(with: client.begin(.submit)) as? [String:Any])
        var receipt = try XCTUnwrap(query["lookup"] as? [String:Any])
        receipt["status"] = "rejected"
        try client.edit("B")
        let reply: [String:Any] = ["v":1, "stream":preview.stream.uuidString, "request":try XCTUnwrap(query["request"]),
            "epoch":1, "head":client.rows.count, "rows":[], "receipt":receipt, "status":"idle",
            "composing":true, "mayClaim":false, "progress":""]
        try client.receive(JSONSerialization.data(withJSONObject: reply))
        XCTAssertThrowsError(try client.begin(.submit))
        preview.disconnect()
        client = try open()
        try drive(.read)
        try drive(.claim)
        XCTAssertEqual(client.draft, "B")
        XCTAssertFalse(client.canSend)
        try client.edit("")
        try client.recover()
        XCTAssertEqual(client.draft, "A")
        XCTAssertTrue(client.canSend)
    }

    func testDisconnectedPreviewUsesTheRealClientStateMachine() throws {
        let preview = DesktopSession.Preview()
        let client = try DesktopSession(stream: preview.stream, checkpoint: nil) { _ in }
        func drive(_ action: DesktopSession.Action) throws {
            try client.receive(preview.exchange(client.begin(action)))
        }
        try drive(.read)
        try drive(.claim)
        try client.edit("Check sample")
        try drive(.submit)
        XCTAssertEqual(client.status, .running)
        try client.edit("Second draft")
        preview.disconnect()
        client.disconnect()
        XCTAssertTrue(client.rows.isEmpty)
        for _ in 0..<21 { try drive(.read) }
        XCTAssertFalse(client.composing)
        XCTAssertEqual(client.outcome, .completed)
        XCTAssertEqual(client.draft, "Second draft")
        XCTAssertEqual(client.rows.filter { $0.body == "Check sample" }.count, 1)
    }

    func testOldOrMissingReplyNeverAuthorizesWriting() throws {
        let stream = UUID()
        var checkpoint: Data?
        let client = try DesktopSession(stream: stream, checkpoint: nil) { checkpoint = $0 }
        try client.edit("Draft")
        XCTAssertThrowsError(try client.begin(.submit))
        XCTAssertThrowsError(try DesktopSession(stream: UUID(), checkpoint: checkpoint) { _ in })
        let stale = try client.begin(.read)
        client.disconnect()
        _ = try client.begin(.read)
        let q = try XCTUnwrap(JSONSerialization.jsonObject(with: stale) as? [String:Any])
        let page: [String:Any] = ["v":1, "stream":stream.uuidString, "request":try XCTUnwrap(q["request"]),
                                  "head":0, "epoch":1, "rows":[], "status":"idle",
                                  "composing":true, "mayClaim":false, "progress":""]
        XCTAssertThrowsError(try client.receive(JSONSerialization.data(withJSONObject:page)))
        XCTAssertFalse(client.visible)
        XCTAssertFalse(client.canSend)
        XCTAssertEqual(client.draft, "Draft")
    }

    #if os(Linux)
    func testActualDesktopProtocolAcrossClientCrash() throws {
        let child = Process(), input = Pipe(), output = Pipe()
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        child.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        child.arguments = ["node", root.appendingPathComponent("fixtures/desktop-stdio.mjs").path]
        child.environment = ["PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin"]
        child.standardInput = input
        child.standardOutput = output
        try child.run()
        defer {
            try? input.fileHandleForWriting.close()
            child.waitUntilExit()
            XCTAssertEqual(child.terminationStatus, 0)
        }
        func receive() throws -> Data {
            var data = Data()
            while data.count < 524288 {
                let part = output.fileHandleForReading.availableData
                if part.isEmpty { throw DesktopSession.Problem.invalid }
                data.append(part)
                if data.last == 10 { return data }
            }
            throw DesktopSession.Problem.invalid
        }
        let stream = try JSONDecoder().decode(UUID.self, from: receive())
        var disk: Data?
        func open() throws -> DesktopSession {
            try DesktopSession(stream: stream, checkpoint: disk) { disk = $0 }
        }
        var client = try open()
        func exchange(_ action: DesktopSession.Action) throws {
            let bytes = try client.begin(action)
            try input.fileHandleForWriting.write(contentsOf: bytes + Data([10]))
            if action == .submit { XCTAssertEqual(try JSONDecoder().decode(String.self, from: receive()), "dropped") }
            else { try client.receive(receive()) }
        }
        try exchange(.read)
        XCTAssertFalse(client.visible)
        try exchange(.read)
        XCTAssertEqual(client.rows.count, 110)
        XCTAssertFalse(client.composing)
        try exchange(.claim)
        let text = "🪁 /literal\n" + String(repeating: "\u{0001}", count: 31000)
        try client.edit(text)
        try exchange(.submit)
        try client.edit("B")
        client = try open()
        XCTAssertEqual(client.outcome, .unknown)
        XCTAssertThrowsError(try client.begin(.submit))
        repeat { try exchange(.read) } while client.behind
        XCTAssertTrue(client.visible)
        XCTAssertFalse(client.composing)
        XCTAssertEqual(client.outcome, .completed)
        XCTAssertEqual(client.draft, "B")
        XCTAssertEqual(client.rows.suffix(3).map(\.kind), [.owner, .tool, .answer])
        XCTAssertEqual(client.rows.filter { $0.kind == .owner }.map(\.body), [text])
        XCTAssertFalse(try XCTUnwrap(String(data: XCTUnwrap(disk), encoding: .utf8)).contains("paper kites"))
    }
    #endif
}
