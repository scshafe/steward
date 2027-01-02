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
