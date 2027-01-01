import Foundation
import XCTest
@testable import StewardCore

final class DesktopEvidenceTests: XCTestCase {
    private typealias Object = [String: Any]
    private let stream = UUID()
    private var saved: Data?

    private func open(snapshot: Data? = nil) throws -> DesktopSession {
        try DesktopSession(stream: stream, checkpoint: saved, readOnly: true, snapshot: snapshot) { self.saved = $0 }
    }

    private func read(_ client: DesktopSession, _ rows: [Object], head: Int,
                      status: String = "running", completed: Int? = 0, receipt: String? = nil,
                      end: Int? = nil, epoch: Int = 1) throws {
        let request = try XCTUnwrap(JSONSerialization.jsonObject(with: client.begin(.read)) as? Object)
        var page: Object = ["v": 1, "request": try XCTUnwrap(request["request"]), "stream": stream.uuidString,
                            "epoch": epoch, "rows": rows, "head": head, "status": status,
                            "composing": false, "mayClaim": false, "progress": ""]
        if let completed { page["settledThrough"] = completed }
        if let receipt {
            var lookup = try XCTUnwrap(request["lookup"] as? Object)
            lookup["status"] = receipt
            if let end { lookup["end"] = end }
            page["receipt"] = lookup
        }
        try client.receive(JSONSerialization.data(withJSONObject: page))
    }

    private func row(_ seq: Int, _ kind: String, _ body: String, _ evidence: Object? = nil) -> Object {
        var result: Object = ["seq": seq, "kind": kind, "body": body]
        if let evidence { result["evidence"] = evidence }
        return result
    }
    private var owner: Object { row(1, "owner", "Check sample", ["turn": 1, "outcome": "admitted"]) }
    private func tool(_ seq: Int, _ call: Int, _ name: String, _ outcome: String, _ extra: Object = [:]) -> Object {
        var fact: Object = ["turn": 1, "call": call, "tool": name, "outcome": outcome]
        for (key, value) in extra { fact[key] = value }
        return row(seq, "tool", "Legacy activity", fact)
    }

    private func loseSubmit() throws {
        let client = try DesktopSession(stream: stream, checkpoint: nil) { self.saved = $0 }
        let query = try XCTUnwrap(JSONSerialization.jsonObject(with: client.begin(.read)) as? Object)
        var page: Object = ["v": 1, "request": try XCTUnwrap(query["request"]), "stream": stream.uuidString,
                            "epoch": 1, "rows": [], "head": 0, "status": "idle",
                            "composing": false, "mayClaim": true, "progress": "", "settledThrough": 0]
        try client.receive(JSONSerialization.data(withJSONObject: page))
        let claim = try XCTUnwrap(JSONSerialization.jsonObject(with: client.begin(.claim)) as? Object)
        page["request"] = claim["request"]
        page["composing"] = true
        page["mayClaim"] = false
        try client.receive(JSONSerialization.data(withJSONObject: page))
        try client.edit("Check sample")
        _ = try client.begin(.submit)
        try client.edit("Second draft")
        client.disconnect()
    }

    func testPartialCompletionKeepsLookupAndSecondDraftAcrossRestart() throws {
        for typed in [false, true] {
            saved = nil
            let preview = DesktopSession.Preview(simulatedReceipts: typed)
            let sender = try DesktopSession(stream: preview.stream, checkpoint: nil) { self.saved = $0 }
            for action in [DesktopSession.Action.read, .claim] {
                try sender.receive(preview.exchange(sender.begin(action)))
            }
            try sender.pin(1)
            try sender.edit("Fold")
            _ = try preview.exchange(sender.begin(.submit))
            try sender.edit("Next")
            sender.disconnect()
            preview.disconnect()
            func reader() throws -> DesktopSession {
                try DesktopSession(stream: preview.stream, checkpoint: saved) { self.saved = $0 }
            }
            var client = try reader()
            var reply: Object = [:]
            for _ in 0..<20 {
                let request = try reader().begin(.read)
                reply = try XCTUnwrap(JSONSerialization.jsonObject(with: preview.exchange(request)) as? Object)
            }
            let rows = try XCTUnwrap(reply["rows"] as? [Object])
            func page(_ slice: ArraySlice<Object>, receipt: String? = "completed", downgrade: Bool = false) throws {
                let query = try XCTUnwrap(JSONSerialization.jsonObject(with: client.begin(.read)) as? Object)
                XCTAssertNil(query["text"])
                var response = reply
                var lookup = try XCTUnwrap(query["lookup"] as? Object)
                lookup["status"] = receipt
                response["receipt"] = receipt == nil ? nil : lookup
                response["request"] = query["request"]
                response["rows"] = Array(slice)
                if downgrade { response["settledThrough"] = nil }
                try client.receive(JSONSerialization.data(withJSONObject: response))
            }
            try page(rows.prefix(2))
            XCTAssertEqual(client.outcome, .unknown)
            XCTAssertFalse(client.visible)
            let partial = try XCTUnwrap(saved)
            let bookmark = try XCTUnwrap(JSONSerialization.jsonObject(with: partial) as? Object)
            XCTAssertEqual(bookmark["version"] as? Int, 3)
            XCTAssertEqual(bookmark["original"] as? String, "Fold")
            client = try reader()
            XCTAssertThrowsError(try page(rows.prefix(2), receipt: nil))
            XCTAssertThrowsError(try page(rows.prefix(2), receipt: "rejected"))
            if typed { XCTAssertThrowsError(try page(rows.prefix(2), downgrade: true)) }
            try page(rows.prefix(2))
            var wrong = rows
            wrong[2]["body"] = "Another operation"
            XCTAssertThrowsError(try page(wrong.dropFirst(2)))
            XCTAssertEqual(saved, partial)
            client = try reader()
            try page(rows.prefix(3))
            XCTAssertEqual(client.outcome, .unknown)
            try page(rows.dropFirst(3))
            XCTAssertEqual(client.outcome, .completed)
            XCTAssertEqual(client.anchor, 1)
            XCTAssertEqual(client.draft, "Next")
            XCTAssertFalse(client.canSend)
            if typed {
                XCTAssertEqual(client.timeline.map(\.seq), [1, 2, 3, 4, 6])
                XCTAssertEqual(client.activity(for: client.rows[3])?.title, "Isolated tests passed")
            }
            let done = try reader()
            XCTAssertEqual(done.draft, "Next")
            let next = try XCTUnwrap(JSONSerialization.jsonObject(with: done.begin(.read)) as? Object)
            XCTAssertNil(next["lookup"])
        }
    }

    func testEmptyStopNeedsItsOwnProofAndNeverFabricatesAnAnswer() throws {
        let client = try open()
        let stop = row(2, "notice", DesktopLedger.emptyStop, ["turn": 1, "outcome": "noReply"])
        try read(client, [owner, stop], head: 2, status: "held")
        XCTAssertEqual(client.timeline.map(\.seq), [1])
        XCTAssertEqual(client.activity(for: client.rows[0])?.title, "Turn unresolved")
        client.disconnect()
        try read(client, [owner, stop], head: 2)
        try read(client, [], head: 2, status: "idle", completed: 1)
        XCTAssertEqual(client.timeline.map(\.kind), [.owner, .notice])
        XCTAssertEqual(client.activity(for: client.rows[0])?.title, "Stopped without a text reply")
        client.disconnect()
        XCTAssertThrowsError(try read(client, [owner, row(2, "notice", DesktopLedger.emptyStop)],
                                      head: 2, status: "idle", completed: 1))
        XCTAssertThrowsError(try read(client, [owner, stop, row(3, "answer", "Invented")],
                                      head: 3, status: "idle", completed: 1))
    }

    func testCompletedReceiptNeedsTheMatchingTurnAndRetainsASilentHeader() throws {
        for typed in [false, true] {
            try loseSubmit()
            let client = try open()
            let first = typed ? owner : row(1, "owner", "Check sample")
            let watermark = typed ? 1 : nil
            for suffix in [[], [row(2, "answer", "")], [row(2, "owner", "Other"), row(3, "answer", "Different answer")],
                           [row(2, "answer", "Working"), row(3, "notice", DesktopLedger.interruption)]] {
                XCTAssertThrowsError(try read(client, [first] + suffix, head: 1 + suffix.count, status: "idle",
                                              completed: watermark, receipt: "completed"))
                XCTAssertEqual(client.outcome, .unknown)
            }
            let marker: Object? = typed ? ["turn": 1, "outcome": "noReply"] : nil
            try read(client, [first, row(2, "notice", DesktopLedger.emptyStop, marker)], head: 2, status: "idle",
                     completed: watermark, receipt: "completed")
            XCTAssertEqual(client.outcome, .completed)
            XCTAssertEqual(client.receiptTitle, "Stopped without a text reply")
            XCTAssertEqual(try open().receiptTitle, client.receiptTitle)
            XCTAssertEqual(client.draft, "Second draft")
        }
    }

    func testSignedInterruptionDoesNotBecomeCompletionWhenTheNextTurnSettles() throws {
        try loseSubmit()
        let prefix = [owner, row(2, "answer", "Working"), tool(3, 3, "edit", "reserved"),
                      row(4, "notice", "Context compacted"), tool(5, 3, "edit", "changed")]
        let stop = row(6, "notice", DesktopLedger.interruption, ["turn": 1, "outcome": "interrupted"])
        let next = row(7, "owner", "Next", ["turn": 7, "outcome": "admitted"])
        let rows = prefix + [stop, next, row(8, "answer", "Another reply")]
        var client = try open()
        XCTAssertThrowsError(try read(client, rows, head: 8, status: "idle", completed: 7, receipt: "completed", epoch: 2))
        try read(client, prefix, head: 8, status: "idle", completed: 7, receipt: "interrupted", end: 6, epoch: 2)
        XCTAssertFalse(client.visible)
        XCTAssertEqual(client.outcome, .unknown)
        client = try open()
        let stripped = rows.map { $0.filter { $0.key != "evidence" } }
        XCTAssertThrowsError(try read(client, stripped, head: 8, status: "idle", completed: nil,
                                      receipt: "interrupted", end: 6, epoch: 2))
        XCTAssertEqual(client.outcome, .unknown)
        try read(client, rows, head: 8, status: "idle", completed: 7, receipt: "interrupted", end: 6, epoch: 2)
        XCTAssertEqual(client.receiptTitle, "Earlier message interrupted · do not resend")
        XCTAssertEqual(client.activity(for: client.rows[0])?.tone, .attention)
        XCTAssertEqual(client.activity(for: client.rows[2])?.title, "Edit verified")
        XCTAssertEqual(client.activity(for: client.rows[6])?.title, "Conversation completed")
        XCTAssertEqual(client.draft, "Second draft")
        XCTAssertFalse(client.canRestore)
        client = try open()
        try read(client, rows, head: 8, status: "idle", completed: 7, epoch: 2)
        XCTAssertEqual(client.receiptTitle, "Earlier message interrupted · do not resend")
        XCTAssertEqual(client.timeline.map(\.seq), [1, 2, 3, 4, 6, 7, 8])
    }

    func testStreamedCheckSettlesOneActivityWithoutSettlingTheConversation() throws {
        let client = try open()
        let prefix = [owner, tool(2, 2, "bash", "reserved")]
        try read(client, prefix, head: 2)
        XCTAssertEqual(client.activity(for: client.rows[0])?.title, "Turn admitted")
        XCTAssertEqual(client.activity(for: client.rows[1])?.tone, .pending)
        let counts: Object = ["tests": 8, "pass": 6, "fail": 1, "skipped": 1, "durationMs": 12.5, "scope": "noPtyOrPeer"]
        let suffix = [row(3, "notice", "Tests passed"), tool(4, 2, "bash", "testsFailed", ["counts": counts]),
                      row(5, "answer", "All checks passed. File changed.")]
        try read(client, suffix, head: 5)
        XCTAssertEqual(client.rows.count, 5)
        XCTAssertEqual(client.timeline.map(\.seq), [1, 2, 3, 5])
        let check = try XCTUnwrap(client.activity(for: client.rows[1]))
        XCTAssertEqual(check.title, "Isolated tests failed")
        XCTAssertEqual(check.tone, .failure)
        XCTAssertTrue(check.detail.contains("6 passed"))
        XCTAssertTrue(check.detail.contains("peer"))
        XCTAssertNil(client.activity(for: client.rows[2]))
        XCTAssertNil(client.activity(for: client.rows[4]))
        XCTAssertEqual(client.activity(for: client.rows[0])?.title, "Turn admitted")
        try read(client, [], head: 5, status: "idle", completed: 1)
        XCTAssertEqual(client.activity(for: client.rows[0])?.title, "Conversation completed")
        XCTAssertEqual(client.activity(for: client.rows[1]), check)
        try client.pin(4)
        let original = client.rows
        client.disconnect()
        XCTAssertTrue(client.timeline.isEmpty)
        XCTAssertNil(client.activity(for: original[1]))
        let reopened = try open()
        try read(reopened, prefix, head: 5, status: "idle", completed: 1)
        XCTAssertTrue(reopened.timeline.isEmpty)
        try read(reopened, suffix, head: 5, status: "idle", completed: 1)
        XCTAssertEqual(reopened.rows, original)
        XCTAssertEqual(reopened.timelineAnchor, 2)
        XCTAssertEqual(reopened.activity(for: original[1]), check)
        XCTAssertFalse(reopened.canSend)
        let bookmark = try XCTUnwrap(String(data: XCTUnwrap(saved), encoding: .utf8))
        for hidden in ["Check sample", "testsFailed", "durationMs", "Legacy activity"] { XCTAssertFalse(bookmark.contains(hidden)) }
        XCTAssertThrowsError(try read(reopened, [], head: 5, status: "running", completed: 0))
        XCTAssertTrue(reopened.rows.isEmpty)
    }

    func testLostControllerKeepsVerifiedEditAndUnresolvedReservationSeparate() throws {
        let client = try open()
        try read(client, [owner, tool(2, 2, "edit", "reserved"), tool(3, 2, "edit", "changed"),
                          tool(4, 4, "write", "reserved"), tool(5, 4, "write", "unchanged"),
                          tool(6, 6, "bash", "reserved"), tool(7, 6, "bash", "declined"),
                          tool(8, 8, "edit", "reserved")], head: 8, status: "held")
        XCTAssertEqual(client.timeline.compactMap { client.activity(for: $0)?.title },
                       ["Turn unresolved", "Edit verified", "Write · no change", "Policy refusal · no action", "Edit unresolved"])
        try read(client, [tool(9, 8, "edit", "changed")], head: 9, status: "held")
        XCTAssertEqual(client.activity(for: client.rows[7])?.title, "Edit verified")
        XCTAssertEqual(client.activity(for: client.rows[0])?.title, "Turn unresolved")
        XCTAssertFalse(client.canSend)
    }

    func testParserAndTestOutcomesAreTypedAndLegacyBashResultsAreNotPasses() throws {
        let client = try open()
        var rows = [owner]
        for outcome in ["syntaxFailed", "syntaxPassed", "runnerSucceeded", "recorded"] {
            let start = rows.count + 1
            rows.append(tool(start, start, "bash", "reserved"))
            rows.append(tool(start + 1, start, "bash", outcome, outcome == "syntaxFailed" ? ["line": 7] : [:]))
        }
        try read(client, rows, head: rows.count)
        XCTAssertEqual(client.timeline.compactMap { client.activity(for: $0)?.title },
                       ["Turn admitted", "Syntax check failed", "Syntax check passed", "Test runner exited successfully", "Check result recorded"])
        XCTAssertTrue(try XCTUnwrap(client.activity(for: client.rows[1])).detail.contains("line 7"))
        XCTAssertEqual(client.activity(for: client.rows[5])?.tone, .neutral)
    }

    func testLegacyAndSeededClaimsHaveNoAuthorityAndSnapshotCannotImportUnsignedEvidence() throws {
        let history = [row(1, "tool", "edit · finished"), row(2, "answer", "Tests passed.")]
        for through: Int? in [nil, 0] {
            let client = try open()
            try read(client, history, head: 2, status: "idle", completed: through)
            XCTAssertEqual(client.timeline.count, 2)
            for item in client.rows { XCTAssertNil(client.activity(for: item)) }
        }
        saved = nil
        let pin = DesktopSession.snapshotDigest(stream: stream, rows: [DesktopRow(seq: 1, kind: .owner, body: "Check sample")])
        let snapshot = try open(snapshot: pin)
        XCTAssertThrowsError(try read(snapshot, [owner], head: 1, status: "idle", completed: 1))
        XCTAssertTrue(snapshot.rows.isEmpty)
    }

    func testMalformedEvidenceNeverGrantsDisclosureOrAdvancesTheBookmark() throws {
        let start = tool(2, 2, "bash", "reserved")
        for bad in [tool(3, 1, "bash", "testsPassed"), tool(3, 2, "edit", "changed"),
                    tool(3, 2, "bash", "changed"), tool(3, 2, "bash", "syntaxFailed"),
                    tool(3, 2, "bash", "syntaxFailed", ["line": 0]), tool(3, 2, "bash", "invented"),
                    tool(3, 2, "bash", "testsPassed", ["turn": 2]), tool(3, 2, "bash", "testsPassed", ["counts":
                        ["tests": 1, "pass": 0, "fail": 1, "skipped": 0, "durationMs": 5, "scope": "noPty"]]),
                    row(3, "answer", "Passed", ["turn": 1, "call": 2, "tool": "bash", "outcome": "testsPassed"])] {
            let client = try open(), before = saved
            XCTAssertThrowsError(try read(client, [owner, start, bad], head: 3))
            XCTAssertEqual(saved, before)
            XCTAssertFalse(client.visible)
        }
        let client = try open()
        XCTAssertThrowsError(try read(client, [owner, start], head: 2, status: "idle", completed: 1))
        XCTAssertThrowsError(try read(client, [owner, start], head: 2, completed: nil))
    }
}
