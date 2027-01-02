# Reading long conversations on a Mac

The reader keeps the authorized history in memory. It lays out at most 144
conversation rows and 144 execution records at a time. Each pane moves its own
window when the cursor reaches a 32-row margin. A scroll should preserve the
visible part of the leading row; a deliberate jump can align a new target.
Inspecting a receipt must not replace the saved conversation position.

Incoming pages update the affected turns. A late result can change an earlier
reservation, its links and the issue index, so a correction may rebuild a whole
turn. Disconnect discards the projection. Progress alone doesn't rebuild it.
Parsed Markdown is local to the reader, with a 64-entry limit and a 1 MiB
estimated cost budget. Neither cached blocks nor a visible shortcut grant
access to an event. The host checks the current source again when an action runs.

## Repeat the fictional comparison

From the checkout root:

```sh
cd apps/macos
swift test -c release -j 2 -Xswiftc -DREADING_BENCHMARK --filter DeskTests.testReadingStudy
```

`ReadingWorkload` generates 100, 1,000, 5,000 and 10,000 events, including
long Markdown replies, paired receipts, failures, interruptions and provisional
text. The test alternates incremental updates and a full rebuild over the same
input. For each size and strategy, discard trial 0 and take the median of trials
1–7. Times in `study` output are durations in seconds. Input generation is
outside the projection clock. `markdown` times the first parse of a long reply;
`reconnect` builds the initial prefix; `pages` measures the remaining updates
in batches of up to 97 events, including a split receipt. The test checks the
recovered anchor, entries, pairings, issues and chapters independently of timing.

Example release-mode medians on an M1 MacBook Air, **milliseconds**:

| Events | Initial projection | Append one | Rebuild with one more | Catch-up pages | Rebuild at each page |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 100 | 0.036 | 0.0031 | 0.038 | 0.009 | 0.040 |
| 1,000 | 0.346 | 0.0040 | 0.370 | 0.045 | 0.780 |
| 5,000 | 1.705 | 0.0033 | 1.839 | 0.235 | 11.229 |
| 10,000 | 3.431 | 0.0050 | 3.688 | 0.469 | 41.226 |

## Exercise the native reader

In a disposable checkout on a Mac, from `apps/macos`:

```sh
swift build -c release -j 2 -Xswiftc -DREADING_STUDY
.build/release/Steward --offline-preview --reading-size=10000
```

Select **Development lab**. The compile flag changes the lab; the explicit
`--offline-preview` selects fictional startup. Repeat for the other three
sizes. Add `--reading-rebuild` to compare projection strategies. Use a fresh
process for each run. Keep window dimensions, display, power mode and text size
consistent. Use the study's own picker for Chat, Terminal and Split.

1. Scroll away from the end. Type a draft, switch modes and resize the window.
   Use **Append**, then **Stream**. The pinned event and draft should stay put.
   Jump to latest; progress should now follow the tail.
2. In Split, scroll each pane across several window boundaries in both
   directions. Partly expose a tall receipt under its heading. Check for jumps,
   skipped events or movement in the other pane. Follow a receipt, collapse it,
   revisit it and follow the reverse link. Scroll while inspecting, then press
   Esc. Check that the original reading position returns.
3. Use **Disconnect**. Both panes must withdraw. **Reconnect** should recover
   the same event, links and draft without sending anything. This lab keeps
   its draft in memory only.
4. Record display gaps during a steady scroll separately from changes in
   content, composition and resizing. Compare peak resident memory and idle
   process CPU after reconnect. Record input delay separately from the time
   to get a new mode on screen.

## What the measurements cover

Two additional instrumented, disposable Mac runs used fictional input. These
figures are observations, not timing assertions in CI.

* **Receiver:** feed `DesktopSession.receive` pre-encoded responses in pages
  of up to 96, with in-memory checkpoint storage. Pin the first row, edit a
  draft, append one new owner row, update progress and reconnect. At 10,000
  events the median append fell from 7.272 ms on `f5a7f51` to 0.026 ms.
  Initial receive took 33.14 ms in total and restoration 33.10 ms. These
  figures exclude transport, encrypted storage and drawing.
* **Window:** start at the middle event, change modes seven times, resize
  twice and append while pinned. Over 120 scroll steps in Split, insert a
  character every third step and update progress every other step, forcing
  layout. Check the draft, withdrawal and restored anchor. Measure display-link
  intervals, synchronous text insertion through layout, time to reveal the
  target after a mode change, peak process RSS and idle CPU over 2.1 seconds.

| Events | Display gap p50 / p95 (ms) | Insert p95 (ms) | Slowest switch (ms) | Peak MiB | Idle CPU (% of one core) |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 100 | 16.7 / 34.5 | 9.8 | 178 | 147 | 0.04 |
| 1,000 | 23.7 / 48.5 | 10.4 | 166 | 141 | 0.06 |
| 5,000 | 19.3 / 49.0 | 10.4 | 169 | 148 | 0.04 |
| 10,000 | 16.7 / 58.6 | 10.7 | 155 | 166 | 0.06 |

With scrolling alone, all 240 steps moved the 10,000-event window. The median
display interval was 16.7 ms and p95 was 33.3 ms. The combined workload still
missed frames. Synthetic insertion time excludes the physical keyboard and
display pipeline. Measure those separately before drawing conclusions about
end-to-end latency.
