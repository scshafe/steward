# Steward for Mac · development rehearsal

**Native SwiftUI + AppKit. The supplied preview is fictional and in memory.**
It opens in the single-conversation window. Send an invented message with
**Send** or ⌘Return, type a second draft, then click **Disconnect**.
The window should reconnect read-only, recover one sample answer and retain
the draft. Switch with ⌘1/2/3. **Development lab** opens the fictional
workspace; **Back to development** returns to the same reader. Neither
preview uses SSH, Keychain or Pi. See the [workspace exercises and update
checklist](../../docs/workspace-acceptance.md) for search, read-only windows,
delegation and the separate process recovery drill.
The [connected build contract](../../docs/desktop-wire.md) is separate.
Read the [design proposal](DESIGN.md) and [session ownership plan](../../docs/mac-sessions.md).
This is not a client for the terminal pilot, an SSH window or a live Pi session.
The **Development lab** exercises the [M2 continuity model](REHEARSAL.md)
in the existing window. [Self-hosting plan and gates](../../docs/development-session.md).

[![Illustrated studies of Chat, Split and Terminal; not screenshots](study.svg)](study.svg)

These are **drawn studies**, not screenshots. The owner reviewed a temporary
native preview at `c2cbf44` ([evidence](../../docs/readiness.md#mac-review-boundary)).
That result does not cover subsequent builds, typography, focus or accessibility.

## Read one conversation three ways

The window starts in **Chat** and remembers the last view you choose. Use
**⌘1** for Chat, **⌘2** for Terminal and **⌘3** for Split. **⌘L** focuses
the draft. Try switching views halfway through typing a second message.
The offline preview and Development lab keep their choices separate from
the connected window.

- **Chat** renders replies as Markdown and lightly shades your messages.
  Use the source button to see the original text. **Edit as new draft**
  copies a message into an empty composer. It doesn't change the original
  or send the copy.
- **Terminal** shows the same events in order, with literal text and event
  numbers. It's a transcript. Typing a shell command in the composer would
  send it as a message.
- **Split** keeps the conversation on the left and execution on the right.
  Drag the divider or focus it and use the arrow keys. Double-click to
  restore 65/35. Scroll the execution pane without moving your bookmark.
  The right pane groups entries by turn. A check and its verified result
  share an entry; historical rows without receipts stay separate. The
  count in each heading is the number of entries, not actions taken.
  Press **⇧⌘E** for the next issue or follow a receipt link to reveal its
  details. Use the reverse link to inspect that event in context.
  **Back to reading** or **Esc** returns to your place.

Use **⌥⌘↑** and **⌥⌘↓** to step through events. Pause scrolling to read an
earlier message while work arrives. **⌘J** returns to the latest activity
and resumes following. Provisional progress can change or disappear; it
doesn't get its own event number or bookmark.

**What did the check establish?** Admission means a message was accepted.
Conversation completion doesn't tell you whether a check passed. Expand the
check's own receipt to see its scope and result. A successful runner exit
without test counts is shown separately from passing tests. An unresolved
operation needs inspection before any new action. Older activity with no
receipt remains unverified, even if the text says “passed.”

**Verifying admission** means the receipt arrived before the page containing
your message. The client retains both the submitted text and your next draft.
Let this reader finish checking the history before rolling back: an older
reader will refuse the temporary version 6 bookmark. Reconnect only reads;
it never sends the message again.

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
To stage an update, use `./preview --stage FULL_REVISION` with the independently
verified, 40-character lowercase Git ID in a fresh disposable checkout. This
creates `.build/previews/FULL_REVISION/Steward.app` without launching. All
modes refuse to overwrite an existing bundle; a label is not source verification.
Alternatively open `Package.swift` in Xcode, select **Steward → My Mac** and
Run to debug. Prefer the bundle for testing independence from a terminal or
debugger. Quit the previous preview before rebuilding. No notarized download
or deployment is provided. If blocked, record the diagnostic without private
paths and stop; do not bypass system protections.

### Revision-specific native feedback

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

## First test: one development conversation

1. In the **Development lab** sidebar session choose **Simulate → Drop next
   acknowledgement**. Enter `Check the fictional kite test` and press ⌘Return.
2. During the eight-second outage type a second, different draft. The visible
   receipt should be uncertain. Switch modes, then select **Simulate → Reload
   reader from memory**. Do not submit the second draft.
3. On automatic catch-up expect one owner message, one new tool result, one
   final answer, a completed sample receipt, one run and the second draft
   still editable. Try **Withhold history** and verify no prior rows appear in
   search or the execution pane. Restore access, then explicitly send B to see
   streaming. Try leaving the session and returning while work is running.
4. **Newer revisions only, after separate approval:** while uncertain,
   confirmed count must not rise. Check Provisional → Final in Terminal and
   the Split execution pane. With an empty composer, try **Reject next
   admission** plus **Drop next acknowledgement**. Enter B after handing off A.
   On reconnection expect a rejection, no run and B intact. Clear B yourself
   before explicitly restoring A as a new draft. Restore must not submit it.
5. Exercise delayed Edit and Copy actions (including a code block) on the
   **current** window after reader replacement and withdrawal followed by
   restoration, even when the row looks identical. Expect no draft or pasteboard
   changes. Fresh actions should work. Check continuous typing through ticks,
   preview, scrolling and switching sessions. Report cases where native menus
   prevent reproducing the timing.

This is not real connectivity. The demo clock lives in the window, not on a
remote host. Do not test actual client replacement with valuable drafts.

## Other sample sessions

1. In **Harbor walk**, switch between Scenic and Direct. Expand the tool rows.
   Type an invented draft, preview it, then switch modes and sessions. Does it
   feel like the same conversation? **Morning brief** has a table and a suggestion.
2. In **Route playback**, inspect Markdown, copy the Swift snippet, and edit a
    copy as a new draft. A nonempty draft prevents replacement. Resize Split,
    follow a reverse link to an event, then try Terminal. Change
   reading width, font and terminal theme with **Aa**. Terminal is not a shell.
3. In **Receipt rehearsal**, open Split and follow the link from the route
   explanation to its failed check. Collapse the details, then follow the
   same link again. Expect the result to reopen. Compare the route failure,
   refused write and successful formatter check. Follow the unresolved edit
   back into the conversation. Switch to Terminal, then Chat. Your original
   reading position and draft should still be there.
4. **Send demo** adds literal text, a simulated activity and a canned reply. No
   code runs from input. The renderer is a subset: headings, simple lists,
   pipe tables, inline Markdown and fenced code with basic Swift highlighting.
   No external link opening. The clipboard changes only on explicit copy.
5. Close the launching terminal after `./preview` returns. The app should stay
   usable. Test system light/dark, sidebar collapse, VoiceOver, narrow widths,
   keyboard focus and large type. Report layout or compiler issues and which
   presentation should open by default. Use only fictional material.

| Shortcut | Action |
| --- | --- |
| ⌘1 / ⌘2 / ⌘3 | Chat / Terminal / Split |
| ⌘F / ⌘L | Find a lab session by title or content / focus draft |
| ⌘[ / ⌘] | Previous / next lab session |
| ⌥⌘↑ / ⌥⌘↓ / ⌘J | Previous event / next event / latest |
| Return / ⌘Return | New line / Send demo |

**Quitting or closing the sole window loses this demo's messages and drafts.**
Only simulated streaming, outage and reader replacement are enabled. The separate
Linux test exercises a Node manager and an on-disk fixture; the Mac app does not.

## Verification boundary

`StewardCore` uses Foundation with CryptoKit on macOS and the system OpenSSL
SHA-256 library and headers on Linux. `swift test` on the existing Ubuntu
runner exercises the projection, drafts, search and Markdown. Its Linux-only
cross-runtime test also needs Node 24 and the repository fixtures. Neither is
required by the Mac app. `swiftc -frontend -parse Sources/Steward/*.swift` checks
syntax **only** there. The executable target is included by SwiftPM on macOS.
A Mac is required to type-check SwiftUI/AppKit, verify bundling and keyboard
behavior, inspect rendering and measure performance. No hosted Mac or private
build machine is configured.
