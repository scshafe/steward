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

    func testReadingActionsRequireTheCurrentSourceAndEmptyDraftRevision() throws {
        let client = try DesktopSession(stream: stream, checkpoint: nil) { self.saved = $0 }
        let text = "**Cafe\u{301}**\n\nKeep the original Markdown."
        let rows = [owner, row(2, "answer", text)]
        try read(client, rows, head: 2, status: "idle", completed: 1)
        let access = client.readingAccess
        let entry = try XCTUnwrap(client.reading?.row(at: 2)?.entry)
        XCTAssertEqual(client.source(for: entry, from: access), text)
        let normalized = ReadingTranscript.Entry(2, .answer, text.precomposedStringWithCanonicalMapping)
        XCTAssertNil(client.source(for: normalized, from: access))
        XCTAssertFalse(try client.editAsDraft(normalized, from: access))
        try client.edit("New work")
        XCTAssertFalse(try client.editAsDraft(entry, from: access))
        XCTAssertEqual(client.draft, "New work")
        try client.edit("")
        XCTAssertFalse(try client.editAsDraft(entry, from: access))
        XCTAssertEqual(client.source(for: entry, from: access), text)
        try client.pin(2)
        client.disconnect()
        XCTAssertNil(client.reading)
        XCTAssertNil(client.source(for: entry, from: access))
        try read(client, [owner], head: 2, status: "idle", completed: 1)
        XCTAssertNil(client.reading)
        XCTAssertFalse(client.readingAccess.canEdit)
        try read(client, [rows[1]], head: 2, status: "idle", completed: 1)
        XCTAssertEqual(client.timelineAnchor, 2)
        XCTAssertNil(client.source(for: entry, from: access))
        XCTAssertFalse(try client.editAsDraft(entry, from: access))
        let fresh = client.readingAccess
        XCTAssertTrue(try client.editAsDraft(entry, from: fresh))
        XCTAssertEqual(Array(client.draft.utf8), Array(text.utf8))
        XCTAssertFalse(client.composing)
        XCTAssertNil(client.outcome)
        let viewer = try open()
        try read(viewer, rows, head: 2, status: "idle", completed: 1)
        XCTAssertNil(viewer.source(for: entry, from: fresh))
        XCTAssertEqual(viewer.source(for: entry, from: viewer.readingAccess), text)
        XCTAssertFalse(try viewer.editAsDraft(entry, from: viewer.readingAccess))
    }

    func testFindDetourPreservesBookmarkDraftAndTailAndExpiresOnReconnect() throws {
        let client = try DesktopSession(stream: stream, checkpoint: nil) { self.saved = $0 }
        let rows = [owner, tool(2, 2, "read", "reserved"), tool(3, 2, "read", "recorded"),
                    row(4, "answer", "Follow the lantern on the hill.")]
        try read(client, rows, head: 4, status: "idle", completed: 1)
        try client.edit("An independent draft")
        try client.pin(1)
        let before = saved
        let access = client.readingAccess
        let feed = try XCTUnwrap(client.reading)
        let resolve: (ReadingTranscript.Entry) -> String? = { client.source(for: $0, from: access) }
        let hit = try XCTUnwrap(client.findVisible("LANTERN").positions.first.flatMap { feed.match(at: $0) })
        let receipt = try XCTUnwrap(feed.match(at: 3))
        XCTAssertEqual(receipt.id, 2)
        XCTAssertNil(receipt.resolve(in: feed) { $0.id == 3 ? nil : $0.source })
        var place = ReadingLocation(anchor: client.timelineAnchor, in: feed)
        place.inspect(hit, in: feed, resolve: resolve)
        XCTAssertEqual(place.destination, .row(4))
        place.changeMode(.chat)
        XCTAssertEqual(place.inspection, 4)
        XCTAssertNil(place.observe(2, origin: .user, in: feed, resolve: resolve))
        place.resume()
        XCTAssertEqual(place.destination, .row(1))
        place.jumpToLatest()
        place.inspect(receipt, in: feed, resolve: resolve)
        XCTAssertEqual(place.destination, .row(2))
        place.resume()
        XCTAssertEqual(place.destination, .tail)
        XCTAssertEqual(client.draft, "An independent draft")
        XCTAssertEqual(saved, before)
        client.disconnect()
        XCTAssertNil(hit.resolve(in: feed, using: resolve))
        try read(client, rows, head: 4, status: "idle", completed: 1)
        let refreshed = try XCTUnwrap(client.reading)
        place.inspect(hit, in: refreshed) { client.source(for: $0, from: client.readingAccess) }
        XCTAssertEqual(place.destination, .tail, "Even identical bytes cannot revive a previous visit")
        XCTAssertEqual(client.timelineAnchor, 1)
    }

    func testControllerLossWithoutNewRowsWithdrawsStaleInspection() throws {
        let client = try open()
        try read(client, [owner, tool(2, 2, "edit", "reserved")], head: 2)
        let access = client.readingAccess
        let pending = try XCTUnwrap(client.reading?.row(at: 2)?.entry)
        XCTAssertEqual(pending.evidence, .reserved(.edit, .pending))
        try read(client, [], head: 2)
        XCTAssertTrue(client.isCurrent(access))
        try read(client, [], head: 2, status: "held")
        XCTAssertFalse(client.isCurrent(access))
        XCTAssertNil(client.source(for: pending, from: access))
        let held = try XCTUnwrap(client.reading)
        XCTAssertEqual(held.attention.map(\.id), [1, 2])
        XCTAssertEqual(held.row(at: 1)?.entry.evidence, .turn(.unresolved))
        XCTAssertEqual(held.row(at: 2)?.entry.evidence, .reserved(.edit, .unresolved))
        XCTAssertNil(client.source(for: pending, from: client.readingAccess))
        XCTAssertNil(client.sendIntent)
    }

    func testIncrementalReaderRevisesOnlyTheUnsettledSuffix() throws {
        let client = try open()
        let first = [owner, row(2, "answer", "Chart")]
        try read(client, first, head: 2, status: "idle", completed: 1)
        let prefix = try XCTUnwrap(client.reading)
        let access = client.readingAccess
        let next = row(3, "owner", "Check", ["turn": 3, "outcome": "admitted"])
        let call = row(4, "tool", "Inspect", ["turn": 3, "call": 4, "tool": "read", "outcome": "reserved"])
        try read(client, [next, call], head: 4, completed: 1)
        let pending = try XCTUnwrap(client.reading)
        XCTAssertEqual(pending.contentIdentity, prefix.contentIdentity)
        XCTAssertNotEqual(pending.revision, prefix.revision)
        XCTAssertFalse(client.isCurrent(access))
        XCTAssertEqual(pending.row(at: 4)?.status?.tone, .pending)
        try read(client, [], head: 4, status: "held", completed: 1)
        XCTAssertEqual(client.reading?.issues.map(\.id), [3, 4])
        let result = row(5, "tool", "Found", ["turn": 3, "call": 4, "tool": "read", "outcome": "recorded"])
        let ending = [result, row(6, "answer", "Ready")]
        try read(client, ending, head: 6, completed: 1)
        XCTAssertEqual(client.reading?.row(at: 5)?.id, 4)
        XCTAssertEqual(client.reading?.issues.count, 0)
        let last = row(7, "owner", "Next", ["turn": 7, "outcome": "admitted"])
        let stop = row(8, "notice", DesktopLedger.emptyStop, ["turn": 7, "outcome": "noReply"])
        try read(client, [last, stop], head: 8, completed: 3)
        XCTAssertNil(client.reading?.row(at: 8))
        XCTAssertEqual(client.reading?.row(at: 3)?.entry.evidence, .turn(.completed))
        try read(client, [], head: 8, status: "idle", completed: 7)
        let actual = try XCTUnwrap(client.reading)
        let fresh = try open()
        try read(fresh, first + [next, call] + ending + [last, stop], head: 8, status: "idle", completed: 7)
        let expected = try XCTUnwrap(fresh.reading)
        XCTAssertEqual(actual.entries, expected.entries)
        XCTAssertEqual(actual.displayed.map(\.status), expected.displayed.map(\.status))
        XCTAssertEqual(actual.chapters.map(\.records), expected.chapters.map(\.records))
        XCTAssertEqual(actual.displayed.map { actual.receipt(for: $0.id)?.id },
                       expected.displayed.map { expected.receipt(for: $0.id)?.id })
        XCTAssertEqual(pending.row(at: 4)?.status?.tone, .pending)
        XCTAssertEqual(prefix.eventCount, 2)
        try read(client, [], head: 8, status: "idle", completed: 7, epoch: 2)
        XCTAssertNotEqual(client.reading?.contentIdentity, actual.contentIdentity)
    }

    func testLongConnectedConversationRetainsDraftAndAnchorWithoutPublishingPartialHistory() throws {
        let client = try DesktopSession(stream: stream, checkpoint: nil) { self.saved = $0 }
        try client.edit("Unsent chart note")
        for size in ReadingWorkload.sizes {
            let clock = ContinuousClock()
            var elapsed = Duration.zero
            for start in stride(from: 0, to: size, by: 96) {
                let end = min(size, start + 96)
                let page = ReadingWorkload.entries(start..<end).map { entry -> Object in
                    let kind: String
                    switch entry.role {
                    case .owner: kind = "owner"
                    case .tool: kind = "tool"
                    case .notice: kind = "notice"
                    default: kind = "answer"
                    }
                    return row(entry.id, kind, entry.source)
                }
                let began = clock.now
                try read(client, page, head: size, status: "idle", completed: nil)
                elapsed += began.duration(to: clock.now)
                if end < size { XCTAssertNil(client.reading) }
            }
            let feed = try XCTUnwrap(client.reading)
            XCTAssertEqual(feed.eventCount, size)
            XCTAssertEqual(feed.displayed.last?.id, size)
            try client.pin(size - 1)
            let access = client.readingAccess
            let append = row(size + 1, "owner", "New sector")
            let began = clock.now
            try read(client, [append], head: size + 1, completed: nil)
            let duration = began.duration(to: clock.now)
            XCTAssertEqual(client.reading?.contentIdentity, feed.contentIdentity)
            XCTAssertEqual(client.reading?.displayed.last?.id, size + 1)
            XCTAssertFalse(client.isCurrent(access))
            XCTAssertEqual(client.draft, "Unsent chart note")
            XCTAssertEqual(client.timelineAnchor, size - 1)
            client.disconnect()
            XCTAssertNil(client.reading)
            XCTAssertEqual(client.draft, "Unsent chart note")
            #if READING_BENCHMARK
            print("session n=\(size) pages=\(elapsed) append=\(duration)")
            #else
            _ = (elapsed, duration)
            #endif
        }
    }

    func testAdmissionBeforeOwnerKeepsBothDraftsAndPinsTheReceiptUntilVerified() throws {
        for typed in [false, true] {
            let host = DesktopSession.Preview(simulatedReceipts: typed)
            var disk: Data?
            func open() throws -> DesktopSession {
                try DesktopSession(stream: host.stream, checkpoint: disk) { disk = $0 }
            }
            var client = try open()
            for action in [DesktopSession.Action.read, .claim] {
                try client.receive(host.exchange(client.begin(action)))
            }
            try client.pin(1)
            try client.edit("Cafe\u{301}")
            _ = try host.exchange(client.begin(.submit))
            try client.edit("Next")
            client.disconnect()
            host.disconnect()
            client = try open()
            let sample = try XCTUnwrap(JSONSerialization.jsonObject(with: host.exchange(client.begin(.read))) as? Object)
            let rows = try XCTUnwrap(sample["rows"] as? [Object])
            client.disconnect()
            func page(_ slice: ArraySlice<Object>, status: String? = "accepted", strip: Bool = false) throws {
                let request = try XCTUnwrap(JSONSerialization.jsonObject(with: client.begin(.read)) as? Object)
                var reply = sample
                var key = try XCTUnwrap(request["lookup"] as? Object)
                key["status"] = status
                reply["request"] = request["request"]
                reply["receipt"] = status == nil ? nil : key
                reply["rows"] = Array(slice)
                if strip { reply["settledThrough"] = nil }
                try client.receive(JSONSerialization.data(withJSONObject: reply))
            }
            try page(rows.prefix(2))
            let pinned = try XCTUnwrap(disk)
            let bookmark = try XCTUnwrap(JSONSerialization.jsonObject(with: pinned) as? Object)
            XCTAssertEqual(bookmark["version"] as? Int, 6)
            XCTAssertEqual(Array(try XCTUnwrap(bookmark["original"] as? String).utf8), Array("Cafe\u{301}".utf8))
            client = try open()
            XCTAssertEqual(client.outcome, .unknown)
            XCTAssertFalse(client.canRestore)
            XCTAssertThrowsError(try page(rows.prefix(2), status: nil))
            XCTAssertThrowsError(try page(rows.prefix(2), status: "rejected"))
            if typed { XCTAssertThrowsError(try page(rows.prefix(2), strip: true)) }
            try page(rows.prefix(2))
            var changed = rows
            changed[2]["body"] = "Café"
            XCTAssertThrowsError(try page(changed.dropFirst(2)))
            XCTAssertEqual(disk, pinned)
            XCTAssertNil(client.reading)
            client = try open()
            try page(rows.prefix(2))
            try page(rows.dropFirst(2))
            XCTAssertEqual(client.outcome, .accepted)
            XCTAssertEqual(client.anchor, 1)
            XCTAssertEqual(client.draft, "Next")
            XCTAssertNil(client.sendIntent)
            let verified = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(disk)) as? Object)
            XCTAssertEqual(verified["version"] as? Int, 1)
            XCTAssertNil(verified["original"])
            XCTAssertNotNil(verified["key"])
            XCTAssertEqual(try open().outcome, .accepted)
        }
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
                if receipt == "accepted" {
                    response["status"] = "running"
                    response["head"] = 4
                    response["mayClaim"] = false
                    if typed { response["settledThrough"] = 0 }
                }
                if downgrade { response["settledThrough"] = nil }
                try client.receive(JSONSerialization.data(withJSONObject: response))
            }
            let initial = saved
            try page(rows.prefix(2), receipt: "accepted")
            client = try reader()
            try page(rows.prefix(2))
            let promoted = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(saved)) as? Object)
            XCTAssertEqual(promoted["version"] as? Int, 3)
            XCTAssertEqual(promoted["original"] as? String, "Fold")
            XCTAssertNil(promoted["admitting"])
            client = try reader()
            XCTAssertThrowsError(try page(rows.prefix(2), receipt: "accepted"))
            try page(rows[...])
            XCTAssertEqual(client.outcome, .completed)
            XCTAssertEqual(client.draft, "Next")
            XCTAssertEqual(client.anchor, 1)
            saved = initial
            client = try reader()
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
        XCTAssertEqual(client.reading?.entries.map(\.role), [.owner])
        XCTAssertNil(client.reading?.match(at: 2))
        XCTAssertFalse(client.findVisible(DesktopLedger.emptyStop).positions.contains(2))
        XCTAssertEqual(client.activity(for: client.rows[0])?.title, "Turn unresolved")
        client.disconnect()
        try read(client, [owner, stop], head: 2)
        let before = client.readingAccess
        try read(client, [], head: 2, status: "idle", completed: 1)
        XCTAssertFalse(client.isCurrent(before))
        XCTAssertEqual(client.reading?.rows.map(\.entry.role), [.owner, .notice])
        XCTAssertEqual(client.reading?.row(at: 1)?.entry.evidence, .turn(.emptyStop))
        XCTAssertEqual(client.reading?.row(at: 2)?.entry.source, DesktopLedger.emptyStop)
        XCTAssertTrue(client.findVisible(DesktopLedger.emptyStop).positions.contains(2))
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

    func testLegacyInterimReplyAndUnconfirmedEditDoNotMakeACompletedTurn() throws {
        try loseSubmit()
        let client = try open()
        let prefix = [row(1, "owner", "Check sample"), row(2, "answer", "Checking the kite."),
                      row(3, "tool", "edit · started")]
        let stop = row(4, "notice", "Interrupted before a final reply. The last edit is unconfirmed.")
        let next = row(5, "owner", "Another kite")
        for tail in [[], [stop], [stop, next, row(6, "answer", "The sail held.")]] {
            let history = prefix + tail
            XCTAssertThrowsError(try read(client, history, head: history.count, status: "idle",
                                          completed: nil, receipt: "completed"))
            XCTAssertNil(client.reading)
            XCTAssertEqual(client.outcome, .unknown)
            XCTAssertEqual(client.draft, "Second draft")
        }
        try read(client, prefix + [row(4, "tool", "edit · finished"), row(5, "answer", "Done.")],
                 head: 5, status: "idle", completed: nil, receipt: "completed")
        XCTAssertEqual(client.outcome, .completed)
        XCTAssertNil(client.reading?.row(at: 4)?.entry.evidence)
    }

    func testFinalAnswerCanPrecedeSuccessfulCompactionAcrossPages() throws {
        for typed in [false, true] {
            try loseSubmit()
            let first = typed ? owner : row(1, "owner", "Check sample")
            let watermark = typed ? 1 : nil
            let reply = [first, row(2, "answer", "The sail held.")]
            let started = row(3, "notice", "Compacting context")
            let finished = row(4, "notice", "Context compacted")
            let client = try open()
            for tail in [[started], [started, row(4, "notice", "Interrupted · inspect before continuing")],
                         [row(3, "notice", "Context compacted")]] {
                XCTAssertThrowsError(try read(client, reply + tail, head: 2 + tail.count, status: "idle",
                                              completed: watermark, receipt: "completed"))
                XCTAssertEqual(client.outcome, .unknown)
            }
            try read(client, reply + [started], head: 4, status: "idle", completed: watermark, receipt: "completed")
            XCTAssertFalse(client.visible)
            XCTAssertEqual(client.outcome, .unknown)
            let reopened = try open()
            try read(reopened, reply + [started], head: 4, status: "idle", completed: watermark, receipt: "completed")
            try read(reopened, [finished], head: 4, status: "idle", completed: watermark, receipt: "completed")
            XCTAssertEqual(reopened.outcome, .completed)
            XCTAssertEqual(reopened.draft, "Second draft")
            XCTAssertEqual(reopened.reading?.entries.map(\.role), [.owner, .answer, .notice, .notice])
            XCTAssertEqual(reopened.reading?.row(at: 1)?.entry.evidence, typed ? .turn(.completed) : nil)
            XCTAssertEqual(try open().outcome, .completed)
        }
    }

    func testRecordedInterruptionWaitsForTheNextOwnerAcrossRestart() throws {
        try loseSubmit()
        let prefix = [row(1, "owner", "Check sample"), row(2, "tool", "read · started"),
                      row(3, "tool", "read · finished"), row(4, "notice", DesktopLedger.interruption)]
        let initial = saved
        func interrupted(_ client: DesktopSession, _ rows: [Object]) throws {
            try read(client, rows, head: 6, status: "idle", completed: nil, receipt: "interrupted", end: 4, epoch: 2)
        }
        for kind in ["answer", "tool"] {
            let client = try open()
            XCTAssertThrowsError(try interrupted(client, prefix + [row(5, kind, "Still working")]))
            XCTAssertEqual(saved, initial)
            XCTAssertNil(client.reading)
            guard saved == initial else { return }
        }
        try interrupted(open(), prefix)
        let pinned = try XCTUnwrap(saved)
        let bookmark = try XCTUnwrap(JSONSerialization.jsonObject(with: pinned) as? Object)
        XCTAssertEqual(bookmark["original"] as? String, "Check sample")
        XCTAssertNotNil(bookmark["key"])
        XCTAssertNotNil(bookmark["checking"])
        for kind in ["answer", "tool"] {
            let client = try open()
            try interrupted(client, prefix)
            XCTAssertEqual(client.outcome, .unknown)
            XCTAssertThrowsError(try interrupted(client, [row(5, kind, "Still working")]))
            XCTAssertEqual(saved, pinned)
            XCTAssertNil(client.reading)
            XCTAssertEqual(client.draft, "Second draft")
        }
        let client = try open()
        try interrupted(client, prefix)
        try interrupted(client, [row(5, "owner", "Next question"), row(6, "answer", "Another reply")])
        XCTAssertEqual(client.outcome, .interrupted)
        XCTAssertEqual(client.reading?.row(at: 1)?.entry.evidence, .turn(.interrupted))
        XCTAssertEqual(client.draft, "Second draft")
        let settled = try open()
        try read(settled, prefix, head: 6, status: "idle", completed: nil, epoch: 2)
        XCTAssertThrowsError(try read(settled, [row(5, "answer", "Contradiction")],
                                      head: 6, status: "idle", completed: nil, epoch: 2))
        XCTAssertNil(settled.reading)
    }

    func testSettledCheckAfterInterimReplyStillNeedsAFinalAnswer() throws {
        let client = try open()
        let prefix = [owner, row(2, "answer", "Checking the kite."), tool(3, 3, "bash", "reserved"),
                      tool(4, 3, "bash", "syntaxPassed")]
        try read(client, prefix, head: 4)
        XCTAssertEqual(client.reading?.row(at: 3)?.status?.tone, .success)
        XCTAssertThrowsError(try read(client, [], head: 4, status: "idle", completed: 1))
        XCTAssertNil(client.reading)
        try read(client, prefix, head: 5, status: "idle", completed: 1)
        try read(client, [row(5, "answer", "Syntax checked.")], head: 5, status: "idle", completed: 1)
        XCTAssertEqual(client.reading?.row(at: 1)?.entry.evidence, .turn(.completed))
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
        let access = client.readingAccess
        let result = try XCTUnwrap(client.reading?.receipt(for: 5)?.result)
        XCTAssertEqual(result.id, 4)
        XCTAssertEqual(client.source(for: result, from: access), "Legacy activity")
        XCTAssertEqual(client.reading?.row(at: 4)?.id, 2)
        try read(client, [], head: 5, status: "idle", completed: 1)
        XCTAssertNil(client.source(for: result, from: access))
        XCTAssertEqual(client.reading?.row(at: 1)?.entry.evidence, .turn(.completed))
        XCTAssertEqual(client.reading?.attention.map(\.id), [2])
        XCTAssertEqual(client.reading?.receipt(for: 5)?.status?.tone, .failure)
        XCTAssertEqual(client.reading?.receipt(for: 5)?.status?.detail, check.detail)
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
        XCTAssertNil(reopened.reading)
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
        let runner = try XCTUnwrap(client.reading?.row(at: 7))
        XCTAssertEqual(runner.id, 6)
        XCTAssertEqual(runner.status?.tone, .neutral)
        XCTAssertTrue(try XCTUnwrap(runner.status).detail.contains("counts unavailable"))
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
