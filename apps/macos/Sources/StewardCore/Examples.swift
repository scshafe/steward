// All people, places, activities and results are invented. Tool rows are text, not instructions.
extension Conversation {
    // Never share initial reader or editor generations between workspaces.
    static var examples: [Conversation] { [
        Conversation("walk", .personal, "map", "Harbor walk", [
            Event(1, "16:08", .owner, "I have an hour before dusk. Can I get to North Light on foot without rushing?"),
            Event(2, "16:08", .tool, "Quay → Lookout     1.4 km\nLookout → Light    1.8 km\nDirect crossing    2.1 km", title: "Compared two paths"),
            Event(3, "16:09", .tool, "Time available    60 min\nScenic route      46 min\nTime at the light 14 min", title: "Checked the light window"),
            Event(4, "16:09", .answer, """
            # Take the long way to the light
            The **lookout path** takes 46 minutes. You’ll have **14 minutes** at the lighthouse before dusk. Take the crossing instead if you want longer by the water.
            """, map: true),
            Event(5, "16:09", .proposal, "Would you like a quieter way back after dusk?", title: "Plan the return")
        ]),
        Conversation("brief", .personal, "sun.max", "Morning brief", [
            Event(1, "08:12", .owner, "Help me keep the morning free for writing."),
            Event(2, "08:12", .tool, "Two fictional commitments · no calendar access", title: "Read the sample schedule"),
            Event(3, "08:12", .answer, """
            # One clear stretch
            Leave **09:00–10:30** for the field guide. There’s a smaller gap before lunch for the illustrations.

            | Time | Plan | Length |
            | --- | --- | --- |
            | 09:00 | Draft opening | 90 min |
            | 10:30 | Walk | 15 min |
            | 11:20 | Sketch review | 25 min |

            ## Keep within reach
            - The **blue notebook** for new ideas.
            - Yesterday’s sketches for the harbor chapter.
            """),
            Event(4, "08:13", .proposal, "Should the sketch review move to tomorrow? Nothing has been rescheduled.", title: "Protect the writing block")
        ]),
        Conversation("playback", .project, "chevron.left.forwardslash.chevron.right", "Route playback", [
            Event(1, "11:24", .owner, "Why does the marker jump at the end of a walk?"),
            Event(2, "11:24", .tool, "Trace  0.98 → 1.02 → 1.05\nRange  0.00 … 1.00", title: "Read Playback.swift"),
            Event(3, "11:24", .tool, "$ swift test --filter Playback\nFAIL  final frame · 1.05 ≠ 1.00\nPASS  first frame · 0.00", title: "Reproduced the jump"),
            Event(4, "11:25", .answer, """
            # Stop at the last frame
            The final tick can push `progress` past **1.0**. Clamp the displayed value, not the underlying clock.

            ```swift
            func position(_ progress: Double) -> Double {
                // Keep the marker on the path.
                return min(1, max(0, progress))
            }
            ```

            1. Check the start and end of the path.
            2. Check a frame just past the finish.
            """),
            Event(5, "11:25", .tool, "$ swift test --filter Playback\nPASS  first frame\nPASS  final frame\nPASS  late tick\n3 passed · 0 failed", title: "Compared candidate output"),
            Event(6, "11:26", .proposal, "Review the boundary cases before changing the playback view. No files were changed.", title: "Ask for a second look")
        ]),
        Conversation("contrast", .project, "circle.lefthalf.filled", "Marker contrast", [
            Event(1, "11:42", .owner, "Which pin is easier to see in the dark?"),
            Event(2, "11:42", .tool, "Ink on fog     8.1 : 1\nMint on navy   9.4 : 1", title: "Compared sample colors"),
            Event(3, "11:43", .answer, "# Mint on navy\nUse a **ring** for the selected stop so that the difference doesn’t depend on color alone."),
            Event(4, "11:43", .proposal, "Compare the selected pin with a hollow outline in both themes.", title: "Try a second shape")
        ]),
        Conversation("receipts", .project, "text.badge.checkmark", "Receipt rehearsal", [
            Event(1, "14:00", .owner, "Review the old marker trace."),
            Event(2, "14:00", .tool, "Tests passed. No original receipt was kept.", title: "Imported output"),
            Event(3, "14:03", .owner, "Pause the review for a moment."),
            Event(4, "14:03", .answer, ""),
            Event(5, "14:06", .owner, "Explain how the route handles an empty day."),
            Event(6, "14:06", .tool, "Check requested · route examples"),
            Event(7, "14:06", .tool, "Empty route · expected 0 stops, received 1"),
            Event(8, "14:07", .tool, "Write requested · sample itinerary"),
            Event(9, "14:07", .tool, "Outside the rehearsal boundary"),
            Event(10, "14:08", .tool, "Check requested · formatter examples"),
            Event(11, "14:08", .tool, "Formatter · short day and empty day"),
            Event(12, "14:09", .answer, """
            # Leave an empty day empty
            The **route** inserts a fallback stop. The **formatter** just describes the stops it receives. Those are two different checks.

            ```swift
            let stops: [String] = []
            let caption = stops.isEmpty ? "Free day" : stops.joined(separator: " → ")
            ```

            ## Reading the trace
            Follow the route check to see the unexpected stop. The formatter check covers the caption only. Neither changes the itinerary.
            """),
            Event(13, "14:11", .owner, "Check the alternate route from the other writer."),
            Event(14, "14:11", .tool, "Edit reserved · waiting for an outcome")
        ], facts: [
            1: .turn(.interrupted), 3: .turn(.completed), 4: .turn(.emptyStop), 5: .turn(.completed),
            6: .reserved(.check, .pending),
            7: .result(call: 6, tool: .check, outcome: .testsFailed, detail: "2 tests · 1 passed · 1 failed · route subset"),
            8: .reserved(.write, .pending),
            9: .result(call: 8, tool: .write, outcome: .refused, detail: "Write declined · no change"),
            10: .reserved(.check, .pending),
            11: .result(call: 10, tool: .check, outcome: .testsPassed, detail: "2 tests · 2 passed · formatter subset"),
            13: .turn(.admitted), 14: .reserved(.edit, .unresolved)
        ], anchor: 12),
        Conversation("recovery", .project, "lifepreserver", "Buoy label recovery", [
            Event(1, "15:10", .owner, "Shorten the buoy label on the practice chart."),
            Event(2, "15:10", .tool, "Finished · edit verified", title: "Imported log"),
            Event(3, "15:11", .answer, "I’m checking the buoy label against the legend."),
            Event(4, "15:11", .tool, "Edit reserved · buoy label"),
            Event(5, "15:18", .owner, "Leave the buoy alone. Can you shorten the pier label?"),
            Event(6, "15:18", .tool, "Edit reserved · pier label"),
            Event(7, "15:18", .tool, "Conflict · another writer revised the pier label"),
            Event(8, "15:19", .answer, "The **pier** label changed before the edit. I made no change to it. The earlier buoy edit still has no result.")
        ], facts: [
            1: .turn(.interrupted), 4: .reserved(.edit, .unresolved),
            5: .turn(.completed), 6: .reserved(.edit, .pending),
            7: .result(call: 6, tool: .edit, outcome: .unchanged, detail: "Conflict · source revision changed")
        ], anchor: 8, interim: [3])
    ] }
}

/// Indexed, entirely fictional input for the portable and native studies.
/// A range can start between a reservation and its result: generating a
/// catch-up page never requires rebuilding the skipped prefix.
public enum ReadingWorkload {
    public static let sizes = [100, 1_000, 5_000, 10_000]

    /// Timed control and incremental paths use the same generated pages. Input
    /// generation is outside the projection timer. No journal or prior feed is
    /// held by this driver after withdrawal.
    public struct Run {
        public let rebuild: Bool
        public private(set) var feed: ReadingTranscript?
        public private(set) var projectionTime = Duration.zero
        public var count: Int { feed?.eventCount ?? 0 }
        public init(rebuild: Bool) { self.rebuild = rebuild }

        public mutating func withdraw() {
            feed = nil
            projectionTime = .zero
        }

        public mutating func advance(to end: Int) {
            guard end > count else { return }
            let page = ReadingWorkload.entries(count..<end)
            let clock = ContinuousClock()
            let start = clock.now
            if let previous = feed {
                feed = rebuild ? ReadingTranscript(previous.entries + page) : previous.updating(page)
            } else {
                feed = ReadingTranscript(page)
            }
            projectionTime += start.duration(to: clock.now)
        }
    }

    public static func progress(_ tick: Int) -> String {
        "Provisional buoy sweep · \(tick) of 60\n" + String(repeating: "◇ ", count: tick % 31)
    }

    public static func entries(_ offsets: Range<Int>) -> [ReadingTranscript.Entry] {
        offsets.map { offset -> ReadingTranscript.Entry in
            let id = offset + 1, turn = offset / 10
            let failed = turn % 4 == 1, interrupted = turn % 5 == 2
            switch offset % 10 {
            case 0:
                return .init(id, .owner, "Review the fictional channel map for sector \(turn).",
                             evidence: .turn(interrupted ? .interrupted : .completed))
            case 1:
                return .init(id, .tool, "Check sector \(turn)", evidence: .reserved(.check, .pending))
            case 2:
                return .init(id, .tool, "Sample chart check \(turn)", evidence: .result(call: id - 1, tool: .check,
                    outcome: failed ? .testsFailed : .testsPassed, detail: failed ? "4 checks · 1 failed" : "4 checks · 4 passed"))
            case 3:
                return .init(id, .answer, "The **east marker** has a different label in sector \(turn).")
            case 4:
                return .init(id, .tool, "Read the fictional legend", evidence: .reserved(.read, .pending))
            case 5:
                return .init(id, .tool, "Blue · entrance\nAmber · shoal", evidence: .result(call: id - 1, tool: .read,
                    outcome: .recorded, detail: "Two marker colors"))
            case 6:
                return .init(id, .tool, "Label change for sector \(turn)",
                             evidence: .reserved(.edit, interrupted ? .unresolved : .pending))
            case 7:
                if interrupted { return .init(id, .answer, "Checking the label…", provisional: true) }
                return .init(id, .tool, "Chart unchanged", evidence: .result(call: id - 1, tool: .edit,
                    outcome: turn % 7 == 3 ? .refused : .unchanged, detail: "No change"))
            case 8:
                return turn % 3 == 0 ? .init(id, .notice, "Context compacted · earlier chart history retained")
                    : .init(id, .tool, "Imported survey log · no receipt")
            default:
                if interrupted { return .init(id, .notice, "Disconnected during the survey · no confirmed result") }
                if turn % 4 != 0 { return .init(id, .answer, "Sector \(turn): keep the two labels distinct.") }
                let lines = (1...18).map { "- Marker **\($0)**: compare the `west` buoy with the blue entrance in sector \(turn)." }
                let code = (1...16).map { "let marker\($0) = \(turn + $0) // fictional chart" }
                return .init(id, .answer, "# Sector \(turn)\n## Legend\n" + lines.joined(separator: "\n")
                    + "\n```swift\n" + code.joined(separator: "\n") + "\n```\n1. Keep both markers.\n2. Review at dusk.")
            }
        }
    }
}
