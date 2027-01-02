import Foundation
import XCTest
@testable import StewardCore

final class DeskTests: XCTestCase {
    func testThreeModesPreserveOneConversationAndIndependentDrafts() {
        var desk = Desk()
        let original = desk.sessions[0].events
        desk.sessions[0].anchor = 3
        desk.sessions[0].draft = "Two lines\n**unsent**"
        desk.sessions[0].route = .direct
        desk.sessions[0].raw.insert(4)
        desk.sessions[0].expanded.insert(2)
        for mode in Mode.allCases {
            desk.sessions[0].mode = mode
            desk.select(2)
            XCTAssertTrue(desk.sessions[desk.selected].draft.isEmpty)
            desk.select(0)
            let session = desk.sessions[desk.selected]
            XCTAssertEqual(session.events, original)
            XCTAssertEqual(session.mode, mode)
            XCTAssertEqual(session.anchor, 3)
            XCTAssertEqual(session.draft, "Two lines\n**unsent**")
            XCTAssertEqual(session.route, .direct)
            XCTAssertEqual(session.raw, [4])
            XCTAssertEqual(session.expanded, [2])
        }
    }

    func testScopedSearchResolvesResultAliasAndRejectsAnOldReader() throws {
        var desk = Desk()
        desk.sessions[0].anchor = 3
        desk.sessions[0].draft = "Unsent walk note"
        let receipts = try XCTUnwrap(desk.sessions.firstIndex { $0.id == "receipts" })
        desk.sessions[receipts].draft = "Unsent check note"
        var scan = Desk.Scan(query: "expected 0 stops", scope: ["receipts"])
        let match = try XCTUnwrap(scan.page(in: desk).first)
        XCTAssertEqual(match.position, 6)
        XCTAssertEqual(desk.resolve(match)?.result?.id, 7)
        XCTAssertTrue(desk.visit(match))
        XCTAssertEqual(desk.sessions[desk.selected].anchor, 6)
        desk.goBack()
        XCTAssertEqual(desk.selected, 0)
        XCTAssertEqual(desk.sessions[0].anchor, 3)
        XCTAssertEqual(desk.sessions[receipts].anchor, 6)
        XCTAssertEqual(desk.sessions[receipts].draft, "Unsent check note")
        XCTAssertEqual(desk.sessions[0].draft, "Unsent walk note")
        XCTAssertNil(desk.resolve(match))
        desk.togglePin(desk.sessions[0].id)
        XCTAssertEqual(desk.indices(on: .pinned), [0])
        XCTAssertTrue(desk.indices(on: .attention).contains { desk.sessions[$0].id == "receipts" })
    }

    func testFirstVisitRestoresTheVisibleBeginningAndWithdrawsEveryReference() throws {
        var desk = Desk()
        let lab = try XCTUnwrap(desk.sessions.firstIndex { $0.exercise != nil })
        let walk = desk.sessions[0]
        desk.select(lab)
        let reference = desk.sessions[0]
        let first = try XCTUnwrap(reference.readingTranscript?.displayed.first?.entry)
        XCTAssertNotNil(reference.readingEvent(first, from: reference))
        let start = try XCTUnwrap(desk.sessions[lab].readingTranscript?.displayed.first?.id)
        var scan = Desk.Scan(query: "Development rehearsal", scope: [desk.sessions[lab].id])
        let result = try XCTUnwrap(scan.page(in: desk).first)
        XCTAssertNotEqual(result.position, start)
        XCTAssertTrue(desk.visit(result))
        desk.goBack()
        XCTAssertEqual(desk.sessions[lab].anchor, start)
        desk.leaveWorkspace()
        desk.openWorkspace(preferred: .chat)
        XCTAssertNil(desk.sessions[0].readingEvent(first, from: reference))
        XCTAssertEqual(desk.sessions[0].draft, walk.draft)
    }

    func testBackCannotReopenReplacedOrWithdrawnLabHistory() throws {
        for withdraw in [false, true] {
            var desk = Desk()
            let lab = try XCTUnwrap(desk.sessions.firstIndex { $0.exercise != nil })
            desk.select(lab)
            desk.sessions[lab].draft = "Test the fictional sail"
            desk.sessions[lab].postDemo(at: "09:01")
            desk.sessions[lab].simulate(.tick)
            let tool = try XCTUnwrap(desk.sessions[lab].activity.last)
            desk.sessions[lab].anchor = tool.id
            var scan = Desk.Scan(query: "expected 0 stops", scope: ["receipts"])
            let result = try XCTUnwrap(scan.page(in: desk).first)
            XCTAssertTrue(desk.visit(result))
            XCTAssertTrue(desk.canReturn)
            desk.sessions[lab].simulate(withdraw ? .toggleHistory : .tick)
            XCTAssertFalse(desk.canReturn)
            desk.goBack()
            XCTAssertEqual(desk.sessions[desk.selected].id, "receipts")
            XCTAssertEqual(desk.sessions[desk.selected].anchor, 6)
        }
    }

    func testSearchBoundsWorkOnMissesAndDoesNotRepeatScopes() throws {
        var desk = Desk()
        let events = (1...200).map { Event($0, "09:00", .owner, $0 == 193 ? "Quarry" : "Cove") }
        desk.sessions = [Conversation("guide", .personal, "map", "Guide", events)]
        var scan = Desk.Scan(query: " Quarry ", scope: ["guide", "guide"])
        XCTAssertTrue(scan.page(in: desk).isEmpty)
        XCTAssertFalse(scan.finished)
        XCTAssertTrue(scan.page(in: desk).isEmpty)
        XCTAssertFalse(scan.finished)
        XCTAssertEqual(scan.page(in: desk).map(\.position), [193])
        XCTAssertTrue(scan.finished)
        var common = Desk.Scan(query: "Cove", scope: ["guide"])
        XCTAssertEqual(common.page(in: desk, limit: 200).count, 20)
        XCTAssertEqual(common.page(in: desk, limit: 1).first?.position, 21)
        desk.sessions[0].draft = "Cove"
        desk.sessions[0].postDemo(at: "09:10")
        XCTAssertTrue(common.page(in: desk).isEmpty)
        XCTAssertTrue(common.finished)
    }

    func testStaffSourcesArePublishedGroupBoundAndByteExact() throws {
        var desk = Desk()
        let chart = Conversation("playback", .project, "map", "Chart", [
            Event(1, "10:00", .owner, "Partial"), Event(2, "10:01", .owner, "Cafe\u{301} marker")
        ], interim: [1])
        let home = Conversation("brief", .personal, "book", "Guide", [Event(1, "09:00", .owner, "Walk by the bay")])
        desk.sessions = [home, chart]
        desk.openStaff()
        let stamp = try XCTUnwrap(desk.revision)
        for message in desk.staff.messages {
            XCTAssertTrue(desk.locate(message.link))
            let current = desk.sessions[desk.selected]
            let event = try XCTUnwrap(current.events.first { $0.id == message.link.position })
            XCTAssertEqual(current.group, message.link.project)
            XCTAssertEqual(event.kind, .owner)
            XCTAssertTrue(message.text.utf8.elementsEqual(event.source.utf8))
        }
        let origin = try XCTUnwrap(desk.staff.messages.first { $0.link.session == chart.id }?.link)
        XCTAssertEqual(origin.position, 2)
        XCTAssertFalse(desk.organize(at: stamp) { book in
            try book.plan("Wrong project", from: .init(home.group, chart.id, 2))
        })
        desk.sessions[1] = Conversation("playback", .project, "map", "Chart", [
            Event(1, "10:00", .owner, "Partial"), Event(2, "10:01", .owner, "Café marker")
        ])
        XCTAssertFalse(desk.locate(origin))
        XCTAssertFalse(desk.organize(at: stamp) { try $0.moveClock(to: 1) })
        XCTAssertEqual(desk.revision, stamp)
        XCTAssertEqual(desk.staff.today, 0)
    }

    func testLinkedTasksNeedTheRightReaderAndKeepOriginalOwnerBytes() throws {
        var desk = Desk()
        desk.openStaff()
        let index = try XCTUnwrap(desk.sessions.firstIndex { $0.id == "playback" })
        desk.select(index)
        let text = "Compare Cafe\u{301} markers"
        desk.sessions[index].draft = text
        desk.sessions[index].postDemo(at: "12:30")
        let link = try XCTUnwrap(desk.currentLink)
        let old = desk.sessions[index].readingIdentity
        desk.select(0); desk.select(index)
        XCTAssertFalse(desk.planLinked("Review", source: link, reader: old, at: desk.revision))
        let reader = desk.sessions[index].readingIdentity
        XCTAssertTrue(desk.planLinked("Review", source: link, reader: reader, at: desk.revision))
        let stored = try XCTUnwrap(desk.staff.messages.last)
        XCTAssertTrue(stored.text.utf8.elementsEqual(text.utf8))
        XCTAssertEqual(stored.link, link)
        XCTAssertTrue(desk.staff.missions.isEmpty, "Linking a task is not a delegation")
        let bad = StaffBook.Link(link.project, link.session, link.position + 1)
        XCTAssertFalse(desk.organize(at: desk.revision) { try $0.chat(text, at: bad) })
    }

    func testDeskOwnsFictionalDelegationThroughRecoveryAndBackToSource() throws {
        for accept in [false, true] {
            var desk = Desk()
            desk.sessions[0].anchor = 3
            desk.sessions[0].draft = "Walk notes"
            desk.openStaff()
            let source = try XCTUnwrap(desk.staff.messages.first { $0.link.session == "playback" })
            let task = try XCTUnwrap(desk.staff.goals.first { $0.link == source.link })
            XCTAssertFalse(desk.locate(.init("Personal", source.link.session, source.link.position)))
            XCTAssertTrue(desk.locate(source.link))
            let target = desk.selected
            XCTAssertEqual(desk.sessions[target].group, source.link.project)
            let event = try XCTUnwrap(desk.sessions[target].events.first { $0.id == source.link.position })
            XCTAssertEqual(event.kind, .owner)
            XCTAssertTrue(event.source.utf8.elementsEqual(source.text.utf8))
            XCTAssertEqual(desk.sessions[target].anchor, event.id)
            desk.sessions[target].draft = "Do not send this"
            desk.goBack()
            XCTAssertEqual(desk.selected, 0)
            XCTAssertEqual(desk.sessions[0].anchor, 3)
            XCTAssertTrue(desk.organize(at: desk.revision) { _ = try $0.delegateFixture(task.id) })
            let id = try XCTUnwrap(desk.staff.missions.first?.id)
            XCTAssertTrue(desk.organize(at: desk.revision) { try $0.advance(id); $0.compactContext() })
            let old = try XCTUnwrap(desk.revision)
            desk.disconnectStaff(at: old)
            XCTAssertTrue(desk.staff.messages.isEmpty)
            desk.sessions[0].draft = "A fictional chat during the review"
            desk.sessions[0].postDemo(at: "11:17")
            for _ in 0..<3 {
                let stamp = try XCTUnwrap(desk.detachedRevision)
                XCTAssertTrue(desk.advanceDetachedFixture(at: stamp))
                XCTAssertFalse(desk.advanceDetachedFixture(at: stamp))
            }
            XCTAssertTrue(desk.reconnectStaff())
            XCTAssertGreaterThan(desk.missedCount, 0)
            XCTAssertFalse(desk.reconnectStaff())
            XCTAssertFalse(desk.organize(at: old) { try $0.advance(id) })
            let review = try XCTUnwrap(desk.staff.inbox.first)
            XCTAssertTrue(desk.organize(at: desk.revision) { try $0.decide(review, accept: accept) })
            XCTAssertFalse(desk.organize(at: desk.revision) { try $0.decide(review, accept: !accept) })
            XCTAssertEqual(desk.organize(at: desk.revision) { _ = try $0.reserve(review.id) }, accept)
            if accept {
                let op = try XCTUnwrap(desk.staff.missions.first?.operation)
                XCTAssertTrue(desk.organize(at: desk.revision) { try $0.applyFixture(op) })
                let stamp = try XCTUnwrap(desk.revision)
                XCTAssertTrue(desk.restartFictionalStaff(at: stamp))
                XCTAssertEqual(desk.staff.missions.first?.receipt, desk.staff.applied[op])
                XCTAssertFalse(desk.organize(at: desk.revision) { try $0.applyFixture(op) })
            } else { XCTAssertTrue(desk.staff.applied.isEmpty) }
            let back = desk.sessions[0].anchor
            XCTAssertTrue(desk.locate(task.link))
            XCTAssertEqual(desk.sessions[target].draft, "Do not send this")
            desk.goBack()
            XCTAssertEqual(desk.sessions[desk.selected].anchor, back)
        }
    }

    func testPagedSearchDoesNotMixReadersOrProvisionalRevisions() throws {
        var desk = Desk()
        let i = try XCTUnwrap(desk.sessions.firstIndex { $0.exercise != nil })
        desk.select(i)
        desk.sessions[i].draft = "Fictional sail check"
        desk.sessions[i].postDemo(at: "09:01")
        desk.sessions[i].simulate(.tick)
        var scan = Desk.Scan(query: "Checking sample", scope: [desk.sessions[i].id, "receipts"])
        let hit = try XCTUnwrap(scan.page(in: desk, limit: 1).first)
        XCTAssertTrue(desk.resolve(hit)?.entry.provisional == true)
        desk.sessions[i].simulate(.tick)
        XCTAssertNil(desk.resolve(hit))
        XCTAssertFalse(desk.visit(hit))
        XCTAssertTrue(scan.page(in: desk).isEmpty)
        var changed = Desk.Scan(query: "Sample checks", scope: [desk.sessions[i].id])
        let next = try XCTUnwrap(changed.page(in: desk).first)
        desk.sessions[i].simulate(.toggleHistory)
        XCTAssertNil(desk.resolve(next))
        XCTAssertFalse(desk.visit(next))
    }

    func testStagingCannotSendOrReviveOldDraftAfterHandoff() {
        var session = Desk().sessions[0]
        let count = session.events.count
        session.draft = "Check the label"
        let old = session
        session.stage(.map, from: old)
        session.postDemo(at: "10:10")
        XCTAssertEqual(session.events.count, count)
        session.stage(nil, from: old)
        XCTAssertNotNil(session.enclosure)
        let staged = session
        session.stage(nil, from: staged)
        let handingOff = session
        session.postDemo(at: "10:11")
        session.updateDraft("Late", from: handingOff)
        XCTAssertTrue(session.draft.isEmpty)
        XCTAssertEqual(session.events.count, count + 3)
    }

    func testExecutionFeedIsASubsetOfTheSameOrderedEvents() {
        let desk = Desk()
        XCTAssertEqual(Set(desk.sessions.map(\.id)).count, desk.sessions.count)
        for var session in desk.sessions {
            let ids = session.events.map(\.id)
            XCTAssertEqual(ids, Array(1...ids.count))
            XCTAssertFalse(session.activity.isEmpty)
            XCTAssertEqual(session.activity, session.events.filter { $0.kind == .tool })
            for tool in session.activity {
                session.reveal(tool)
                XCTAssertEqual(session.anchor, tool.id)
                XCTAssertTrue(session.expanded.contains(tool.id))
            }
            session.move(by: -100)
            XCTAssertEqual(session.anchor, ids.first)
            session.move(by: 100)
            XCTAssertEqual(session.anchor, ids.last)
        }
    }

    func testLiteralMarkdownNoCommandOrSilentDraftReplacement() {
        var session = Desk().sessions[0]
        let before = session.events
        let text = "/demo\n# A lighthouse\n\n```swift\nlet wave = 3\n```\n"
        XCTAssertTrue(session.startDraft(text))
        XCTAssertFalse(session.startDraft("replacement"))
        session.preview = true
        session.postDemo(at: "16:10")
        session.postDemo(at: "16:11")
        XCTAssertEqual(session.events.count, before.count + 3)
        XCTAssertEqual(Array(session.events.prefix(before.count)), before)
        XCTAssertEqual(session.events[before.count].source, text)
        XCTAssertEqual(session.events[before.count].kind, .owner)
        XCTAssertTrue(session.draft.isEmpty)
        XCTAssertFalse(session.preview)
        session.draft = " \n "
        session.postDemo(at: "16:12")
        XCTAssertEqual(session.events.count, before.count + 3)
        XCTAssertEqual(Desk().sessions[0].events, before, "A fresh desk has no runtime store")
    }

    func testProjectRowsNeverAcquirePersonalAttribution() {
        for var session in Desk().sessions {
            session.draft = "A fictional note"
            session.postDemo(at: "12:03")
            for mode in Mode.allCases {
                session.mode = mode
                for row in session.events where row.kind == .answer {
                    XCTAssertEqual(session.label(for: row), session.origin == .personal ? "Steward" : "Pi · sample")
                }
            }
        }
    }

    func testReaderKeepsOneProjectionThroughEditingAndRepinsWithoutParsing() throws {
        var session = Desk().sessions[0]
        let initial = try XCTUnwrap(session.readingTranscript)
        XCTAssertTrue(initial.displayed.allSatisfy { $0.entry.blocks == nil })
        for mode in Mode.allCases {
            session.mode = mode
            for character in "**Amber light**" {
                let editor = session
                session.updateDraft(editor.draft + String(character), from: editor)
                session.move(by: 1)
                XCTAssertEqual(session.readingTranscript?.revision, initial.revision)
            }
        }
        session.postDemo(at: "10:00")
        let changed = try XCTUnwrap(session.readingTranscript)
        XCTAssertNotEqual(changed.revision, initial.revision)
        XCTAssertEqual(changed.contentIdentity, initial.contentIdentity)
        XCTAssertEqual(changed.eventCount, initial.eventCount + 3)
        XCTAssertEqual(initial.eventCount, 5)
    }

    func testSearchIncludesActivityButNotUnsentDrafts() {
        var session = Desk().sessions[2]
        session.draft = "moonbeam"
        XCTAssertFalse(session.matches("moonbeam"))
        XCTAssertTrue(session.matches("PLAYBACK"))
        XCTAssertTrue(session.matches("late tick"))
        XCTAssertTrue(session.matches(""))
    }

    func testReadingStudy() throws {
        #if READING_BENCHMARK
        let repetitions = 8 // first run warms the process
        #else
        let repetitions = 1
        #endif
        for total in ReadingWorkload.sizes {
            for trial in 0..<repetitions {
                for rebuild in [false, true] {
                    var run = ReadingWorkload.Run(rebuild: rebuild)
                    run.advance(to: total)
                    let load = run.projectionTime
                    let baseline = try XCTUnwrap(run.feed)
                    var cursor = ReadingLocation(anchor: total, in: baseline)
                    XCTAssertEqual(baseline.displayed.first?.id, 1)
                    XCTAssertEqual(baseline.chapters.count, total / 10)
                    XCTAssertTrue(baseline.issues.contains { $0.status?.tone == .failure })
                    XCTAssertTrue(baseline.issues.contains { $0.result == nil })
                    XCTAssertTrue(baseline.displayed.contains { $0.entry.provisional })
                    let long = try XCTUnwrap(baseline.row(at: 10))
                    let renderer = ReadingBlockCache()
                    let clock = ContinuousClock()
                    let begin = clock.now
                    let parsed = renderer.blocks(for: long.entry, generation: [baseline.contentIdentity])
                    let markdown = begin.duration(to: clock.now)
                    XCTAssertTrue(parsed.contains { if case .code = $0 { return true }; return false })
                    run.advance(to: total + 1)
                    let append = run.projectionTime - load
                    XCTAssertEqual(run.count, total + 1)
                    XCTAssertNil(cursor.contentChanged(in: run.feed))
                    XCTAssertEqual(cursor.reading, total)
                    XCTAssertEqual(baseline.eventCount, total)
                    run.withdraw()
                    XCTAssertNil(cursor.contentChanged(in: run.feed))
                    XCTAssertNil(cursor.target)
                    let resumeAt = total - total / 10 + 2
                    run.advance(to: resumeAt)
                    let reconnect = run.projectionTime
                    cursor = ReadingLocation(anchor: total, in: try XCTUnwrap(run.feed))
                    XCTAssertNil(cursor.target)
                    while run.count < total {
                        let end = min(total, run.count + 97)
                        run.advance(to: end)
                        guard run.count == end else { return XCTFail("Lost catch-up page") }
                        _ = cursor.contentChanged(in: run.feed)
                    }
                    let caughtUp = try XCTUnwrap(run.feed)
                    XCTAssertEqual(cursor.target, total)
                    XCTAssertEqual(caughtUp.entries, baseline.entries)
                    XCTAssertEqual(caughtUp.activities.map(\.id), baseline.activities.map(\.id))
                    XCTAssertEqual(caughtUp.issues.map(\.id), baseline.issues.map(\.id))
                    XCTAssertEqual(caughtUp.displayed.map(\.status), baseline.displayed.map(\.status))
                    XCTAssertEqual(caughtUp.chapters.map(\.records), baseline.chapters.map(\.records))
                    XCTAssertEqual(caughtUp.displayed.map { caughtUp.receipt(for: $0.id)?.id },
                                   baseline.displayed.map { baseline.receipt(for: $0.id)?.id })
                    #if READING_BENCHMARK
                    print("study n=\(total) trial=\(trial) rebuild=\(rebuild) load=\(load) markdown=\(markdown) append=\(append) reconnect=\(reconnect) pages=\(run.projectionTime - reconnect)")
                    #else
                    _ = (trial, markdown, append, reconnect)
                    #endif
                }
            }
        }
    }

    func testMarkdownBlocksAndIncompleteFences() {
        XCTAssertEqual(Block.parse("# View\n- Walk\n1. Light\n| A | B |\n| --- | --- |\n| one | two |\n| lone |"),
                       [.heading(1, "View"), .item("•", "Walk"), .item("1.", "Light"),
                        .table([["A", "B"], ["one", "two"]]), .paragraph("| lone |")])
        XCTAssertEqual(Block.parse("```swift\r\n  let x = 1\r\n\r\n# literal"), [.code("swift", "  let x = 1\n\n# literal")])
        XCTAssertEqual(Block.parse("```"), [.code("", "")])
    }

    func testBlockReuseIsLocalBoundedAndByteSensitive() {
        let renderer = ReadingBlockCache()
        let epoch = [UUID()]
        func show(_ id: Int, _ text: String) -> String? {
            let blocks = renderer.blocks(for: .init(id, .answer, text), generation: epoch)
            if case let .paragraph(line)? = blocks.first { return line }
            return nil
        }
        let accent = "e\u{301}"
        XCTAssertEqual(show(8, "é")?.utf8.count, 2)
        XCTAssertEqual(show(8, accent)?.utf8.count, 3)
        XCTAssertEqual(show(8, accent)?.utf8.count, 3)
        XCTAssertEqual(renderer.parses, 2)
        for n in 10...100 { _ = show(n, "light") }
        XCTAssertEqual(renderer.count, ReadingBlockCache.capacity)
        for n in 101...120 { _ = show(n, String(repeating: "A", count: 60_000)) }
        XCTAssertLessThan(renderer.count, ReadingBlockCache.capacity)
        XCTAssertLessThanOrEqual(renderer.cost, ReadingBlockCache.budget)
        renderer.synchronize([UUID()])
        XCTAssertEqual(renderer.cost, 0)
        XCTAssertEqual(show(100, String(repeating: "B", count: 66_000))?.utf8.count, 66_000)
        XCTAssertEqual(renderer.count, 0)
        _ = show(101, "new reader")
        renderer.reset()
        XCTAssertEqual(renderer.count, 0)
    }

    func testHighlightPreservesSourceEvenWithEscapesAndUnicode() {
        let source = "let name: String = \"⛵\\\"\" // walk\nreturn 1.5"
        let tokens = Token.highlight(source, language: "swift")
        XCTAssertEqual(tokens.map(\.text).joined(), source)
        XCTAssertEqual(tokens.filter { $0.style == .keyword }.map(\.text), ["let", "return"])
        XCTAssertEqual(tokens.first { $0.style == .comment }?.text, "// walk")
        XCTAssertEqual(Token.highlight(source, language: "unknown").count, 1)
    }
}
