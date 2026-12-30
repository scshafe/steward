// All people, places, activities and results are invented. Tool rows are text, not instructions.
extension Conversation {
    static let examples = [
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
        ])
    ]
}
