# Steward for Mac · first design review

**A desk, not a remote window.** Open a conversation without waiting for a
connection. Losing the network changes a small status control, never the
window, focus, selection, scroll position or draft. Closing the window is not
cancellation. The first build is a **fictional, memory-only** interaction
study. [Session design](../../docs/mac-sessions.md) describes the later work.

## Choose a direction

| | Reading room · recommended | Workbench · alternative |
| --- | --- | --- |
| First impression | Quiet paper, dark ink, a single tide-green accent. One deliberate illustration when the answer benefits from it. | Graphite canvas, stronger separators, small monospace labels. No illustrations by default. |
| Default | Chat at a comfortable line length. Activity is available on demand. | Split view with a narrow execution column and compact type. |
| Navigation | Personal thread first, then named project sessions. | Project switcher first, sessions underneath, pinned activity inspector. |
| Useful for | Thinking, writing and returning to a conversation several hours later. | Watching a long-running build or several workers. |
| Cost | One extra action to see every tool result. | Less room to read, especially on a laptop. |

Try both rhythms: Chat on **Harbor walk**, then Split on **Route playback**.
The recommendation is one native shell with different density, not separate
products. Use system window chrome, sidebar material, keyboard focus rings,
SF Symbols and system text. Reserve a serif face for the answer headline;
use system monospace for evidence, never for a whole chat by default. Follow
system light/dark appearance, with an independent terminal palette. No web
view, embedded browser, cloud fonts or animated status decorations.

## Walk around the window

1. **Orient.** A collapsible sidebar separates personal conversation from Pi
   project examples. Show titles, not message previews; a pencil indicates a
   draft. Different icons and subtitles distinguish the session owner. Search
   filters the fictional sessions by title or content. A persistent title and
   mode switch stay visible with the sidebar hidden. Later, a tab/window is a
   second view of the same session, not a second agent or writer.
2. **Read.** Your question is a softly tinted inset. The answer sits directly
   on the page. Use headings, rhythm and whitespace rather than a wall of
   bubbles. Execution rows expand in place. A card is a typed native view, not
   executable Markdown: compare two walks, or inspect a proposal. The source
   control shows literal Markdown. Edit by copying into a new draft, never by
   silently changing an old message or overwriting a draft.
3. **Inspect.** Terminal uses the same event IDs in chronological order, with
   times, speaker, literal Markdown, tool output and status. No prompt implying
   a shell. Split keeps the reading surface on the left and execution evidence
   on the right, with a draggable divider. Select an activity to locate it in
   the conversation. Keep one composer. A reading anchor is a **logical event**,
   not a pixel coordinate; layouts wrap differently.
4. **Write.** A plain Markdown editor with explicit preview. Return inserts a
   line, ⌘Return submits; this is safer for pasted code than Return-to-send.
   The button says **Send demo**. A submission adds fictional events locally;
   its text never becomes a command. Each thread owns a draft and reading
   anchor. ⌘1/2/3 changes the projection, not the session. The later attachment
   shelf should show destination, size, preview and remove before any upload.
5. **Decide.** A suggestion is visually distinct from a completed action. A
   quiet amber marker means a choice is pending. Inspect evidence or draft a
   reply; neither action grants permission. Later: an attention inbox links
   back to the exact turn, proposal version, risk, scope and expiry. No generic
   “approve all”, surprise modal or notification containing private text.

## Connection is not execution (M2 design)

| Status | Experience |
| --- | --- |
| Connected | Caught up to the authenticated head. Last applied event available on inspection. Show running work separately. |
| Reconnecting | Keep reading and typing. Resume the event subscription automatically, not submission. No blocking screen. |
| Offline | Show last sync and cache scope. Keep drafts locally; no hidden send queue. Don't assert that a remote job stopped or succeeded. |
| Attention required | Show the reason and a safe next step. For an uncertain submission, show its receipt and a status lookup, **not** a retry button. For an identity or freshness failure, protect content. |

On catch-up, preserve the reading anchor and offer “N new events” unless the
reader was following the end. Batch token updates into the active row. Hide
sensitive content when locked or freshness policy requires it; an offline
window need not expose stale data. Never discard an unsent draft to fit a
server snapshot. **M1 does not simulate these guarantees.**

## Later native features and budget

- M2: crash-safe drafts and event replay against a fictional manager, sleep/wake
  tests, attention states, simulated streaming, bounded cache. Keep a single
  visible transcript tree and a paged working set. Parse only changed blocks,
  cap tool tails and defer large images. Measure cold open, scroll hitches,
  idle CPU, peak memory and wake catch-up on the target class of laptop, with
  10,000 fictional events. No claim of measured performance yet.
- M3: isolated, separately approved Pi adapter. Structured events first. A
  real terminal needs a different input, permission and recovery contract.
- M4: multiple projects, windows and native tabs; scoped search and ⌘K palette;
  drag-and-drop review; opt-in menu bar, launch at login, user-selected summon
  shortcut and private notifications. None should be required to keep work alive.
- M5: proactive personal conversation, evidence and explicit decisions under
  owner policy. M6: reuse the session model and protocol on iOS, not laptop
  layout assumptions. Test keyboard-only navigation, VoiceOver, reduced motion,
  increased contrast and larger fonts at each step.

## Feedback that changes the design

- Should the default be quiet Chat everywhere, or remember Split for project
  sessions? Recommendation: remember by session, starting personal in Chat.
- Is a book-like title helpful, or should everything use system sans? Compare
  the illustrated answer with the compact technical session.
- Is the right pane for evidence only, or should it also hold proposed changes
  and decisions? Recommendation: keep decisions inline with their source and
  link to them from the inspector.
- Prefer ⌘Return or Return to send? Prefer a sidebar organized by project or
  by recency? Start with ⌘Return and explicit project boundaries.
