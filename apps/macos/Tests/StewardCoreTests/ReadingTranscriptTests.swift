import Foundation
import XCTest
@testable import StewardCore

final class ReadingTranscriptTests: XCTestCase {
    typealias Feed = ReadingTranscript

    private func resolve(_ entry: Feed.Entry) -> String? { entry.source }

    func testActivityReviewRequiresTypedOperationsAndPagesPastUnrelatedEvents() throws {
        var events: [Feed.Entry] = [
            .init(1, .owner, "Check the marker"),
            .init(2, .tool, "Edit", evidence: .reserved(.edit, .pending)),
            .init(3, .tool, "No action", evidence: .result(call: 2, tool: .edit, outcome: .refused, detail: "Outside scope")),
            .init(4, .answer, "All tests passed and the file was changed."),
            .init(5, .tool, "Isolated tests passed"),
            .init(6, .tool, "Verify", evidence: .reserved(.check, .pending)),
            .init(7, .tool, "Done", evidence: .result(call: 6, tool: .check, outcome: .testsFailed, detail: "Marker failed")),
            .init(8, .tool, "Write", evidence: .reserved(.write, .unresolved)),
            .init(9, .tool, "Checking", evidence: .reserved(.check, .pending), provisional: true)
        ]
        events += (10...108).map { Feed.Entry($0, .notice, "Example") }
        let feed = Feed(events)
        let first = feed.reviewPage(.checks)
        XCTAssertTrue(first.matches.isEmpty)
        let second = feed.reviewPage(.checks, after: try XCTUnwrap(first.next))
        XCTAssertEqual(second.matches.map(\.id), [6])
        XCTAssertNil(second.next)
        let failed = try XCTUnwrap(second.matches.first)
        XCTAssertEqual(failed.resolve(in: feed, using: resolve)?.status?.tone, .failure)
        XCTAssertNil(failed.resolve(in: feed) { $0.id == 7 ? nil : $0.source })
        XCTAssertEqual(feed.reviewPage(.attention).matches.map(\.id), [8, 6, 2])
        XCTAssertEqual(feed.reviewPage(.edits, after: 96).matches.map(\.id), [8, 2])
        XCTAssertEqual(feed.reviewPage(.edits, phrase: "SCOPE", after: 96).matches.map(\.id), [2])
        XCTAssertEqual(feed.reviewPage(.all).matches.count, 20)
        XCTAssertNil(feed.reviewPage(.all, after: .max).next)
    }

    func testBothLayoutWindowsTraverseTheEntireProjectionIncludingALongTurn() throws {
        let entries = ReadingWorkload.entries(0..<10_000)
        let feed = Feed(entries)
        XCTAssertEqual(feed.displayIndex(of: 2), feed.displayIndex(of: 3))
        XCTAssertEqual(feed.activityIndex(of: 2), feed.activityIndex(of: 3))
        XCTAssertNil(feed.activityIndex(of: 4))
        var chat = ReadingWindow(), execution = ReadingWindow()
        for i in feed.displayed.indices.reversed() {
            let id = feed.displayed[i].id
            let span = chat.range(around: try XCTUnwrap(feed.displayIndex(of: id)), count: feed.displayed.count)
            XCTAssertTrue(span.contains(i))
            XCTAssertLessThanOrEqual(span.count, 144)
            chat.remember(span)
        }
        for projection in [feed, Feed((1...800).map { Feed.Entry($0, .notice, "Example") })] {
            for i in projection.activities.indices {
                let id = projection.activities[i].id
                let span = execution.range(around: try XCTUnwrap(projection.activityIndex(of: id)),
                                           count: projection.activities.count)
                XCTAssertTrue(span.contains(i))
                if span.lowerBound != execution.start || i == 0 {
                    let indices = projection.chapters(overlapping: span).flatMap { $0.records.clamped(to: span) }
                    XCTAssertEqual(indices, Array(span))
                }
                execution.remember(span)
            }
        }
        XCTAssertTrue(Feed([]).chapters(overlapping: 0..<0).isEmpty)
        XCTAssertEqual(execution.range(around: 0, count: 3), 0..<3)
    }

    func testReaderCanInspectAnotherWritersReceiptAndReturnToTheMarkdownAnswer() throws {
        var conversation = try XCTUnwrap(Desk().sessions.first { $0.id == "receipts" })
        conversation.draft = "Keep **this** unsent"
        let editor = conversation
        let feed = try XCTUnwrap(conversation.readingTranscript)
        let before = Feed(Array(feed.entries.prefix(12)))
        var place = ReadingLocation(anchor: conversation.anchor, in: before)
        XCTAssertEqual(place.reading, 12)
        XCTAssertEqual(before.row(at: 12)?.entry.role, .answer)
        XCTAssertEqual(feed.row(at: 1)?.status?.title, "Message interrupted")
        XCTAssertEqual(feed.row(at: 2)?.status?.tone, .neutral, "Legacy success text is not evidence")
        XCTAssertEqual(feed.row(at: 3)?.status?.title, "Conversation completed")
        XCTAssertEqual(feed.row(at: 4)?.status?.title, "Stopped without a reply")
        XCTAssertEqual(feed.row(at: 13)?.status?.title, "Message admitted")
        XCTAssertEqual(feed.row(at: 14)?.status?.title, "Edit unresolved")
        XCTAssertEqual(feed.attention.map(\.id), [1, 6, 8, 14])

        conversation.mode = .split
        place.openExecution(in: feed)
        XCTAssertEqual(place.execution, 14)
        XCTAssertEqual(place.reading, 12, "Another writer cannot move the conversation")
        place.inspect(14, in: feed, resolve: resolve)
        XCTAssertEqual(place.target, 14)
        conversation.mode = .terminal
        place.changeMode(.terminal)
        XCTAssertEqual(place.target, 14)
        XCTAssertEqual(feed.row(at: 14)?.entry.source, "Edit reserved · waiting for an outcome")
        XCTAssertNil(place.observe(13, origin: .programmatic, in: feed, resolve: resolve))
        XCTAssertNil(place.observe(13, origin: .user, in: feed, resolve: resolve), "Inspection is a detour")
        conversation.mode = .chat
        place.changeMode(.chat)
        XCTAssertEqual(place.target, 12)
        XCTAssertTrue(conversation.acceptsEditor(editor))
        XCTAssertEqual(conversation.draft, "Keep **this** unsent")
        XCTAssertEqual(conversation.readingIdentity, editor.readingIdentity)
    }

    func testInterruptedEditAndLaterConflictStaySeparateThroughRecovery() throws {
        var desk = Desk()
        desk.openWorkspace(preferred: .chat)
        let index = try XCTUnwrap(desk.sessions.firstIndex { $0.id == "recovery" })
        desk.select(index)
        desk.sessions[index].mode = .split
        desk.sessions[index].draft = "Unsent buoy sketch"
        let snapshot = desk.sessions[index]
        let feed = try XCTUnwrap(snapshot.readingTranscript)
        func original(_ entry: Feed.Entry) -> String? {
            desk.sessions[index].readingEvent(entry, from: snapshot)?.source
        }

        let firstTurn = Feed(Array(feed.entries.prefix(4)))
        let edit = try XCTUnwrap(firstTurn.row(at: 4))
        let admitted = Feed(firstTurn.entries.map { entry in
            switch entry.id {
            case 1: return Feed.Entry(1, .owner, entry.source, evidence: .turn(.admitted))
            case 4: return Feed.Entry(4, .tool, entry.source, evidence: .reserved(.edit, .pending))
            default: return entry
            }
        })
        var place = ReadingLocation(anchor: nil, in: admitted, followLatest: true)
        XCTAssertEqual(admitted.row(at: 1)?.status?.title, "Message admitted")
        XCTAssertEqual(admitted.row(at: 4)?.status?.tone, .pending)
        XCTAssertEqual(place.contentChanged(in: firstTurn), .tail)
        XCTAssertEqual(firstTurn.row(at: 1)?.status?.title, "Message interrupted")
        XCTAssertEqual(firstTurn.row(at: 2)?.status?.title, "Tool history · no receipt")
        XCTAssertEqual(firstTurn.row(at: 3)?.entry.eventLabel, "Provisional")
        XCTAssertEqual(firstTurn.receipt(for: 3)?.id, 4)
        XCTAssertEqual(edit.status?.tone, .attention)
        XCTAssertNil(edit.result)
        XCTAssertEqual(place.contentChanged(in: feed), .tail)
        place.pause(in: feed)
        XCTAssertEqual(place.reading, snapshot.anchor)
        XCTAssertEqual(feed.attention.map(\.id), [1, 4])
        XCTAssertEqual(feed.receipt(for: 3)?.id, 4)
        XCTAssertNil(feed.row(at: 4)?.result, "The later conflict isn't a result for the lost edit")
        XCTAssertEqual(feed.row(at: 5)?.status?.title, "Conversation completed")
        let conflict = try XCTUnwrap(feed.receipt(for: 8))
        XCTAssertEqual(conflict.id, 6)
        XCTAssertEqual(conflict.result?.id, 7)
        XCTAssertEqual(conflict.status?.title, "Edit · no change")
        XCTAssertEqual(conflict.status?.tone, .neutral)
        XCTAssertEqual(feed.rows.filter { $0.entry.role == .answer && !$0.entry.provisional }.map(\.id), [8])

        var disclosure = ReadingDisclosure()
        place.showReceipt(for: 3, in: feed, resolve: original)
        let first = try XCTUnwrap(place.receiptVisit)
        XCTAssertEqual(first.position, 4)
        disclosure.set(false, for: edit, visit: first, resolve: original)
        XCTAssertFalse(disclosure.isOpen(edit, visit: first, terminal: false))
        place.scrollExecution(to: 7, in: feed, resolve: original)
        XCTAssertEqual(place.execution, 6)
        XCTAssertNil(place.contentChanged(in: feed))
        place.showReceipt(for: 3, in: feed, resolve: original)
        let repeatVisit = try XCTUnwrap(place.receiptVisit)
        XCTAssertNotEqual(first, repeatVisit)
        XCTAssertEqual(repeatVisit.position, 4)
        XCTAssertEqual(place.execution, 4)
        XCTAssertTrue(disclosure.isOpen(edit, visit: repeatVisit, terminal: false))
        place.inspect(4, in: feed, resolve: original)
        place.changeMode(.terminal)
        XCTAssertEqual(place.destination, .row(4))
        place.changeMode(.chat)
        XCTAssertEqual(place.destination, .row(8))
        XCTAssertFalse(place.following)

        // A disconnect that withdraws history must discard both panes. Replay
        // starts with only the interrupted turn, not the bookmarked final page.
        XCTAssertNil(place.contentChanged(in: nil))
        XCTAssertNil(place.execution)
        XCTAssertNil(place.receiptVisit)
        desk.leaveWorkspace()
        desk.openWorkspace(preferred: .terminal)
        let live = desk.sessions[index]
        XCTAssertEqual(live.mode, .split)
        XCTAssertEqual(live.draft, "Unsent buoy sketch")
        let replay = try XCTUnwrap(live.readingTranscript)
        let page = Feed(Array(replay.entries.prefix(4)))
        place = ReadingLocation(anchor: live.anchor, in: page, followLatest: false)
        place.openExecution(in: page)
        XCTAssertEqual(place.execution, 4)
        XCTAssertNil(place.destination)
        XCTAssertEqual(place.contentChanged(in: replay), .row(8))
        place.showReceipt(for: 8, in: feed, resolve: original)
        place.scrollExecution(to: 7, in: feed, resolve: original)
        XCTAssertNil(place.receiptVisit)
        XCTAssertEqual(place.execution, 4, "A delayed scroll cannot move the new reader")
        place.showReceipt(for: 3, in: replay) { live.readingEvent($0, from: live)?.source }
        XCTAssertEqual(place.receiptVisit?.position, 4)
        let restored = try XCTUnwrap(replay.receipt(for: 3))
        XCTAssertNil(restored.result)
        XCTAssertTrue(ReadingDisclosure().isOpen(restored, visit: nil, terminal: false))
        XCTAssertEqual(place.destination, .row(8))
    }

    func testResultAliasesRetainBothOriginalPositionsAndNeverBecomeAnotherInvocation() throws {
        let feed = try XCTUnwrap(Desk().sessions.first { $0.id == "receipts" }?.readingTranscript)
        XCTAssertEqual(feed.rows.map(\.id), [1, 2, 3, 4, 5, 6, 8, 10, 12, 13, 14])
        let row = try XCTUnwrap(feed.row(at: 7))
        XCTAssertEqual(row.id, 6)
        XCTAssertEqual(row.entry.source, feed.entries[5].source)
        XCTAssertEqual(row.result?.source, feed.entries[6].source)
        XCTAssertEqual(row.status?.tone, .failure)
        XCTAssertEqual(feed.row(at: 9)?.status?.title, "Policy refusal · no action")
        let passed = try XCTUnwrap(feed.row(at: 11))
        XCTAssertEqual(passed.status?.tone, .success)
        for terminal in [false, true] {
            let disclosure = ReadingDisclosure()
            XCTAssertFalse(disclosure.isOpen(passed, visit: nil, terminal: terminal))
            for issue in feed.attention { XCTAssertTrue(disclosure.isOpen(issue, visit: nil, terminal: terminal)) }
        }
        XCTAssertEqual(feed.step(from: 7, by: 1), 8)
        XCTAssertEqual(feed.step(from: 10, by: -1), 8)
        XCTAssertEqual(feed.step(from: 14, by: .max), 14)
        var place = ReadingLocation(anchor: 7, in: feed)
        XCTAssertEqual(place.target, 6)
        place.showReceipt(for: 12, in: feed, resolve: resolve)
        XCTAssertEqual(place.execution, 6, "Use this turn’s first issue, not another owner’s")
        XCTAssertEqual(place.reading, 6)
        place.inspect(9, in: feed, resolve: resolve)
        XCTAssertEqual(place.target, 8)
        place.resume()
        XCTAssertEqual(place.target, 6)
        XCTAssertEqual(place.observe(12, origin: .user, in: feed, resolve: resolve)?.id, 12)
        XCTAssertEqual(place.execution, 6, "Ordinary left scrolling never drives the right pane")
        XCTAssertEqual(feed.receipt(for: 1)?.id, 1, "An interruption is not its neighboring tool")
        XCTAssertEqual(feed.receipt(for: 4)?.id, 4)
    }

    func testLateResultReplacesOnlyTheReservationAndRestoresAnAliasAcrossPages() throws {
        let reservation = Feed.Entry(42, .tool, "Tests passed", evidence: .reserved(.check, .pending))
        let partial = Feed([.init(15, .owner, "A", evidence: .turn(.running)), reservation])
        var place = ReadingLocation(anchor: 57, in: partial)
        XCTAssertNil(place.target)
        XCTAssertNil(place.observe(15, origin: .layout, in: partial, resolve: resolve), "Do not pin a replay page")
        XCTAssertEqual(partial.row(at: 42)?.status?.tone, .pending)
        let complete = Feed(partial.entries + [
            .init(48, .notice, "Context changed"),
            .init(57, .tool, "Tests passed", evidence: .result(call: 42, tool: .check, outcome: .testsFailed, detail: "1 failed"))
        ])
        XCTAssertTrue(place.restore(in: complete))
        XCTAssertEqual(place.target, 42)
        XCTAssertFalse(place.restore(in: complete))
        XCTAssertEqual(complete.execution.map(\.id), [15, 42, 48])
        XCTAssertEqual(complete.row(at: 57)?.status?.tone, .failure)
        XCTAssertEqual(complete.row(at: 57)?.status?.detail, "1 failed")
        XCTAssertEqual(complete.step(from: 57, by: .min), 15)
        XCTAssertEqual(complete.step(from: nil, by: 1), 42)
        XCTAssertNil(Feed([]).step(from: nil, by: 1))
    }

    func testLegacyProseProvisionalOutputAndEmptyStringsAreNotFacts() {
        let transcript = Feed([
            .init(1, .owner, "A", evidence: .turn(.completed)),
            .init(2, .tool, "✓ Edit verified · receipt #8"),
            .init(3, .tool, "Passed", evidence: .reserved(.edit, .pending), provisional: true),
            .init(4, .answer, "**All tests passed.**", evidence: .turn(.completed)),
            .init(5, .answer, ""),
            .init(6, .notice, "Tests failed.")
        ])
        XCTAssertEqual(transcript.rows.compactMap { $0.status?.tone }, [.neutral, .neutral, .pending])
        XCTAssertNil(transcript.row(at: 5)?.status)
        XCTAssertTrue(transcript.attention.isEmpty)
        XCTAssertEqual(transcript.execution.map(\.id), [1, 2, 3, 6])
        var place = ReadingLocation(anchor: 1, in: transcript)
        place.inspect(4, in: transcript, resolve: resolve)
        place.inspect(999, in: transcript, resolve: resolve)
        XCTAssertNil(place.inspection)
        XCTAssertNil(place.observe(999, origin: .user, in: transcript, resolve: resolve))
        XCTAssertEqual(place.reading, 1)
    }

    func testOrphanDuplicateContradictoryAndCrossTurnResultsCannotPromoteAnInvocation() {
        let reserved = Feed.Entry(1, .tool, "Read", evidence: .reserved(.read, .unresolved))
        let recorded = Feed.Entry(3, .tool, "Read", evidence: .result(call: 1, tool: .read, outcome: .recorded, detail: ""))
        let second = Feed.Entry(5, .tool, "Duplicate", evidence: .result(call: 1, tool: .read, outcome: .recorded, detail: ""))
        let wrongTool = Feed.Entry(3, .tool, "Write", evidence: .result(call: 1, tool: .write, outcome: .changed, detail: ""))
        let wrongOutcome = Feed.Entry(3, .tool, "Read", evidence: .result(call: 1, tool: .read, outcome: .changed, detail: ""))
        for entries in [[reserved, recorded, second], [reserved, wrongTool], [reserved, wrongOutcome],
                        [reserved, Feed.Entry(2, .owner, "Later"), recorded]] {
            let feed = Feed(entries)
            XCTAssertEqual(feed.rows.map(\.id), entries.map(\.id))
            XCTAssertNil(feed.row(at: 1)?.result)
            XCTAssertEqual(feed.row(at: 1)?.status?.tone, .attention)
            XCTAssertEqual(feed.row(at: 3)?.status?.tone, .neutral)
        }
        XCTAssertTrue(Feed([recorded, reserved]).rows.isEmpty)
        XCTAssertTrue(Feed([reserved, reserved]).rows.isEmpty)
        XCTAssertEqual(Feed([reserved, recorded]).row(at: 1)?.status?.tone, .neutral)
    }

    func testExplicitOutcomesStayIndependentOfCompletionAndProse() {
        let cases: [(Feed.Tool, Feed.Outcome, Feed.Status.Tone)] = [
            (.edit, .changed, .success), (.write, .unchanged, .neutral), (.read, .recorded, .neutral),
            (.write, .refused, .attention), (.check, .syntaxPassed, .success), (.check, .syntaxFailed, .failure),
            (.check, .testsPassed, .success), (.check, .testsFailed, .failure)
        ]
        for (tool, outcome, expected) in cases {
            let feed = Feed([.init(1, .owner, "A", evidence: .turn(.completed)),
                             .init(2, .tool, "Starting", evidence: .reserved(tool, .pending)),
                             .init(3, .tool, "Done", evidence: .result(call: 2, tool: tool, outcome: outcome, detail: ""))])
            XCTAssertEqual(feed.rows.count, 2)
            XCTAssertEqual(feed.row(at: 1)?.status?.tone, .neutral)
            XCTAssertEqual(feed.row(at: 3)?.status?.tone, expected)
        }
    }

    func testWithdrawalInvalidatesBothPanesAndDelayedSourceActionsWithoutClearingDraft() throws {
        var session = try Conversation(exercise: DevelopmentExercise())
        session.draft = "Unsent"
        let old = session
        let entry = try XCTUnwrap(session.readingTranscript?.execution.first?.entry)
        XCTAssertNotNil(session.readingEvent(entry, from: old))
        session.simulate(.toggleHistory)
        XCTAssertNil(session.readingTranscript)
        XCTAssertNil(session.readingEvent(entry, from: old))
        XCTAssertNotEqual(session.readingIdentity, old.readingIdentity)
        for _ in 0..<5 { session.simulate(.tick) }
        XCTAssertNil(session.readingTranscript)
        session.simulate(.toggleHistory)
        for _ in 0..<5 { session.simulate(.tick) }
        XCTAssertNotNil(session.readingTranscript)
        XCTAssertNil(session.readingEvent(entry, from: old), "Regrant does not revive a captured action")
        let current = try XCTUnwrap(session.readingTranscript?.execution.first?.entry)
        XCTAssertNotNil(session.readingEvent(current, from: session))
        XCTAssertEqual(session.draft, "Unsent")
    }

    func testMissingPositionsDoNotTrapNavigationOrCrossReaders() throws {
        var desk = Desk()
        let old = desk.sessions[0]
        let entry = try XCTUnwrap(old.readingTranscript?.rows.first?.entry)
        XCTAssertEqual(old.mode, .chat)
        desk.select(1)
        XCTAssertNil(desk.sessions[1].readingEvent(entry, from: old))
        desk.select(0)
        XCTAssertNil(desk.sessions[0].readingEvent(entry, from: old))
        let sparse = Feed([entry, .init(8, .owner, "Next", evidence: .turn(.pending))])
        var place = ReadingLocation(anchor: 3, in: sparse)
        XCTAssertEqual(place.observe(8, origin: .user, in: sparse, resolve: resolve)?.id, 8)
        XCTAssertEqual(sparse.row(at: 8)?.status?.title, "Submission pending")
        place.inspect(8, in: sparse, resolve: resolve)
        place.navigate(to: 1, in: sparse)
        XCTAssertNil(place.inspection)
        XCTAssertEqual(place.target, 1)
        XCTAssertNil(sparse.receipt(for: 1), "No linking to a later owner’s operation")
    }

    func testSearchCanFollowAnAppendButCannotReopenAfterReplacement() throws {
        let original = Feed([.init(1, .owner, "Plan the route"), .init(2, .answer, "The bridge"),
                             .init(3, .answer, "Not final", provisional: true)])
        XCTAssertNil(original.match(at: 3))
        let match = try XCTUnwrap(original.match(at: 2))
        var place = ReadingLocation(anchor: 1, in: original)
        place.inspect(match, in: original, resolve: resolve)
        let appended = try XCTUnwrap(original.updating([.init(4, .answer, "Continue")]))
        XCTAssertNil(place.contentChanged(in: appended))
        XCTAssertEqual(place.destination, .row(2))
        let corrected = try XCTUnwrap(appended.updating([.init(2, .answer, "The ford")], replacingFrom: 2))
        XCTAssertEqual(place.contentChanged(in: corrected), .row(1))
        place.inspect(match, in: corrected, resolve: resolve)
        XCTAssertNil(place.inspection)
        XCTAssertEqual(place.destination, .row(1))
    }

    func testFoldingAnOrphanResultRetiresItsVisitsButNotTheBookmark() {
        let owner = Feed.Entry(1, .owner, "Check the lamp")
        let result = Feed.Entry(3, .tool, "Lamp", evidence: .result(call: 2, tool: .check, outcome: .syntaxPassed, detail: ""))
        let partial = Feed([owner, result])
        var place = ReadingLocation(anchor: 1, in: partial)
        place.showReceipt(for: 3, in: partial, resolve: resolve)
        place.inspect(3, in: partial, resolve: resolve)
        XCTAssertEqual(place.destination, .row(3))
        let full = Feed([owner, .init(2, .tool, "Lamp", evidence: .reserved(.check, .pending)), result])
        XCTAssertEqual(place.contentChanged(in: full), .row(1))
        XCTAssertNil(place.inspectionVisit)
        XCTAssertNil(place.receiptVisit)
        XCTAssertEqual(place.execution, 2)
    }

    func testEveryCutOfTheBuoyExhibitIncludingHiddenResultBoundaries() throws {
        let recovery = try XCTUnwrap(Desk().sessions.first { $0.id == "recovery" }?.readingTranscript)
        let journal = recovery.entries
        for split in 0...journal.count {
            let head = Feed(Array(journal[..<split]))
            let restored = try XCTUnwrap(head.updating(Array(journal[split...])))
            XCTAssertEqual(restored.entries, journal)
            XCTAssertEqual(restored.displayed.map(\.id), [1, 2, 3, 4, 5, 6, 8])
            XCTAssertEqual(restored.issues.map(\.id), [1, 4])
            XCTAssertEqual(restored.receipt(for: 3)?.id, 4)
            XCTAssertEqual(restored.receipt(for: 8)?.id, 6)
            XCTAssertEqual(restored.chapters.map(\.owner), [1, 5])
            XCTAssertEqual(restored.chapters.map { restored.activities[$0.records].map(\.id) }, [[1, 2, 4], [5, 6]])
            XCTAssertEqual(head.eventCount, split)
        }
        let pending = try XCTUnwrap(recovery.updating([], replacingFrom: 7))
        XCTAssertNil(pending.row(at: 6)?.result)
        XCTAssertNotNil(recovery.row(at: 6)?.result)
        XCTAssertNil(pending.updating([journal[5]]), "Duplicate position on catch-up")
        XCTAssertNil(pending.updating([journal[7], journal[6]]), "Reversed page")
        XCTAssertNil(pending.updating([journal[0]], replacingFrom: 5), "Replacement precedes its boundary")
    }

    func testViewportUsesOnlyIntersectingRowsNotPaddingOrProgress() {
        let frames = [9: CGRect(x: 0, y: 70, width: 90, height: 20),
                      2: CGRect(x: 0, y: 0, width: 90, height: 60)]
        func top(_ y: CGFloat) -> Int? {
            ReadingLocation.leadingRow(frames, visible: CGRect(x: 0, y: y, width: 90, height: 40))
        }
        XCTAssertEqual(top(59), 2)
        XCTAssertEqual(top(60), 9)
        XCTAssertNil(top(91))
    }

    func testShortRowSurvivesFoldingResizeAndViewportEchoesUntilDeliberateInput() {
        let page = Feed([.init(1, .owner, "Check the tide chart", evidence: .turn(.running)),
                         .init(2, .tool, "Chart", evidence: .reserved(.check, .pending)),
                         .init(3, .answer, "Dusk.")])
        var place = ReadingLocation(anchor: nil, in: page, followLatest: true)
        place.pause(in: page)
        let more = Feed(page.entries + [
            .init(7, .tool, "Chart", evidence: .result(call: 2, tool: .check, outcome: .syntaxPassed, detail: "")),
            .init(9, .notice, "Another page")
        ])
        XCTAssertNil(place.contentChanged(in: more))
        XCTAssertEqual(more.row(at: 7)?.id, 2)
        place.scrollExecution(to: 7, in: more, resolve: resolve)
        XCTAssertEqual(place.execution, 2)
        XCTAssertNil(place.observe(1, origin: .layout, in: more, resolve: resolve))
        XCTAssertNil(place.observe(2, origin: .programmatic, in: more, resolve: resolve))
        XCTAssertEqual(place.destination, .row(3))
        XCTAssertEqual(place.observe(2, origin: .user, in: more, resolve: resolve)?.id, 2)
        XCTAssertEqual(place.step(by: 1, in: more, resolve: resolve)?.id, 3)
        XCTAssertEqual(place.destination, .row(3))

        var later = ReadingLocation(anchor: 7, in: page, followLatest: true)
        XCTAssertNil(later.destination)
        XCTAssertNil(later.observe(1, origin: .layout, in: page, resolve: resolve))
        XCTAssertEqual(later.contentChanged(in: more), .row(2))
        XCTAssertNil(later.contentChanged(in: more))
        XCTAssertEqual(later.reading, 2)
    }

    func testRepeatedLinkAndOnlyIssueReopenManuallyCollapsedCheck() throws {
        let feed = Feed([.init(1, .owner, "Check the deck", evidence: .turn(.completed)),
                         .init(2, .tool, "Deck", evidence: .reserved(.check, .pending)),
                         .init(3, .tool, "Café", evidence: .result(call: 2, tool: .check, outcome: .testsFailed, detail: "1 failed")),
                         .init(4, .answer, "One loose board.")])
        let row = try XCTUnwrap(feed.row(at: 2))
        var place = ReadingLocation(anchor: 4, in: feed)
        var disclosure = ReadingDisclosure()
        for click in 0..<4 {
            let previous = place.receiptVisit
            if click < 2 { place.showReceipt(for: 4, in: feed, resolve: resolve) }
            else { place.nextIssue(in: feed, resolve: resolve) }
            let visit = try XCTUnwrap(place.receiptVisit)
            XCTAssertEqual(visit.position, 2)
            XCTAssertNotEqual(visit, previous)
            XCTAssertTrue(disclosure.isOpen(row, visit: visit, terminal: false))
            disclosure.set(false, for: row, visit: visit, resolve: resolve)
            XCTAssertFalse(disclosure.isOpen(row, visit: visit, terminal: false))
        }
        let stale = place.receiptVisit
        func replaced(_ entry: Feed.Entry) -> String? { entry.id == 3 ? "Cafe\u{301}" : entry.source }
        place.showReceipt(for: 4, in: feed, resolve: replaced)
        place.nextIssue(in: feed, resolve: replaced)
        place.inspect(2, in: feed, resolve: replaced)
        disclosure.set(true, for: row, visit: stale, resolve: replaced)
        XCTAssertEqual(place.receiptVisit, stale, "Check both halves byte for byte")
        XCTAssertFalse(disclosure.isOpen(row, visit: stale, terminal: false))
        XCTAssertNil(place.inspection)
        place.inspect(3, in: feed, resolve: resolve)
        place.changeMode(.terminal)
        XCTAssertEqual(place.destination, .row(2))
        place.changeMode(.chat)
        XCTAssertEqual(place.destination, .row(4))
    }

    func testTailInvalidationPauseStepResumeAndWithdrawal() {
        let feed = Feed([.init(1, .owner, "Sketch a kite", evidence: .turn(.running))])
        let more = Feed(feed.entries + [.init(2, .answer, "A red diamond")])
        var place = ReadingLocation(anchor: nil, in: feed, followLatest: true)
        XCTAssertEqual(place.destination, .tail)
        XCTAssertEqual(place.contentChanged(in: feed), .tail, "Progress changed without any new event")
        XCTAssertEqual(place.contentChanged(in: more), .tail)
        XCTAssertNil(place.reading)
        place.pause(in: more)
        XCTAssertNil(place.contentChanged(in: more))
        XCTAssertNil(place.contentChanged(in: Feed(more.entries + [.init(3, .notice, "Another page")])))
        XCTAssertEqual(place.destination, .row(2))
        place.jumpToLatest()
        XCTAssertNil(place.reading)
        XCTAssertEqual(place.step(by: -1, in: more, resolve: resolve)?.id, 1)
        XCTAssertFalse(place.following)
        place.jumpToLatest()
        place.showReceipt(for: 2, in: more, resolve: resolve)
        place.inspect(1, in: more, resolve: resolve)
        XCTAssertNil(place.contentChanged(in: more), "Progress cannot interrupt inspection")
        place.resume()
        XCTAssertEqual(place.destination, .tail)
        place.inspect(1, in: more, resolve: resolve)
        XCTAssertNil(place.contentChanged(in: nil))
        XCTAssertNil(place.destination)
        XCTAssertNil(place.inspectionVisit)
        XCTAssertNil(place.receiptVisit)
        XCTAssertNil(place.execution)
        XCTAssertFalse(place.following)
    }

    func testRunnerExitIsNotACountOrConversationCompletion() throws {
        let detail = "Fictional chart suite · exit 0"
        let feed = Feed([.init(1, .owner, "Read the chart", evidence: .turn(.unresolved)),
                         .init(2, .tool, "Chart", evidence: .reserved(.check, .pending)),
                         .init(3, .tool, "All tests passed", evidence: .result(call: 2, tool: .check, outcome: .runnerSucceeded, detail: detail))])
        XCTAssertEqual(feed.attention.map(\.id), [1])
        let turn = try XCTUnwrap(feed.row(at: 1)?.status)
        XCTAssertTrue(turn.title.contains("Admitted"))
        XCTAssertTrue(turn.detail.contains("do not resend"))
        let row = try XCTUnwrap(feed.row(at: 3))
        XCTAssertEqual(row.status?.tone, .neutral)
        XCTAssertEqual(row.status?.detail, detail)
        XCTAssertTrue(try XCTUnwrap(row.status?.title).contains("counts unavailable"))
        XCTAssertFalse(ReadingDisclosure().isOpen(row, visit: nil, terminal: true))
        XCTAssertFalse(feed.rows.contains { $0.entry.role == .notice })
        let invalid = Feed([.init(2, .tool, "Map", evidence: .reserved(.write, .unresolved)),
                            .init(3, .tool, "Done", evidence: .result(call: 2, tool: .write, outcome: .runnerSucceeded, detail: detail))])
        XCTAssertNil(invalid.row(at: 2)?.result)
        XCTAssertEqual(invalid.attention.map(\.id), [2])
    }

    func testSilentStopAndLabPublicationAreIndependentOfActivity() throws {
        let example = try XCTUnwrap(Desk().sessions.first { $0.id == "receipts" }?.readingTranscript)
        let stop = Feed(example.entries.filter { (3...4).contains($0.id) })
        XCTAssertEqual(stop.rows.map(\.entry.role), [.owner, .notice])
        XCTAssertEqual(stop.execution.map(\.id), [3, 4])
        XCTAssertEqual(stop.attention.count, 0)
        XCTAssertNil(Feed([.init(8, .answer, "")]).row(at: 8)?.status)
        for role in [Feed.Role.answer, .tool] {
            let early = Feed.Entry(1, role, "Progress", provisional: true, lab: true)
            let final = Feed.Entry(1, role, "Progress", lab: true)
            XCTAssertEqual(early.eventLabel, "Provisional")
            XCTAssertEqual(final.eventLabel, "Final")
            XCTAssertNotEqual(Feed([final]).row(at: 1)?.status?.tone, .success)
            XCTAssertNil(Feed.Entry(1, role, "Ordinary sample").eventLabel)
        }
    }

    func testLabReconnectPublishesFinalLabelsWithoutInventingReceipts() throws {
        var lab = try Conversation(exercise: DevelopmentExercise())
        lab.draft = "Unsent lighthouse note"
        lab.simulate(.interrupt)
        XCTAssertEqual(lab.exercise?.offline, true)
        lab.simulate(.reconnect)
        for _ in 0..<5 { lab.simulate(.tick) }
        XCTAssertEqual(lab.exercise?.offline, false)
        let feed = try XCTUnwrap(lab.readingTranscript)
        let tool = try XCTUnwrap(lab.events.first { $0.kind == .tool })
        XCTAssertEqual(lab.outputStatus(tool), "Final")
        XCTAssertEqual(feed.row(at: tool.id)?.entry.eventLabel, "Final")
        XCTAssertEqual(feed.row(at: tool.id)?.status?.tone, .neutral)
        XCTAssertEqual(lab.draft, "Unsent lighthouse note")
    }

    func testWorkspaceExitRevokesReaderAndEditorWithoutResettingSessions() throws {
        var desk = Desk()
        desk.openWorkspace(preferred: .terminal)
        XCTAssertEqual(desk.sessions[0].mode, .terminal)
        desk.sessions[0].mode = .split
        desk.select(1)
        desk.sessions[1].draft = "Unsent sketch"
        desk.sessions[1].anchor = 3
        let old = desk.sessions[1]
        let feed = try XCTUnwrap(old.readingTranscript)
        let entry = try XCTUnwrap(feed.execution.first?.entry)
        desk.leaveWorkspace()
        desk.openWorkspace(preferred: .split)
        let live = desk.sessions[1]
        XCTAssertEqual(desk.selected, 1)
        XCTAssertEqual(live.mode, .chat)
        XCTAssertEqual(live.anchor, 3)
        XCTAssertNil(live.readingEvent(entry, from: old))
        XCTAssertNotNil(live.readingEvent(entry, from: live))
        XCTAssertFalse(live.acceptsEditor(old))
        desk.sessions[1].updateDraft("Stale", from: old)
        XCTAssertEqual(desk.sessions[1].draft, "Unsent sketch")
        var place = ReadingLocation(anchor: 3, in: feed)
        let stale: (Feed.Entry) -> String? = { live.readingEvent($0, from: old)?.source }
        place.inspect(entry.id, in: feed, resolve: stale)
        XCTAssertNil(place.inspection)
        XCTAssertNil(place.observe(entry.id, origin: .user, in: feed, resolve: stale))
        XCTAssertEqual(place.reading, 3)
        desk.select(0)
        XCTAssertEqual(desk.sessions[0].mode, .split)
        XCTAssertNotEqual(desk.sessions[0].readingIdentity, Desk().sessions[0].readingIdentity)
    }

    func testDividerPreservesThePreferenceAcrossTemporaryWidthLimits() {
        XCTAssertEqual(ReadingSplit.left(width: 1012, fraction: ReadingSplit.initial), 650, accuracy: 0.001)
        XCTAssertEqual(ReadingSplit.left(width: 1012, fraction: .nan), 650, accuracy: 0.001)
        XCTAssertEqual(ReadingSplit.left(width: 1012, fraction: -1), 406)
        XCTAssertEqual(ReadingSplit.left(width: 1012, fraction: 2), 752)
        let preferred = ReadingSplit.fraction(width: 1012, left: 720)
        XCTAssertEqual(ReadingSplit.left(width: 712, fraction: preferred), 452)
        XCTAssertEqual(ReadingSplit.left(width: 1012, fraction: preferred), 720, accuracy: 0.001)
        XCTAssertEqual(ReadingSplit.left(width: 0, fraction: preferred), 0)
        XCTAssertLessThan(ReadingSplit.left(width: 512, fraction: preferred), 500)
    }
}
