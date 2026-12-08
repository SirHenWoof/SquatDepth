# Plan: trim analysis to the squats (SquatCore)

Read-only. I read SquatAnalyzer, Segmentation, AnalysisTrace, AnalysisResult, the synthetic generator, SubjectScoring.poseFrames, DebugWriter's csv/summary, PipelineVersion, the config codecs and the fixture harness. I did not run the existing tests.

## Findings that shape the design

- **Absent frames are present in the input.** `SubjectSelection.poseFrames` (SubjectScoring.swift:183) returns one `PoseFrame` per clip frame, with empty keypoints where the track has no detection. So "present" is simply `!keypoints.isEmpty`.
- **Absent frames already drop out of segmentation.** `usable` filters on finite smoothed hip Y, so absent frames are skipped there and in the baseline. Only the denominators are wrong: `coverage` (line 121) and `meanConfidence` (line 124). Both use `n`.
- **The trace is built from the same `frames`.** `AnalysisTrace.build` makes one entry per sorted frame. The full-length trace therefore has to be rebuilt around the window result, because the window pass only sees a slice.
- **`RepResult` has no rep start or end.** The core's `keptSegments` has them (after the knee-bend filter). The window must come from those, not from `RepResult`. Reps dropped by the knee-bend rule must not widen the window.
- **Truncation is computed on the compacted usable series.** `Segmentation` sets `truncated` when the walk-out reaches index 0 or n-1 (lines 94 and 107). It does not say which side. Today that already means "the person's first or last usable frame", not "the clip edge". I would keep that, because a person appearing mid-squat really is cut off.
- **Where the config is serialised by hand.** `Configuration` is Equatable and is mirrored in `DiagnosticsFile.swift:264` (key-path table) and `HistoryEntry.swift:48-100` (hand-written coding keys with defaults for missing keys). New fields need entries in both, and old entries must decode to the defaults.
- **How `PipelineVersion` is used.** It is only compared with `!=`: `HistoryStore:129` and `CLI.swift:173`. Bumping 1 to 2 is safe. Tests use `.current`, `current - 1`, or `>= 1`.
- **frames.csv.** The header is in `DebugWriter.csv`. CLAUDE.md and the CLI help say it "ends with chosen_track". Insert `trimmed` before that column to keep the statement true.
- **Fixture harness.** The IMG_7327 case cannot be a normal labelled fixture, because the harness has no track choice. It would use the automatic selection, which is likely ambiguous. Details are in T4.

## Refinements and push-back on the design

1. **Present-frame denominator.** Define `present` as the number of frames with a non-empty keypoint dictionary. Use it in:
   - `coverage`: valid hip+knee+ankle frames divided by `present`.
   - `meanConfidence`: divided by `3*present`.
   - Add the guard `present >= minFrames`, else `insufficientData`. Without it, 3 detected frames out of 4000 would count as 100% coverage.

   Low-confidence detections are non-empty but invalid, so they still lower coverage. That is correct.

   Do not change `frontViewStats`. It already divides by measurable frames.
2. **Behaviour change to flag.** A clip where the person appears only briefly, with no squats, goes from `insufficientData` to an empty rep list, with a side and no warning. UI wording for that outcome might need a look (ui-engineer, only if the `Copy` strings read badly for "no reps"). Keep `insufficientData` when `present < minFrames`.
3. **Structure.**
   - Split the current body into an internal `analyzeSlice(frames, aspect, recordTrace)`.
   - It returns the result, an optional trace, and the kept segments with `startTime`, `endTime`, `truncatedAtStart` and `truncatedAtEnd`.
   - `Segmentation` gets two flags, with `truncated` kept as a computed OR so existing readers and tests still compile.
   - `analyzeCore` becomes the orchestrator. It runs pass 1, derives the window, then runs pass 2 on the slice.
   - Pass 1 never records a trace, unless pass 1 ends up being the answer.
4. **Window.**
   - The window is `[min(seg.start) - trimPadding, max(seg.end) + trimPadding]` over the kept segments, clamped to the first and last frame times.
   - If the window covers every frame, skip pass 2 and return pass 1. That guarantees a whole-clip squatter is bit-identical to today (apart from the denominator).
   - Pass 2's result is final and replaces pass 1 wholesale: reps, warnings, side, thigh, baseline. This is the real gain: the baseline, thigh and side come from the squat period only.
   - If pass 2 returns insufficient data (it should not), fall back to pass 1.
5. **Truncation rule.**
   - A rep is truncated only by a real data edge (the clip start or end, or where the person first or last appears), never by the trim edge.
   - Mechanism: if a pass-2 segment is truncated on a side where the window was trimmed, widen that edge to the clip edge and re-run pass 2 once. Accept that result as is.
   - This disagreement between the passes should be very rare (the 5 s padding is standing time by construction). It is bounded and deterministic.
   - Rejected alternative: clear the flag. That would be guessing.
6. **Trace.**
   - Pass 2's trace is expanded to one entry per input frame.
   - Frames outside the window are `FrameTrace(time:, hip/knee/ankle raw keypoints, smoothed* nil, isHole false, phase .standing, repIndex nil, isTrimmed true)`.
   - Add `FrameTrace.isTrimmed: Bool = false` (default in the init, so existing call sites are unaffected).
   - Add `AnalysisTrace.analysisWindow: ClosedRange<TimeInterval>?`, nil for the whole clip.
   - `keyFrames()` must skip trimmed frames when picking the `.standing` key frame.
   - Check that `OverlayTimelineBuilder`, `OverlayTimeline` and `OverlayCanvas` (SquatUI) do not treat a trimmed frame as a measurement. This is review-level work, and a SquatUI change only if it turns out to matter.
7. **Config.** Add `trimToSquats: Bool = true` and `trimPadding: TimeInterval = 5`. The bool allows the A/B comparisons in the fixture check and a clean "identical to untrimmed" test. Both need entries in `DiagnosticsFile`'s table and in `HistoryEntry`'s coder with defaults for old entries.
8. **Pipeline version.** `PipelineVersion.current = 2`, with a doc line explaining why.
9. **Debug output.**
   - `summary.txt`, directly after the `frames:` line: `analysis window: 85.20-99.60s (trimmed, whole clip 0.00-143.10s)` or `analysis window: whole clip`.
   - frames.csv gets a `trimmed` column inserted before `chosen_track`.
   - Update the CLAUDE.md and CLI help text that describe the header.
10. **Known limitation: pass 1 can mislead the window.** Pass 1 still uses the whole-clip baseline (median of the highest 20% of hip Y). If the standing height drifts over a long clip, pass 1 can find spurious reps and widen the window, or miss the rep.
    - IMG_7327's 8.39 s duration is probably this effect.
    - Pass 2 repairs the baseline only if the window ends up tighter.
    - Optional hardening: iterate window to pass to window until the window stops changing (max 3 rounds). I recommend not doing this up front. Measure IMG_7327 first and add it only if needed.
11. **Two sets far apart give one window.** It spans the whole gap and includes the standing or walking time between the sets. This contradicts the user's "nothing else" in spirit (see Decisions).

## Tasks (tester first, then engineer, then reviewer)

### T1. Tests for the present-frame denominators and window-free behaviour (owner: tester)

Files:
- New `Packages/SquatCore/Tests/SquatCoreTests/PresentFrameCoverageTests.swift`
- Helper added to `Support/SyntheticSquat.swift`: a function that places `frames()` into a longer timeline of absent frames, `PoseFrame(time:, keypoints: [:])`. Signature suggestion: `embedded(in:duration:offset:fps:)`.

Tests, all red against today's code and runnable with `trimToSquats = false` once T3 adds it. Until then they run on defaults and are written with the new denominator in mind:
- **Coverage on present frames.**
  - A clip with the person present for 14% of frames, full leg coverage, one 0.3-depth rep: the side is non-nil and there is no `insufficientData`.
  - Today this returns `insufficientData`, so it is red.
- **Mean confidence on present frames.** The same clip at confidence 0.9 has no `lowOverallConfidence`. The same clip at confidence 0.4 still has it.
- **Guard.** Fewer than `minFrames` present frames out of 4000 gives `insufficientData` and `sideUsed == nil`.
- **Low-confidence present frames still count as present.** Present for 50% of frames with the leg invalid half the time: coverage is 0.5, below 0.6, so `insufficientData`.

Device: no.

### T2. Tests for trimming, window, truncation and trace (owner: tester)

Files: new `Packages/SquatCore/Tests/SquatCoreTests/TrimToSquatsTests.swift`, plus edits to `TraceTests.swift` for the header and entry-count assertions. Config and codec tests live in T3's files.

Tests, all red until T3:
- **Long clip, person mostly absent.**
  - 140 s at 30 fps. The person is present only from 80 to 100 s: a 6 s hold, a 3 s rep at depth 0.3, then a hold.
  - Expect exactly 1 rep, `.pass`, `bottomTime` within a frame of 86 + 1.5 s, and `sideUsed != nil`.
  - `trace.analysisWindow` is about `[rep start - 5, rep end + 5]` within one frame.
  - Every frame outside the window has `isTrimmed == true`, `phase == .standing`, `repIndex == nil` and `smoothedHipY == nil`. Frames inside it have `isTrimmed == false`.
- **Person present and idle for a long time.**
  - Present for the whole 140 s, standing for 60 s, one rep, then 60 s of standing.
  - Same assertions on the window and the trimmed flags.
  - The rep time and verdict equal those from the same frames with `trimToSquats = false`.
- **Two sets far apart.**
  - Set A has 2 reps at about 10 s. Set B has 2 reps at about 110 s.
  - Expect 4 reps in order, `bottomTime` matching `truth` within a frame.
  - The window equals `[A.first.start - 5, B.last.end + 5]`.
  - Frames between the sets are NOT trimmed (single window). If the user picks the other option in decision 1, this test changes.
- **Rep near the clip start.**
  - The rep begins about 1 s in, so the window start would be negative.
  - `analysisWindow.lowerBound == frames[0].time`, so the window is clamped.
  - Frame 0 has `isTrimmed == false`.
  - The verdict equals the untrimmed analysis, so there is no false truncation.
  - A fail-depth rep (-0.3), complete and 1 s from the start, stays `.fail` and never turns `.uncertain` because of the trim.
- **A really truncated rep still behaves as today.** Use `window = 0.9...end` to cut the first descent. A fail-depth rep is `.uncertain`; a sustained-pass rep stays `.pass`. Identical to the untrimmed result.
- **Window widening.** Run the core with a synthetic where pass 2 hits a trimmed edge, by injecting a segment through the internal `analyzeSlice` seam. Assert the window is widened to the clip edge and that pass 2 runs at most twice. An internal-only test is fine here.
- **Pass 1 finds no reps.**
  - 30 s of standing with sway: `reps` is empty, `analysisWindow == nil`, and nothing is trimmed.
  - The result equals the `trimToSquats = false` result.
- **Whole-clip squatter.** 3 reps with 1 s holds. The result, the warnings and the full trace are `==` to the `trimToSquats = false` run. No frame is trimmed and `analysisWindow == nil`.
- **Trace length.**
  - `trace.frames.count` equals the sorted, de-duplicated input count in every scenario above.
  - Also check unsorted input with duplicate timestamps.
  - Also check an `insufficientData` bail-out.
- **keyFrames.**
  - No key frame has `isTrimmed`.
  - The `.standing` key frame is the last non-hole, non-trimmed frame before the first rep.
  - It is absent if the first rep starts at the first window frame.
- **trimPadding.**
  - `trimPadding = 0` gives a window equal to the rep span exactly.
  - `trimPadding = 1` and `trimPadding = 8` shift the window edges accordingly.
  - `trimToSquats = false` gives `analysisWindow == nil` with nothing trimmed.

Device: no.

### T3. Core implementation (owner: cv-engineer)

Files:
- `Packages/SquatCore/Sources/SquatCore/SquatAnalyzer.swift`
- `Packages/SquatCore/Sources/SquatCore/Segmentation.swift` (two truncation flags, computed `truncated`)
- `Packages/SquatCore/Sources/SquatCore/AnalysisTrace.swift` (`isTrimmed`, `analysisWindow`, `keyFrames` rule, expansion helper)
- The `Configuration` doc comments
- `Packages/SquatPipeline/Sources/SquatPipeline/DiagnosticsFile.swift` (config table)
- `Packages/SquatPipeline/Sources/SquatPipeline/PipelineVersion.swift` (= 2)
- `Packages/SquatUI/Sources/SquatUI/History/HistoryEntry.swift` (coder for the two new fields; this is codec only, no copy)
- The matching codec tests: round trip, and an old payload without the keys decodes to the defaults.

Acceptance:
- All T1 and T2 tests pass.
- `swift test --package-path Packages/SquatCore`, `--package-path Packages/SquatPipeline` and `--package-path Packages/SquatUI` are all green.
- Existing tests are unchanged except those that assert the csv header or `PipelineVersion`. All pre-existing SquatCore tests pass with the default config, because the whole-clip cases must be identical.
- The analyzer stays pure (the `SquatCorePurityTests` still pass), and the update of the doc comment on the depth rule and the "Limitation" paragraph at the top of `SquatAnalyzer` is part of this task.

Device: no.

### T4. Debug output, docs and the real-clip check (owner: cv-engineer; ui-engineer only if `Copy` needs a "no reps" wording change, see push-back 2)

Files:
- `Packages/SquatPipeline/Sources/SquatPipeline/DebugWriter.swift` (csv `trimmed` column before `chosen_track`; the `analysis window:` line in `summary.txt`)
- `Packages/SquatPipeline/Sources/squat-cli/CLI.swift` (help text)
- `CLAUDE.md` (depth-rule paragraph and the `--debug` bullets)
- Tests in `Packages/SquatPipeline/Tests/SquatPipelineTests`:
  - csv header test
  - summary line test, both variants
  - a local-only IMG_7327 test (below)

IMG_7327 check:
- Put it in SquatPipelineTests. Use `.enabled(if:)` on the file existing at `$SQUAT_IMG7327` or `~/Downloads/IMG_7327.MOV`. It is skipped when absent and never in CI.
- It runs `PosePipeline` with `.track(0)`.
- Expect exactly 1 rep, no `insufficientData`, `bottomTime` in 88.5-90.5 s, angle under 80 degrees, and `trace.analysisWindow` of about 80-100 s.
- Do not assert the verdict or the duration until the user confirms the truth. The 8.39 s duration looks wrong for one squat, so the test should fail loudly, not pin it, if duration is above about 6 s.
- No new labelled fixture JSON: the harness has no track choice.

Acceptance:
- `squat-cli --debug --track 0 ~/Downloads/IMG_7327.MOV` writes the summary line and a csv with `trimmed` flags, with the same row count as frames.
- Fixture regression: `squat-cli --fixtures --strict`.

Device: not needed.

## How to check that no verdict gets worse

1. Before T3, on `main`, save a baseline in the scratchpad. Use `--fixtures --strict` for the 5 clips, plus `squat-cli --json Fixtures/videos/<clip>.mov` for each, and `--debug` for the 2 soft misses.
2. After T3, repeat the same commands on the branch and diff.
3. Per rep, the allowed changes are: unchanged, or uncertain to the labelled verdict.
4. Not allowed:
   - pass to fail, or fail to pass
   - a definite verdict to uncertain
   - a changed rep count
   - a new or lost warning
   - `bottomTime` moving more than one frame
5. Also run with `trimToSquats = false` to isolate the denominator change from the trim.
6. The expected result is 5 passed and 2 soft misses (as today), or better. Any worse clip blocks the merge.
7. Clips where the person is present throughout are expected to be byte-identical when the window covers the whole clip, since pass 1 is returned as is.

## Decisions for the user

1. **One window or one per set?**
   - The plan is a single contiguous window, so a long gap between two far-apart sets is still analysed.
   - The alternative is a window per cluster of reps, with a separate baseline, thigh and side for each. That is closer to "nothing else" but is a bigger change to the trace and the baseline logic.
   - Recommended default: a single window now, per-cluster later if real clips need it.
2. **Behaviour change for a person who is present only briefly with no squats.**
   - Today this is `insufficientData`; with the new denominator it is "no reps".
   - Recommended default: accept the new behaviour (`insufficientData` only when fewer than `minFrames` frames are present).
3. **Window rounds.**
   - Recommended default: two passes only. Add iterating to a stable window (max 3 rounds) only if IMG_7327 still shows a wrong duration.
4. **Switches.**
   - Recommended default: add `trimToSquats` (default true) and `trimPadding` (5 s). The bool exists for A/B checks and tests; set it false in no app code path.
5. **Truncation at the trim edge.**
   - Recommended default: widen the window to the clip edge and re-run once (the plan above).
   - Alternative: treat it as truncated, which gives `uncertain` for a non-pass rep.
6. **IMG_7327 ground truth.**
   - Please say what the verdict of the rep at about 1:30 should be (pass, fail or borderline). This sets the final assertion in T4.
7. **frames.csv column position.**
   - Recommended default: insert `trimmed` before `chosen_track` so "ends with chosen_track" stays true. This does change the column index for anything parsing the csv by position.

Nothing here is hard to reverse (no on-disk format that cannot be migrated: old history entries decode with defaults and are re-measured by the version bump). The only item that needs the user's sign-off before work starts is decision 1, because it fixes the shape of the trace.

Relevant files:
- Packages/SquatCore/Sources/SquatCore/SquatAnalyzer.swift
- Packages/SquatCore/Sources/SquatCore/Segmentation.swift
- Packages/SquatCore/Sources/SquatCore/AnalysisTrace.swift
- Packages/SquatCore/Tests/SquatCoreTests/Support/SyntheticSquat.swift
- Packages/SquatPipeline/Sources/SquatPipeline/DebugWriter.swift
- Packages/SquatPipeline/Sources/SquatPipeline/PipelineVersion.swift
- Packages/SquatPipeline/Sources/SquatPipeline/DiagnosticsFile.swift
- Packages/SquatPipeline/Sources/SquatPipeline/SubjectScoring.swift
- Packages/SquatUI/Sources/SquatUI/History/HistoryEntry.swift

## User decisions (binding; they override the plan above where they differ)
1. **A window per set**, not one window. A "set" is a cluster of pass-1 kept reps whose padded spans
   `[seg.start - trimPadding, seg.end + trimPadding]` overlap (or touch); each cluster's window is the union of its
   padded spans, clamped to the clip. Frames between clusters (and before the first / after the last) are trimmed.
   - Each cluster is analysed as its own slice (own baseline, thigh, side, gates). Results are concatenated in time
     order; `repIndex` in the trace is the index into the combined rep list.
   - `AnalysisResult.sideUsed` = the side of the cluster with the most kept reps; ties go to the earliest cluster.
   - Warnings = union over clusters, deduplicated, in order of first appearance (cluster order, then the existing
     order within a cluster).
   - `AnalysisTrace.analysisWindow` becomes `analysisWindows: [ClosedRange<TimeInterval>]` (empty = whole clip, not
     trimmed). The debug summary line lists every window: `analysis windows: 3.10-21.40s, 101.20-118.00s (trimmed,
     whole clip 0.00-143.10s)` or `analysis windows: whole clip`.
   - Truncation at a trim edge: widen that edge to the cluster's territory bound (the end of the previous cluster's
     window, or the start of the next one's, or the clip edge) and re-run that cluster once.
   - If there is exactly one cluster and its window covers every frame, return pass 1 unchanged (whole-clip squatter
     is identical to today).
   - The "two sets far apart" test therefore expects two windows and the gap trimmed, with each set's reps and
     verdicts equal to analysing that set alone.
2. Brief presence with no squats becomes "no reps" (recommended default accepted).
3. Two passes only (no iteration) unless IMG_7327 shows a wrong duration.
4. `trimToSquats` (true) and `trimPadding` (5 s) config switches, as recommended.
5. Truncation: widen and re-run once, as above.
6. IMG_7327 ground truth: the user is not sure of the verdict. Assert only: exactly 1 rep, bottom in 88.5-90.5 s,
   no insufficientData, one analysis window around the rep. Do not assert the verdict.
7. `trimmed` column inserted before `chosen_track` in frames.csv.
