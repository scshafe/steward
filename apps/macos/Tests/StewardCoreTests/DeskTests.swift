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

    func testSearchIncludesActivityButNotUnsentDrafts() {
        var session = Desk().sessions[2]
        session.draft = "moonbeam"
        XCTAssertFalse(session.matches("moonbeam"))
        XCTAssertTrue(session.matches("PLAYBACK"))
        XCTAssertTrue(session.matches("late tick"))
        XCTAssertTrue(session.matches(""))
    }

    func testMarkdownBlocksAndIncompleteFences() {
        XCTAssertEqual(Block.parse("# View\n- Walk\n1. Light\n| A | B |\n| --- | --- |\n| one | two |\n| lone |"),
                       [.heading(1, "View"), .item("•", "Walk"), .item("1.", "Light"),
                        .table([["A", "B"], ["one", "two"]]), .paragraph("| lone |")])
        XCTAssertEqual(Block.parse("```swift\r\n  let x = 1\r\n\r\n# literal"), [.code("swift", "  let x = 1\n\n# literal")])
        XCTAssertEqual(Block.parse("```"), [.code("", "")])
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
