# Compare two videos side by side

Branch `feature/compare-videos`. Six engineer tasks (E1-E6) in 3 waves; C01-C22 are the parts inside them.

## User decisions (binding)
- The user can put two videos side by side in the app, BOTH are analyzed, and they can be compared.
- A Sonnet boss directs Opus 5.6 engineers, only as many as are needed to work quickly and efficiently (the user
  first asked for about 30, then changed it to this).

## Defaults chosen by the main agent (not by the user; keep them easy to change)
- Entry: a "Compare two videos" button on the start screen opens a full-screen compare flow (like the recorder cover).
- Sources for each side: Photos and Files. Out of scope: picking from history or the recorder, saving a comparison as
  one history entry, more than two videos, landscape (the app is portrait only), exporting a combined video.
- Each side is an ordinary `AnalysisViewModel`: same analysis, same person picker, same failures, same auto-save to
  history as a single video. Nothing in SquatCore or SquatPipeline changes; `PipelineVersion` stays 3.
- The two analyses run one after the other, never at once (Vision already runs twice per frame; phone heat and memory).
  Either side can be picked, replaced, cancelled or retried while the other works.
- Playback: one transport drives both. By default rep 1's bottom in A lines up with rep 1's bottom in B; the user can
  line up any other pair of reps, or both starts. When a side runs out it holds its first/last frame. Both muted.
- Honesty: `uncertain` is never presented as better or worse; no overall "winner". Differences are plain numbers. A
  front/rear-view caveat on either side stays visible. The hip-crease note is always shown.
- Names: "Video A" (left) and "Video B" (right), never told apart by colour alone.

## Architecture (all new code in `Packages/SquatUI/Sources/SquatUI/Compare/` unless a file is named)
Views read only presentation types and closures. Everything on screen comes from `Copy`. Swift 6 strict concurrency.
The tester of a task fixes the exact signatures in compile-only stubs; the shapes below are the contract.

```
enum CompareSide: Sendable, CaseIterable { case a, b }
```

### Tasks and waves (fixed; each task is one engineer)
| wave | task | parts |
|---|---|---|
| 1 | E1 engine | C01 C02 C03 C04 C06 |
| 1 | E2 words and numbers | C07 C08 C09 C10 C11 |
| 1 | E3 player and video pane | C05 C14 C17 |
| 2 | E4 models | C12 C13 C15 |
| 2 | E5 views | C16 C18 C19 C20 |
| 3 | E6 screen, wiring, hardening, docs | C21 C22 and the hardening list |

Tasks in one wave share no files and must not depend on each other. If E2 needs `CompareSide` or a rep pair type from
E1, it takes plain values (names, marker or rep indices) instead.

### Parts: engine
- C01 `SerialVideoAnalyzer.swift`: `struct/final class SerialVideoAnalyzer: VideoAnalyzing` wrapping another analyzer.
  FIFO, at most one inner run at a time across all callers. Cancelling a WAITING caller throws `CancellationError`
  promptly, finishes its progress and never starts the inner run; cancelling the RUNNING one frees the slot only after
  the inner run has returned. An inner error frees the slot. No deadlock when cancel races with hand-over.
- C02 `CompareSlotState.swift`: `CompareSide`, and pure `CompareSlotState` from a `Phase` plus "is waiting its turn":
  empty, preparing, waiting, analyzing(Double), choosingPerson, ready, failed(AnalysisFailure), cancelled(canRetry),
  interrupted(canRetry). Total over every `Phase`.
- C03 `CompareAlignment.swift`: pure. `enum CompareAlignment { case starts; case reps(a: Int, b: Int) }`, the default
  for two marker lists (rep 1 with rep 1 when both have a marker, else starts), validity, and the anchor time on each
  side in DISPLAY time from `PlaybackModel.displayMarkers`.
- C04 `CompareTimeline.swift`: pure shared clock. From two durations and two anchors: total length (union of both
  clips around the anchor), shared time <-> each side's display time, clamped with a "holding first/last frame" flag.
  Never negative or NaN; zero/unknown durations handled; round trips within 1 ms.
- C05 `Services/PlayerControlling.swift`: additive protocol members with defaults: `setMuted(_:)`, and
  `play(atHostTime:)` starting at a given host time (`AVPlayer.setRate(_:time:atHostTime:)` with
  `automaticallyWaitsToMinimizeStalling` handled so the default single-video behaviour is unchanged). Honours a pending
  trimmed composition build and a reached end, as `play()` does.
- C06 `CompareRepPairing.swift`: pure. Pairs reps in order after the alignment (rep a with rep b, then onwards and
  backwards); leftovers on either side are kept as unpaired rows, never dropped.

### Parts: words and numbers
- C07 `Presentation/Copy.swift` (or `Copy+Compare.swift` if the copy-lint tests allow it): every compare string, plain
  language, singular/plural right, linted.
- C08 `CompareMetricsFormatter.swift`: rows per rep pair from two `AnalysisSession`s: verdict (existing labels and
  symbols), knee angle, duration, bottom time, confidence, and the A-to-B difference for angle and duration. Missing =
  "n/a" and no difference. Uncertain on either side: no depth comparison wording.
- C09 `CompareSummaryFormatter.swift`: header per side (name, reps, depth-met count), and notes: rep counts differ,
  one side has no reps, view caveat naming the side(s), low confidence, hip-crease note. No winner.
- C10 `CompareAccessibilityFormatter.swift`: one VoiceOver string per row, slot and pane; always says which video.
- C11 `CompareLayout.swift`: pure sizes: two equal columns, one shared pane height that suits both aspect ratios
  (portrait with landscape too), minimum widths, stacked instead of side by side for the TABLE at accessibility text
  sizes (the videos stay side by side), 44 pt targets.

### Parts: models (C14 belongs to E3)
- C12 `CompareModel.swift`: `@MainActor @Observable`. Owns two `AnalysisViewModel`s, staged copies per side
  (`StagedImportTracker`), `canCompare` (both `.results`), `isBusy`, waiting state per side, `scenePhaseChanged` to
  both, `replace(side)`, `swapSides()`, `close()` (cancels both, resets both, no file left behind, history writes still
  finish). One side's failure never touches the other.
- C13 `ComparePlaybackModel.swift`: `@MainActor @Observable` transport over two `PlaybackModel`s and `CompareTimeline`:
  play/pause both on one host time, scrub, step, jump to a rep pair, set alignment, nudge B by frames, overlay toggle
  for both, end and hold handling, one side paused by the system pauses both, `.rebuilding`/`.unavailable` on one side.
- C14 `Model/PlaybackModel.swift`: the minimum additive hooks C13 needs (muted, synchronized play, readiness/end
  callbacks). Existing tests stay untouched and green.
- C15 `ComparePresenter.swift`: open/close of the cover and its factory, modelled on `RecorderPresenter`; production
  wiring shares one `PauseGate`, one importer and one `SerialVideoAnalyzer` between the sides, and the app's history.

### Parts: views (C17 belongs to E3; closures and presentation values only, no dependency on E4's types)
- C16 `CompareSlotView.swift`: one side before results: Photos/Files buttons (`PhotoLoadModel`, `.current` encoding),
  waiting, percent, cancel, analyze again, failure with its one recovery action, choose person.
- C17 `CompareVideoPane.swift`: one compact video with skeleton and depth line, reusing `PlayerSurface` and
  `OverlayCanvas` (extract what is private in `PlaybackSection.swift` without changing how it renders); side name,
  "holding" state, unavailable state, "Not analyzed" chip.
- C18 `CompareTransportBar.swift`: play/pause, step, shared scrubber with both sides' rep markers, overlay toggle.
- C19 `CompareTableView.swift`: summary, notes and rep-pair rows; tapping a row jumps both videos to that pair.
- C20 `CompareAlignmentControl.swift`: choose what lines up (starts, or rep x with rep y) and nudge B a frame at a time.

### Parts: screen
- C21 `CompareView.swift`: the whole screen: two slots, then panes, transport, alignment and table once both are ready;
  per-side replace, change person (existing `PersonPickerView`), swap, close with confirmation while an analysis runs.
- C22 `Views/ImportView.swift`, `Views/RootView.swift`: the "Compare two videos" button, the cover, busy/idle-timer and
  scene-phase forwarding. The single-video flow is unchanged.

### Hardening list (part of E6: tests that would catch each risk, and the smallest fix for what they find)
- H1 Races: cancel, replace, close and swap at every phase on both sides; late results; double taps.
- H2 Memory and lifetime: two sessions and two players released on close; no retain cycles; candidates not duplicated.
- H3 VoiceOver, Voice Control, Differentiate Without Color, Reduce Motion.
- H4 Largest text sizes, narrow phones, portrait next to landscape, long strings.
- H5 End to end with real fixture clips (local-only, skip when absent): each side's report equals a single-video run of
  the same clip, for two different clips and for the same clip twice.
- H6 Disk and history: working copies and staged files gone after close/failure/replace; two correct history entries;
  "Keep videos" on and off; low space on the second import.
- H7 Sync accuracy with two real `AVPlayer`s on generated clips: offset between sides after play, seek, step, hold and
  trimmed compositions; different frame rates.
- H8 Regression and docs: single-video flow and existing tests untouched in behaviour; CLAUDE.md, and a new
  `docs/compare-device-checklist.md`.

## Acceptance (whole feature)
- All three suites pass (`--no-parallel`), the simulator build succeeds, `squat-cli --fixtures --strict` is unchanged
  (3 passed, 2 failed; 5296/5569/5643 plain, 7330/7510 mirrored).
- `git diff main -- Packages/SquatCore Packages/SquatPipeline` is empty.
- No existing test is weakened or deleted.

## Needs a real iPhone
Two videos playing in sync, heat and memory with two long clips, analysis time for both, HDR/4K pairs, two iCloud
downloads, backgrounding mid-comparison, VoiceOver, largest text.
