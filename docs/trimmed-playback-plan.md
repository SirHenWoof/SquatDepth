# Plan: trimmed playback, trimmed history video, "Show full video"

Read-only. I read CLAUDE.md, docs/trim-to-squats-plan.md, SquatCore AnalysisTrace and SquatAnalyzer (the trace part), and these SquatUI files: PlaybackModel, PlayerControlling/AVPlayerAdapter, OverlayTimeline, OverlayTimelineBuilder, OverlayMarkerPolicy, PlaybackSection, PlaybackControls, HistoryStore, HistoryEntry, HistoryRecording, HistoryDetailModel, AnalysisViewModel (history, re-pick and teardown parts), FrameImageProviding. I only grepped ResultsView, Copy and the test file list; I did not open the existing tests. I ran nothing.

## Facts that shape the design

- **Two time scales.** The overlay and markers are in *source player time* (analysed time + `candidates.originalStartTime`). The scrubber, readout, `seek`, `currentTime` and `duration` are in whatever the AVPlayer reports. If a composition or a trimmed file is loaded, that is *display time*. So the whole change reduces to one mapping seam between display time and source time.
- **The seam sits in `PlaybackModel`.** Seeks, the scrubber and the readout stay in display time and need no change. Only these use the map:
  - `overlayTime()` converts display to source for the overlay lookup.
  - `jump(toRep:)` and `step` convert marker and frame times from source to display.
  - The strip markers are converted to display.
  - `duration` is the display duration.
- **Trimmed frames reach the builder.** `FrameTrace.isTrimmed` frames are in the trace, with raw hip/knee/ankle echoed and `smoothedHipY` nil. `OverlayTimelineBuilder` currently draws the full raw skeleton on them, and the lines too when hip/knee pass `validConfidence`. Both must stop.
- **The trace is not in the session.** Windows exist only inside `analyzeWithTrace`, which runs in `PosePipeline.report` (lines about 209 and 362) and again in the overlay builder. The history save path has no trace. The cheapest source is `PipelineDiagnostics`, which is already built from the trace there.
- **A re-pick changes the windows.** `AnalysisViewModel.recordInHistory` calls `updateChoice` after "Change person". That path never touches the video, so a saved trimmed video would not cover the new person's reps. This needs an explicit decision (D5).
- **Existing contract to preserve.** `replaceSession` keeps the player item today. With trimming a new person means new windows, so this must change only when the map actually changes.

## Settled design questions

1. **Trimmed timeline.** Use an `AVMutableComposition` built from the original asset (no re-encode), with one inserted range per window. Copy the video track's `preferredTransform`. Include the audio tracks, so playback sounds the same as today.
2. **Segment boundaries are midpoints, not frame times.** A segment runs from mid(previous analysed frame, first window frame) to mid(last window frame, next analysed frame), clamped to the clip.
   - Rounding CMTime can never drop or duplicate an analysed frame this way.
   - "Lands exactly on frame times" is then a property of the map: every analysed frame time round-trips through display time to within 1e-9.
   - Segments from different windows can never touch, even with a one-frame gap.
3. **`PlaybackTimeMap`** is a pure Foundation struct in SquatUI at `Overlay/PlaybackTimeMap.swift`. SquatCore has no use for it, because it needs `originalStartTime` and CoreMedia concerns. It holds segments of `{sourceStart, sourceEnd (exclusive), displayStart, firstFrame, lastFrame}`. API:
   - `identity` and `isIdentity`; `displayDuration`.
   - `displayTime(forSource:) -> TimeInterval?`: nil in a gap and at a segment's exclusive end.
   - `sourceTime(forDisplay:)`: linear, and clamped to `[first segment start, last segment end]`.
   - `overlaySourceTime(forDisplay:)`: the same, clamped into the segment's `[firstFrame, lastFrame]`. This removes a half-frame of empty overlay at a join.
   - `nearestDisplayTime(forSource:)`: a gap snaps forward to the next segment start, and a time past the end snaps to the last segment's last frame.
   - `segments`: the source ranges the composition builder and the exporter use.
   - Constructors: `make(windows:times:timeOffset:)` and `init(segments:frameTimes:)`. History uses the second.
4. **Join behaviour.** Segments are half-open, `[start, end)`. The display time at a join belongs to the later segment. Display time just before it maps to just before the earlier segment's end. Display time at or past the total duration clamps to the last frame. Display time below 0, NaN and infinity do not crash.
5. **Overlay unchanged in source time.** `OverlayTimeline` stays in source player time. Trimmed frames become `OverlayFrame.isTrimmed` (empty, with a "Not analysed" chip in the full view). Frame step in the trimmed scope skips frames outside every segment. In the full scope it steps through them.
6. **Scope.** `PlaybackModel` gets `scope: .trimmed | .full`, `canShowFullVideo` and `setScope(_:)`.
   - It defaults to trimmed on every load and is not persisted. It survives "Change person" when still possible.
   - Switching reloads the player item: the composition becomes the plain source URL, or the reverse.
   - The playhead moves through source time: display, then source, then display in the other map. A gap snaps forward (`nearestDisplayTime`).
   - The play or pause state is kept (resume if it was playing).
   - The state stays `.ready`, with no `.loading` flicker. Seeks issued right after `replaceCurrentItem` are honoured.
7. **History.**
   - **Saved segments.** The entry stores the exact source-time segments used for the saved video, in a new optional field `HistoryEntry.trimmedVideo: StoredTrimmedVideo? { segments: [[Double]] }`.
   - **Playback and drift.** On open, `PlaybackModel` builds its map from the stored segments, not from the re-measured windows, and plays the file directly. The scope is fixed to trimmed, so there is no full-video button.
   - **Pipeline-version drift.** Re-measured frames outside the stored segments are never visible, and markers outside them are dropped. `jump(toRep:)` and "Show in video" are unavailable for those reps (`canJump(toRep:)`). Nothing crashes or desyncs.
   - **Compatibility.** Old entries decode with `trimmedVideo == nil` (additive field, `currentFormatVersion` stays 1) and behave as today.
8. **Saving.** Run a passthrough `AVAssetExportSession` of the composition to staging/`<uuid>/video.mov`, inside the existing off-main `.utility` history task.
   - If there are no windows (nothing trimmed), clone the working copy as today.
   - If the export throws, or its duration or tracks fail validation, save the entry without the video: `hasVideo = false`, `trimmedVideo = nil`.
   - Export runs before `moveItem` of the staged directory, so atomicity holds.
   - `discardWorkingCopy` already waits for the pending entry task, so the export always reads a live working copy.
   - The export is a real file write, where a clone was free until the working copy goes. It is still much smaller than the whole clip (about 18 s of 143 s for IMG_7327).
9. **Thumbnail and person picker.** They stay in source time and read the working copy (`session.videoURL`), which still exists at save time. No change.
10. **Change person.** `replaceSession` computes the new map synchronously from the new session's diagnostics windows. If the map differs from the current one, it reloads the item (composition or plain) and restores the playhead via source time. If the map is unchanged, it behaves as today (the item is kept, no `player.load`).

## Biggest risk: spike first

I cannot confirm from the code that a passthrough export of a multi-segment composition, with segment starts that are not sync samples, is frame-accurate on HEVC and keeps the transform and HDR. T2 therefore includes a Mac-runnable spike test on the local IMG_7327 clip. The test compares the first and last frame of each segment between the export and the source. If the spike fails, see D4.

## Tasks (tests written first by the tester in each task, then implementation)

### T0. Windows in the pipeline diagnostics (cv-engineer; parallel with T1 and T2)

Files:
- Packages/SquatPipeline/Sources/SquatPipeline/PosePipeline.swift: add `PipelineDiagnostics.analysisWindows: [ClosedRange<TimeInterval>]`, filled from `trace.analysisWindows` in both `analyzeWithTrace` call sites and `diagnostics(...)`.
- Tests in Packages/SquatPipeline/Tests/SquatPipelineTests.

Acceptance:
- Two-set synthetic candidates give two windows equal to the trace's windows. A whole-clip squatter gives `[]`.
- `PosePipeline.report(from:selection:choice:analyzer:)` after a choice change reports the new person's windows.
- Existing `PipelineDiagnostics` equality tests still pass, and `swift test` is green in SquatCore, SquatPipeline and SquatUI.

Device: no.

### T1. `PlaybackTimeMap` (ui-engineer; parallel with T0 and T2)

Files:
- New Packages/SquatUI/Sources/SquatUI/Overlay/PlaybackTimeMap.swift.
- New Packages/SquatUI/Tests/SquatUITests/PlaybackTimeMapTests.swift.

Tests:
- **No windows.** Gives the identity map: `isIdentity`, display equals source, and the duration is passed through.
- **One window with a non-zero `originalStartTime`** (for example 0.5 s). Ranges are in source player time.
- **Two windows, the join.**
  - The display time of segment 2's start equals the display end of segment 1.
  - `sourceTime(forDisplay: D)` returns segment 2's start, and `D - 1e-9` returns just under segment 1's end.
  - `displayTime(forSource: seg1.end)` is nil (half-open).
  - A source time in the gap is nil.
- **One analysed frame between two windows.** The segments do not touch, and their ranges are separated.
- **Frame round trip.** For a 30 fps and a variable-frame-rate frame list, every in-window frame time round-trips with an error below 1e-9, and every trimmed frame time maps to nil.
- **Overlay snap.** `overlaySourceTime(forDisplay:)` at a segment start returns that segment's first frame time (not the previous trimmed frame). At a segment end it returns the last frame time.
- **Clamps.** Display below 0 or at or above the duration clamps, and NaN and infinity return nil without crashing.
- **`nearestDisplayTime`.** A gap snaps forward, a time before the first segment snaps to its start, and a time after the last snaps to the last frame.
- **Constructors.** `make(windows:times:timeOffset:)` and `init(segments:frameTimes:)` produce equal maps for the same input.
- **Strictly monotonic.** Display start times are strictly increasing.

Device: no.

### T2. Composition and player load, plus export spike (ui-engineer; parallel with T0 and T1; only needs ranges as input)

Files:
- New Packages/SquatUI/Sources/SquatUI/Services/TrimmedAssetBuilder.swift: builds an `AVMutableComposition` from `[Range<TimeInterval>]`, clamped to the asset duration, with video and audio, `preferredTransform` copied, async track loading.
- Packages/SquatUI/Sources/SquatUI/Services/PlayerControlling.swift: add `load(url:segments:startingAt:)` with a default that forwards to `load(url:)` and a seek. `AVPlayerAdapter` builds the composition asynchronously, guarded by the item generation token, and keeps the existing observers, handlers and end handling working for the composition item.
- New Packages/SquatUI/Sources/SquatUI/Services/TrimmedVideoExporting.swift: protocol `export(source:segments:to:) async throws`, a live `AVAssetExportSession` implementation (`AVAssetExportPresetPassthrough`, `.mov`) and validation. Validation is: duration within 2 frame intervals of the sum of segments, a video track present, and a track transform equal to the source's.
- Tests: Tests/SquatUITests/TrimmedAssetBuilderTests.swift, TrimmedVideoExporterTests.swift, and additions to AVPlayerAdapterTests.swift. `TinyVideoWriter` already exists. Use per-frame colours if it supports them; otherwise add that to the helper.

Acceptance:
- A composition of two ranges has a duration equal to their sum (within 1 ms). The frame the image generator returns at display time D has the colour of source frame `sourceTime(forDisplay: D)`, including right after the join.
- `preferredTransform` of a rotated source is preserved.
- A range past the asset end is clamped and does not throw.
- The adapter, given segments, reports `itemDuration()` equal to the composition's. The existing adapter behaviours are unchanged: periodic handler, state KVO, item failure, end handling. A reload with segments while an earlier composition is still loading drops the stale one.
- **Spike (the exporter test).** Marked `.enabled(if:)` on the local clip `$SQUAT_IMG7327` or Fixtures/videos (never in CI). Export the windows of IMG_7327 plus a second synthetic window, and check:
  - the output duration equals the sum of segments;
  - the first and last frame of each segment match the source frames (mean absolute difference under a small threshold);
  - the transform is preserved.
  If this fails, stop and report to the user before T4 (D4).
- Exporter failure cases (unreadable source, an unwritable destination) throw. A short or mismatched output file fails validation.

Device: the passthrough result on a real iPhone HEVC or Dolby Vision clip (see device checks).

### T3. `PlaybackModel` and overlay seam (ui-engineer; after T0, T1, T2)

Files:
- Packages/SquatUI/Sources/SquatUI/Model/PlaybackModel.swift
- Packages/SquatUI/Sources/SquatUI/Overlay/OverlayTimeline.swift: add `OverlayFrame.isTrimmed`.
- Packages/SquatUI/Sources/SquatUI/Overlay/OverlayTimelineBuilder.swift: trimmed frames become empty (no segments, joints or lines), `isTrimmed = true`, while `hasDetection` still reflects the raw keypoints.
- Packages/SquatUI/Sources/SquatUI/Model/AnalysisSession.swift: no stored change; a helper builds the map from the diagnostics windows.
- Packages/SquatUI/Sources/SquatUI/Model/AnalysisViewModel.swift: pass through unchanged.
- Tests in Tests/SquatUITests: new PlaybackTrimTests.swift, PlaybackScopeSwitchTests.swift, plus additions to OverlayTimelineBuilderTests, PlaybackModelTests and PlaybackReplaceSessionTests.

Model API:
- `load(session:savedSegments:)`; `scope`, `canShowFullVideo`, `setScope(_:)`.
- `displayMarkers`; `canJump(toRep:)`.
- `duration` is the display duration. In the trimmed scope with no asset duration known, the fallback is the map's display duration.
- The contract header comment is updated.

Acceptance (Fake player plus a map built from a two-window session):
- **Trimmed timeline.** With two windows, `duration` equals the sum of the segments. `player.load(url:segments:startingAt:)` is called with those segments. The plain `load(url:)` is not called.
- **Overlay in sync at a join.** Set the player time to just before and to just after the join: `overlayTime()` and the frame looked up come from window 1's last frame and window 2's first frame. No empty frame appears at the join.
- **Markers.** `displayMarkers` equal the source markers mapped through the map. Rep 2, in the second set, sits right after set 1's end on the strip. A marker outside every segment is dropped.
- **`jump(toRep:)`.** It seeks to the mapped display time of the rep bottom, with zero tolerance. For a dropped marker it makes no player call at all.
- **`step`.** Stepping from the last frame of window 1 goes to the first frame of window 2, not to a trimmed frame. In the full scope the same step lands on the trimmed frame.
- **Switching mid-play keeps the moment.**
  - Playing at display D in the trimmed scope, `setScope(.full)` reloads the plain URL starting at the mapped source time and resumes playing.
  - The reverse switch maps back to the same moment. A source time in a gap snaps forward to the next segment.
  - `canShowFullVideo` is false in the full scope when nothing was trimmed.
- **No-trim clips are unchanged.** With no windows: `player.load(url:)` is called exactly as before, `canShowFullVideo == false`, `duration` and the markers are identical to today, and all existing PlaybackModelTests pass unmodified.
- **Saved segments.** `load(session:savedSegments:)` plays the file with `load(url:)`. The scope is fixed (`canShowFullVideo == false`). With stored segments that differ from the re-measured windows, markers outside are dropped, `canJump(toRep:)` is false for them, and nothing crashes.
- **Change person.** `replaceSession` with new windows reloads the item and keeps the playhead (via source time, snapped if outside). With an unchanged map it makes no `player.load` or `player.tearDown` call, exactly as before.
- **Builder.** A trace with trimmed frames gives `OverlayFrame.isTrimmed` frames with no segments, joints or lines, and untrimmed frames are unchanged.
- **Teardown and cancellation.** `tearDown`, an item failure and a scope switch in flight keep the existing guarantees: a late build result is discarded, and `isPlaying` is false after teardown.

Device: no.

### T4. History: save the trimmed video, store segments, play them (ui-engineer; after T0, T1, T2; parallel with T3)

Files:
- Packages/SquatUI/Sources/SquatUI/History/HistoryEntry.swift: `StoredTrimmedVideo` and the optional `trimmedVideo` field (add the coding key; missing key decodes to nil). `LoadedHistoryEntry` gains `savedSegments`.
- Packages/SquatUI/Sources/SquatUI/History/HistoryStore.swift: `save(...)` takes a `HistoryVideoSource` (`.full(URL)` or `.trimmed(URL, segments)`) and an injected `TrimmedVideoExporting`. A thin overload keeps the existing call sites compiling.
  - `.trimmed` runs the export into staging; any failure saves the entry without a video.
  - `updateChoice(id:session:video:)` re-exports for the new person's windows (see D5).
- Packages/SquatUI/Sources/SquatUI/History/HistoryRecording.swift: the protocol and `HistoryStoreRecorder`.
- Packages/SquatUI/Sources/SquatUI/Model/AnalysisViewModel.swift: `recordInHistory` builds segments from `session.report.diagnostics.analysisWindows` and `candidates.times`, via `PlaybackTimeMap`.
- Packages/SquatUI/Sources/SquatUI/Model/HistoryDetailModel.swift: pass `savedSegments` to `playback.load`; expose `isVideoTrimmed` for the note.
- Tests: HistoryStoreTests, AnalysisViewModelHistoryTests, HistoryDetailModelTests, and a codec test for `HistoryEntry`.

Acceptance:
- **Round trip.** A save with a fake exporter writes `video.mov` and `trimmedVideo.segments`. `load` returns `savedSegments`, and the video URL is the entry's file.
- **Old entries.** A hand-written old `entry.json` without the key decodes with `trimmedVideo == nil` and plays as today.
- **In sync.** A history entry with a trimmed video plays in sync: open it through `HistoryDetailModel` with a fake player. Display time D maps via the stored segments to the same overlay frame the live view would show. The markers sit on the display timeline, and `canShowFullVideo == false`.
- **Drift.** Re-measure with different windows than the stored ones (pipeline-version mismatch): the stored segments still win, so there is no desync, and markers outside are dropped.
- **Export failure.** An exporter that throws still saves the entry: `hasVideo == false`, `trimmedVideo == nil`, no `video.mov`, no staging leftovers, and the detail shows `Copy.videoNotKept`.
- **Nothing trimmed.** With empty windows the working copy is cloned as today (`trimmedVideo == nil`), and no exporter call happens.
- **Atomicity.** A failure at any step leaves nothing in the history root.
- **Re-pick.** `updateChoice` after a "Change person" re-exports for the new windows and replaces `video.mov` with the new `trimmedVideo`. If the re-export fails, the old video and old segments stay together, self-consistent.
- **Working copy.** Reset or a new import right after the first save still waits for the export; the working copy is deleted only afterwards.
- **Keep videos off.** Nothing is saved and nothing is exported.

Device: see below.

### T5. Views, copy, accessibility, docs (ui-engineer; after T3, and the history note after T4)

Files:
- Packages/SquatUI/Sources/SquatUI/Views/PlaybackSection.swift and PlaybackControls.swift: the scope button, the display-time strip, and the "Not analysed" chip in the overlay canvas (Views/OverlayCanvas.swift).
- Packages/SquatUI/Sources/SquatUI/Views/ResultsView.swift and HistoryDetailView.swift: the history note.
- Packages/SquatUI/Sources/SquatUI/Presentation/Copy.swift, plus `OverlayFormatter` for the chip.
- CLAUDE.md (the playback and history policy paragraphs, the device-only list) and a new device checklist.
- Tests: PlaybackViewContractTests, AccessibilityContractTests, CopyLintTests and CopyLintStrengthTests, OverlayCanvasRenderTests, ViewSmokeTests.

Copy (all in `Copy`):
- Button "Show full video" in the trimmed scope; "Show analysed part" in the full scope.
- Chip "Not analysed".
- History note "Only the analysed part of this video was saved." Pattern: the existing `videoNotKept` box.

Placement and behaviour:
- The button sits in the playback controls row, after the overlay toggle (a visible button, not buried in a menu), and is visible only when `canShowFullVideo`.
- It is disabled while `!canSeek`, including during the `.rebuilding` state.
- In history it is hidden and the note appears instead.

Acceptance:
- **Visibility.** `visibleControls` includes the scope button only when `canShowFullVideo`. No-trim clips show exactly today's controls.
- **Labels.** The scope button label is non-empty and differs between the two scopes; they are in `Copy` and pass the lint and strength tests.
- **Accessibility.**
  - The button has a label, a hint ("Plays the whole recording") and a value naming the current scope.
  - The scope change posts an announcement, like the existing banners.
  - The rep strip accessibility reads display times.
  - The hit target is at least 44 pt, and the layout is vertical at the largest Dynamic Type.
- **Chip.** The canvas renders the "Not analysed" chip on a trimmed frame and nothing else. Hole frames still show "No measurement". A trimmed frame draws no skeleton or lines.
- **History note.** `HistoryDetailView` shows the note only when `isVideoTrimmed`, never the button. "Video not kept" stays for entries without a video.
- **Smoke.** Render tests pass for the trimmed, full and history states.

Device: see below.

## Parallelism

- **T0 ∥ T1 ∥ T2**, all independent. T2 needs only the ranges as plain input.
- **T3 ∥ T4** after those three. T3 needs T0, T1 and T2. T4 needs T0, T1 and T2 (exporter and builder).
- **T5** after T3, with the history note after T4.

## Device-only checks

- Passthrough export on a real iPhone clip: HEVC, HDR or Dolby Vision, portrait orientation, 4K. Frame accuracy at each segment start and end, the transform, and the audio.
- Export time for a 143 s 4K clip with two or three windows, and the app being backgrounded mid-export (the export may be suspended or fail, which means the entry is saved without a video).
- Composition playback: smooth across a join, no stall or black frame, audio gap, A/V sync, the periodic observer at the join, and the rotation in portrait and landscape.
- Overlay alignment on the composition: skeleton lines up at the join, and while the playhead is at a window boundary.
- Switching between trimmed and full while playing, paused, mid-scrub, and mid-"Change person" (`.rebuilding`).
- A history entry with a trimmed video: plays in sync, opens quickly, nothing left in staging after a kill during export.
- Storage after a save: size on disk against the earlier clone, with the original deleted.
- VoiceOver (button, announcement, strip), largest Dynamic Type, Reduce Motion.
- Photos picks (`.current` encoding): the composition with non-standard timescales or a non-zero first PTS (`originalStartTime != 0`).

## Decisions for the user (each with a recommended default)

- **D1. Trimmed frames in the full video.** Draw nothing, with a small "Not analysed" chip. The alternative is a faint skeleton without lines. Default: nothing plus the chip, because the skeleton there was never measured.
- **D2. Full-video button in history.** Hide it and show "Only the analysed part of this video was saved." Alternative: a disabled button. Default: hidden plus the note.
- **D3. Scope default.** Trimmed on every open, not persisted, kept across "Change person". The alternative is remembering the last choice. Default: trimmed, not remembered.
- **D4. Saved-video method and the fallback if the export spike fails.** Default: passthrough export of the composition. If it is not frame-accurate, choose between (a) an HEVC re-encode (slower, a little lossy, exact), or (b) keeping the full clone plus the stored windows and playing it through a composition (exact and instant, but it keeps the full file, so no storage saving). Default fallback: (b), because it never alters the footage; say so if you want (a).
- **D5. A re-pick when a video is kept.** Re-export the trimmed video for the new person's windows. Alternative: keep the video and show "Not analysed" where the new person's reps fall outside it. Default: re-export, and keep the old video if that fails.
- **D6. On-disk format (hard to reverse).** An additive optional `trimmedVideo` field, `currentFormatVersion` left at 1. An older app reading such an entry would play the trimmed video with the whole-clip overlay and be out of sync (downgrade only). Alternative: bump `formatVersion` to 2 so an older build lists the entry as unreadable. Default: leave it at 1.
- **D7. Trimmed video is lossy of the original (hard to reverse).** Once saved, the rest of the clip is gone from history and cannot be recovered. This is what you asked for. Default: proceed.
- **D8. Windows come from `PipelineDiagnostics`.** Needs a small SquatPipeline change (T0). Alternative: recompute the trace at save time (an extra analysis pass). Default: T0.
- **D9. Re-measure drift.** Map with the stored segments, and drop markers or jumps outside them. Default as stated in design item 7.

Relevant files, all under Packages:
- SquatUI/Sources/SquatUI/Model/PlaybackModel.swift
- SquatUI/Sources/SquatUI/Services/PlayerControlling.swift
- SquatUI/Sources/SquatUI/Overlay/OverlayTimeline.swift
- SquatUI/Sources/SquatUI/Overlay/OverlayTimelineBuilder.swift
- SquatUI/Sources/SquatUI/Overlay/OverlayMarkerPolicy.swift
- SquatUI/Sources/SquatUI/Views/PlaybackSection.swift
- SquatUI/Sources/SquatUI/Views/PlaybackControls.swift
- SquatUI/Sources/SquatUI/History/HistoryStore.swift
- SquatUI/Sources/SquatUI/History/HistoryEntry.swift
- SquatUI/Sources/SquatUI/History/HistoryRecording.swift
- SquatUI/Sources/SquatUI/Model/HistoryDetailModel.swift
- SquatUI/Sources/SquatUI/Model/AnalysisViewModel.swift
- SquatUI/Sources/SquatUI/Services/FrameImageProviding.swift
- SquatCore/Sources/SquatCore/AnalysisTrace.swift
- SquatCore/Sources/SquatCore/SquatAnalyzer.swift
- SquatPipeline/Sources/SquatPipeline/PosePipeline.swift
- docs/trim-to-squats-plan.md

## Decisions (main agent, on the user's request "Playback and saved video, but add a show full video button")
All recommended defaults D1-D9 are adopted: nothing drawn plus a "Not analysed" chip on trimmed frames in the full
video; history hides the button and shows the note; scope defaults to trimmed and is not persisted; passthrough export,
and if the T2 spike is not frame-accurate STOP and report (the main agent will ask the user before choosing a
fallback); a re-pick re-exports; additive optional `trimmedVideo` field with formatVersion 1; trimmed video replaces
the full one in history as the user asked; windows from `PipelineDiagnostics` (T0); stored segments win on re-measure.

