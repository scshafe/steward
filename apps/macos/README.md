# Steward for Mac · M1

**Native SwiftUI + AppKit prototype. Fictional, in memory, no connection.**
Read the [design proposal](DESIGN.md) and [session ownership plan](../../docs/mac-sessions.md).
This is not a client for the terminal pilot, an SSH window or a live Pi session.
The separate [M2 continuity exercise](REHEARSAL.md) runs under `swift test`,
not inside the visible preview.

[![Illustrated studies of Chat, Split and Terminal; not screenshots](study.svg)](study.svg)

These are **drawn studies**, not evidence of a successful Mac build. Actual
window chrome, fonts, wrapping, focus and layout need a Mac review.

## Local preview on a Mac

Use a reviewed checkout, **macOS 14 or later** and an existing Swift 5.9+
toolchain with the macOS 14+ SDK (Xcode 15+ recommended, compatible with the
installed OS). Coordinate build access and any tooling installation first.
Existing Command Line Tools may be sufficient for the app if they include the
SDK; XCTest may require full Xcode. No paid account, dependency downloads,
model, Node, Pi profile, server, special entitlements or administrator access
are part of this build. Don't install anything or change signing, developer or
security settings on behalf of this project.

After coordination, from the checkout root on the Mac:

```sh
cd apps/macos
swift --version
xcrun --sdk macosx --show-sdk-version
swift test
./preview
```

`./preview` builds the native executable with SwiftPM, creates
`.build/Steward.app`, applies and checks an **ad-hoc local signature** (no
signing identity) and opens it through LaunchServices. It never copies to
Applications or registers a login item. `./preview --build-only` omits launch.
Alternatively open `Package.swift` in Xcode, select **Steward → My Mac** and
Run to debug. Prefer the bundle for testing independence from a terminal or
debugger. Quit the previous preview before rebuilding. No notarized download
or deployment is provided. If blocked, record the diagnostic without private
paths and stop; do not bypass system protections.

### First native feedback

Use the exact approved revision; `4c46bb8` is the original M1 review point.
Do not silently substitute a later branch. Capture the revision, build stage,
exit status and first actionable error with repository-relative file and line.
Distinguish a Swift test failure, SwiftUI type-check failure, signing failure,
launch failure and visual defect. Share only sanitized diagnostics; do not
include full paths, machine inventory, shell history or credentials. If approved,
start with `./preview --build-only` and have the owner open the resulting
`.build/Steward.app` in the graphical session. A successful remote shell exit
does not verify a visible, responsive window. No transfer or launch is implied
by this checklist.

## Two-minute review

1. In **Harbor walk**, switch between Scenic and Direct. Expand the tool rows.
   Type an invented draft, preview it, then switch modes and sessions. Does it
   feel like the same conversation? **Morning brief** has a table and a suggestion.
2. In **Route playback**, inspect Markdown, copy the Swift snippet, and edit a
   copy as a new draft. A nonempty draft prevents replacement. Resize Split,
   select an execution row to reveal its source, then try Terminal. Change
   reading width, font and terminal theme with **Aa**. Terminal is not a shell.
3. **Send demo** adds literal text, a simulated activity and a canned reply. No
   code runs from input. The renderer is a subset: headings, simple lists,
   pipe tables, inline Markdown and fenced code with basic Swift highlighting.
   No external link opening. The clipboard changes only on explicit copy.
4. Close the launching terminal after `./preview` returns. The app should stay
   usable. Test system light/dark, sidebar collapse, VoiceOver, narrow widths,
   keyboard focus and large type. Report layout or compiler issues and which
   presentation should open by default. Use only fictional material.

| Shortcut | Action |
| --- | --- |
| ⌘1 / ⌘2 / ⌘3 | Chat / Terminal / Split |
| ⌘F / ⌘L | Find a session by title or content / focus draft |
| ⌘[ / ⌘] | Previous / next session |
| ⌥⌘↑ / ⌥⌘↓ / ⌘J | Previous event / next event / latest |
| Return / ⌘Return | New line / Send demo |

**Quitting or closing the sole window loses this demo's messages and drafts.**
No persistence, streaming, subscription, reconnect, cache, remote execution or
multiple writers are enabled in the M1 window. Reconnection work starts in the
portable model without changing how the visual prototype handles your input.

## Verification boundary

`StewardCore` contains only portable Swift and Foundation. `swift test` on the
existing Ubuntu runner builds that target and exercises the projection, drafts,
search and Markdown. `swiftc -frontend -parse Sources/Steward/*.swift` checks
syntax **only** there. The executable target is included by SwiftPM on macOS.
A Mac is required to type-check SwiftUI/AppKit, verify bundling and keyboard
behavior, inspect rendering and measure performance. No hosted Mac or private
build machine is configured.
