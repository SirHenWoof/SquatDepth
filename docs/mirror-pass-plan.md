# Plan: mirror pass with plain-confirmed fails (branch feature/mirror-pass)

Read-only. I read PosePipeline, VisionPoseProvider, PipelineVersion, CandidateSetCodec, DiagnosticsFile, SubjectScoring, SubjectTracking, AnalysisResult, ResultsFormatter, OverlayTimelineBuilder, the FixtureHarness label types, and the experiment's `Control.swift` mirror mapping. I did not read `Copy.swift`, `HistoryStore` (beyond grep hits), the `squat-cli` fixtures code or `DebugWriter`; I only grepped for what they contain. Wherever this plan says "verify", it is an inference from a grep or from a file I did not open.

## Findings that shape the design

1. **The overlay builder re-runs the analyzer and compares.** `OverlayTimelineBuilder.build` recomputes `analyzeWithTrace` and returns `.mismatch`, which draws no overlay, if the result differs from `session.report.analysis`. If reconciliation lives only in `PosePipeline.makeReport`, every mirrored clip with a downgraded rep would lose its overlay. So there must be one shared "analyze with reconciliation" function. `makeReport`, both `debugReport` variants, `DiagnosticsFile.debugReport` and the overlay builder must all call it.
2. **Reconciliation needs the plain pass at re-run time.** History re-measures from stored candidates when `PipelineVersion` changes. The picker's `report(from:selection:choice:)` and `.squatdiag` replay re-analyze stored candidates for any track. If the plain pass is dropped, none of them can confirm a fail. If we keep the plain detections as a companion on the stored set, all of them stay pure and deterministic. The cost is roughly 2x candidate bytes, and only for clips where mirrored won.
3. **Matching the same person across passes.** Linking the plain pass separately and matching tracks would be fragile, because the plain pass fragments exactly where it is weak. Instead, build "plain shadow frames". For each frame, take the plain detection nearest the chosen track's anchor, within the aspect-corrected `pointTolerance` (0.1) that `.point` resolution already uses. Then run the same analyzer on those frames. Frames where the chosen track has no anchor get an empty plain frame, which is conservative. This needs no plain tracking and works for any picked track.
4. **Overlay and picker coordinates.** Because the chosen set is already mapped back to the original orientation, picker outlines, thumbnails and the overlay are unchanged.
5. **Only the Vision call changes.** `VideoProcessor` already delivers upright frames, so `.upMirrored` is a pure horizontal flip of an upright buffer. Portrait and rotated sources are handled upstream of Vision.

## Pushback and refinements on the rule

- **Fail confirmation.** I do not recommend an "at least N plain frames" rule. A plain-pass `.fail` verdict is already gated by the analyzer's holes, valid-fraction and confidence checks, and it requires d <= -`depthBand` on qualifying frames. So "plain pass also says `.fail` for the matching rep" is the safe condition, and a frame count would add nothing.
- **Matching reps.** Match by closest `bottomTime` within max(0.5 s, 0.25 x rep duration). A plain `.pass` or `.uncertain` for the matching rep, or no match at all, turns the mirrored `.fail` into `.uncertain` with the new reason. Mirrored `.pass` and `.uncertain` reps are kept as they are.
- **Known limit.** IMG_7330-style hidden hips can make plain also say fail. Then the fail stands. This is a limit of any detector.
- **Pass choice needs a margin and a status guard.** Pure "higher coverage, tie to plain" risks flipping 5296, where the mirrored pass has "more holes". Rule:
  1. `passScore` = `validCoverage` of the lifter track: the auto-chosen track, else the top-squatMotion pickable track with squatMotion >= `minSquatMotion`, else 0.
  2. Mirrored wins only if its `passScore` exceeds plain's by a margin (default 0.10).
  3. Mirrored must not turn a plain `.chosen` selection into `.ambiguous` or `.none`, because a mirrored phantom person would break a single-person clip.
  4. Everything else goes to plain.
  
  The 0.10 margin is a tunable constant and should be validated in T5 against the logged per-pass numbers. I could not see 5296's mirrored coverage, only "more holes".

## Tasks (tests listed before implementation within each)

### T1. Mirror mapping and dual Vision request (cv-engineer; tester writes tests first). Runs in parallel with T2.

Files:
- `Packages/SquatPipeline/Sources/SquatPipeline/VisionPoseProvider.swift`
- new `Packages/SquatPipeline/Sources/SquatPipeline/MirrorMapping.swift`
- new `Packages/SquatPipeline/Tests/SquatPipelineTests/MirrorMappingTests.swift`

Work:
- A pure `unmirror` on `VisionPerson` and on `[SquatCore.Joint: Keypoint]`: x -> 1-x, y unchanged, confidence unchanged, left/right swapped, with the same 0.1 confidence floor.
- A provider call `detectCandidatePair(in:)` that returns (plain, mirrored). It uses a second `VNImageRequestHandler` with `orientation: .upMirrored` on the same pixel buffer, one request and handler each, never reused.
- Allow the two requests to run concurrently if that measures faster.

Tests:
- Round trip: `unmirror(unmirror(p)) == p` for the coordinates, with left/right swapped back.
- Left/right swap for every paired joint, and `neck`/`nose` unchanged except x.
- x = 0.3 maps to 0.7, y is preserved, and a confidence below the floor is dropped.
- Aspect ratio is not touched.
- A portrait-shaped and a landscape-shaped scripted `VisionPerson` both map identically, because only the normalized x is flipped.
- macOS fixture test, skipped when `Fixtures/videos` is absent. It takes one real frame and compares `.upMirrored` + unmirror against the experiment's CIImage-flip + unmirror, with joint positions within about 0.02. This is the empirical check that Vision returns results in the oriented space. A double flip would show up here. Also run it on a rotated-source fixture clip to confirm the mapping holds there.

### T2. Hidden-hip reconciliation in SquatCore (cv-engineer; tests first). Runs in parallel with T1.

Files:
- `Packages/SquatCore/Sources/SquatCore/AnalysisResult.swift` (additive, defaulted `RepResult` field)
- new `Packages/SquatCore/Sources/SquatCore/PlainConfirmation.swift`
- tests under `Packages/SquatCore/Tests/SquatCoreTests/`

Work:
- Add `RepResult.uncertaintyReason: RepUncertaintyReason? = nil`, with a new enum `RepUncertaintyReason { case hipMayBeHidden }`. The existing init gains a defaulted parameter, so every call site and the analyzer are unaffected.
- Add the pure `PlainConfirmation.reconcile(chosen: AnalysisResult, plain: AnalysisResult) -> AnalysisResult`, using the rule above.

Tests:
- Mirrored fail, plain fail at about the same bottom: stays `.fail`.
- Mirrored fail, plain pass: `.uncertain` with `hipMayBeHidden`.
- Mirrored fail, plain uncertain or no matching rep: `.uncertain` with `hipMayBeHidden`.
- Mirrored pass is kept even when plain says fail.
- Mirrored uncertain is untouched, and its existing reason is not overwritten.
- Warnings, `sideUsed`, `depthTime` and the other fields are preserved.
- Match tolerance edges: exactly at and just over the limit.
- Two reps near each other each match their own closest plain rep.
- Empty plain result.

### T3. Pipeline integration (cv-engineer; depends on T1 and T2). Needs the user's decisions on the storage format.

Files:
- `Packages/SquatPipeline/Sources/SquatPipeline/SubjectTracking.swift` (`CandidateSet`)
- `Packages/SquatPipeline/Sources/SquatPipeline/CandidateSetCodec.swift`
- `Packages/SquatPipeline/Sources/SquatPipeline/DiagnosticsFile.swift`
- `Packages/SquatPipeline/Sources/SquatPipeline/PosePipeline.swift`
- `Packages/SquatPipeline/Sources/SquatPipeline/PipelineVersion.swift`
- new `Packages/SquatPipeline/Sources/SquatPipeline/PassChooser.swift`
- new `Packages/SquatPipeline/Sources/SquatPipeline/PlainShadow.swift`
- `Packages/SquatUI/Sources/SquatUI/Overlay/OverlayTimelineBuilder.swift` (call the shared function)
- `Packages/SquatUI/Sources/SquatUI/History/DiagnosticsExport.swift` (verify only)

Work:
- `CandidateSet` gains `pass: DetectionPass` (`.plain` by default, or `.mirrored`) and `plainCandidates: [[PersonDetection]]?`, which is non-nil only when the pass is `.mirrored`. It shares `times`.
- `CandidateSetCodec` goes to v2: an optional trailing section holding the pass flag and the companion. v1 data decodes as plain. The `.squatdiag` container version stays at 1. Add an optional `pass` field to the diagnostics JSON metadata, using `decodeIfPresent`.
- `detectCandidates` gains an optional `mirroredSource`. Vision's default runs both passes per frame. An injected `candidateSource` with no `mirroredSource` runs plain only, so every existing test behaves as today.
- `PassChooser` links and scores both sets, applies the margin and status rule above, and returns the chosen `CandidateSet`, with the companion attached when mirrored wins. The unchosen mirrored set is discarded. `detectCandidates` returns this chosen set, so downstream code is unchanged.
- One public `PosePipeline.analyze(frames:set:analyzer:)` that returns the analysis and trace, and applies `PlainConfirmation` via the plain shadow frames when `set.pass == .mirrored`. Route `makeReport`, both `debugReport` overloads, `report(from:selection:...)` and the overlay builder through it.
- Bump `PipelineVersion` to 3, with a note in its comment.

Tests:
- Scripted sources where plain sees the lifter in 19% of frames and mirrored in 100%: the mirrored set is chosen and `pass == .mirrored`.
- Equal coverage goes to plain.
- A mirrored lead below the margin goes to plain.
- Plain `.chosen` with mirrored `.ambiguous` goes to plain.
- A clip with no mirror source is byte-identical to today: reports are equal, and `CandidateSetCodec` v2 output for a plain set carries no companion.
- The picker (`pickableTracks`, `pickerFrame`) on a mirrored set uses only the chosen pass's tracks.
- `report(from:selection:choice:)` on a mirrored set for a picked non-auto track reconciles that track, using the companion.
- Codec: v2 round trip with and without a companion; v1 data still decodes as plain; truncated and corrupt v2 data throws and never traps.
- `.squatdiag` round trip keeps the pass and the companion, and replay equals the live report.
- The overlay builder returns `.ready`, not `.mismatch`, when a rep was reconciled.
- A mirrored-only fail in a scripted clip becomes `.uncertain` with `hipMayBeHidden`, and a mirrored pass stays `.pass`.

### T4. Copy and presentation (ui-engineer; depends on T2's type only, so it runs in parallel with T3).

Files:
- `Packages/SquatUI/Sources/SquatUI/Presentation/Copy.swift`
- `Packages/SquatUI/Sources/SquatUI/Presentation/ResultsFormatter.swift`
- tests: `ResultsFormatterTests` and the copy-lint test

Work:
- Add `Copy.reasonHipMayBeHidden`, for example "Your hip may have been hidden at the bottom of this rep, so it couldn't be confirmed. Try filming from the other side or further back." Copy-lint must pass.
- In `ResultsFormatter.row`, for an uncertain rep with `uncertaintyReason == .hipMayBeHidden`, use this text instead of the missing-data / low-confidence / near-knee-line reasons.
- The text goes in the existing `reason` slot, so the VoiceOver order stays: verdict, view caveat, reason.

Tests:
- A reconciled rep shows the new reason.
- The reason takes precedence over the other three.
- A normal uncertain rep is unchanged.
- The front-view caveat still appears alongside.
- The accessibility string order is unchanged.
- Summary counts treat the rep as uncertain.

### T5. Fixture regression, timing and docs (cv-engineer, with the tester; depends on T3 and T4).

Files:
- `Packages/SquatPipeline/Sources/squat-cli/CLI.swift`
- `Packages/SquatPipeline/Sources/squat-cli/Fixtures.swift`
- `Packages/SquatPipeline/Sources/SquatPipeline/DebugWriter.swift`
- new `Packages/SquatPipeline/Tests/SquatPipelineTests/MirrorPassFixtureTests.swift`
- CLAUDE.md and the docs (only with the user's approval)

Work:
- CLI flag `--passes plain|auto`, default auto. It gives the baseline and the escape hatch.
- Add a `pass: mirrored` line, and a `pass` key in JSON, only when mirrored was chosen. Plain output stays byte-identical.
- `--debug` `summary.txt` gets per-pass score lines (coverage, status, margin decision), and the reconciled reps are marked.
- The fixtures table gets a pass column.

How the acceptance bar is checked:
1. **Before any change, on this branch:** run `squat-cli --fixtures --json` and save it to the scratchpad as the baseline.
2. **After:** run `swift run --package-path Packages/SquatPipeline squat-cli --fixtures --strict`, and diff per clip against the baseline. No clip may regress. No-mirror-needed clips must be byte-identical.
3. **New fixture test** (skips when the videos are absent, since they are local-only):
   - 5296 stays pass, and plain is chosen, shown by the per-pass score lines.
   - 5569 stays pass.
   - 5643 becomes pass, with `pass == .mirrored`.
   - 7330 is uncertain with `hipMayBeHidden`.
   - 7510 is `.fail` or `.uncertain`, either of which is accepted against its uncertain label.
   - 7327 with `--track 0` has a rep with bottom time 89.4 s +/- 0.3, and its verdict is not `.fail`. The label format cannot say "not fail", so this is asserted in the test.
4. **Timing:** run `squat-cli --timing` with `--passes plain` and with auto on 5643 and 7330. Record the vision-stage ratio (expected about 2x), total, frames/s and peak footprint (the candidate accumulators double). Also run `swift test` on all three packages, with `--no-parallel` if needed.

## Parallelism

T1 and T2 run in parallel. T4 can start as soon as T2's type exists, in parallel with T3. T5 comes last.

## Device-only checks (add to the device list)

- Phone Vision time per frame with two requests, sequential versus concurrent. Check the real-time ratio, thermals and memory on a 2-5 minute clip. Check whether the Neural Engine contends when both run at once.
- Peak memory of the two accumulators on long clips, and progress still reaching 100%.
- Mirror pass on real HEVC and HDR sources, portrait, and the front camera, which is already mirrored by the capture path. Confirm the unmirror is correct on recorded clips.
- Pick a person on a mirrored clip, and confirm the outlines line up and the verdict reconciles.
- History: after the version bump, entries re-measure from stored candidates, including old v1 data. Storage size is larger for mirrored clips.
- Diagnostics export and replay from a phone-recorded mirrored clip.
- The `hipMayBeHidden` row text at the largest Dynamic Type, and VoiceOver reading order.

## Decisions for the user (hard to reverse, each with a recommended default)

1. **On-disk format.** `CandidateSetCodec` v2 with an optional companion section. Older builds cannot read v2 files; they get `unsupportedVersion`. Recommended: do it, since history and diagnostics are on-device only. The alternative is to store nothing extra and downgrade every mirrored fail to uncertain. That is simpler, but it loses true fails on mirrored clips.
2. **Public SquatCore API.** `RepResult.uncertaintyReason` and `RepUncertaintyReason` are additive. Recommended: yes, rather than a pipeline-only side channel, because the formatter needs it per rep.
3. **Where the reason shows.** It replaces the uncertain row's reason text, rather than adding a second line. Recommended: replace.
4. **Pass-choice constants.** Margin 0.10, plus the rule that mirrored cannot turn a plain `.chosen` into `.ambiguous` or `.none`. Recommended: ship the defaults, then tune them in T5 from the logged per-pass numbers. These are easy to change later.
5. **CLI output.** The `pass` line and JSON key appear only for mirrored clips, so plain output stays byte-identical. Recommended: yes.
6. **Cost.** About 2x Vision time, always, because the pass decision needs the whole clip. Recommended: accept it and measure it in T5. A "skip the mirror when plain coverage is already high" shortcut cannot work in a single streaming decode, so it is out of scope.
7. **Live framing guide.** `LiveFramingPipeline` stays plain-only. Recommended: leave it.

## Key files

- `Packages/SquatPipeline/Sources/SquatPipeline/PosePipeline.swift`
- `Packages/SquatPipeline/Sources/SquatPipeline/VisionPoseProvider.swift`
- `Packages/SquatPipeline/Sources/SquatPipeline/CandidateSetCodec.swift`
- `Packages/SquatPipeline/Sources/SquatPipeline/DiagnosticsFile.swift`
- `Packages/SquatPipeline/Sources/SquatPipeline/SubjectTracking.swift`
- `Packages/SquatPipeline/Sources/SquatPipeline/PipelineVersion.swift`
- `Packages/SquatCore/Sources/SquatCore/AnalysisResult.swift`
- `Packages/SquatUI/Sources/SquatUI/Overlay/OverlayTimelineBuilder.swift`
- `Packages/SquatUI/Sources/SquatUI/Presentation/ResultsFormatter.swift`
- `../SquatDepth-wt/exp-pose/Packages/SquatPipeline/Sources/pose-exp/Control.swift` (experiment mirror mapping)

## User decisions (binding)
- Both passes: Vision runs plain and mirrored on every frame; the chosen pass is picked per whole clip; a mirrored
  `.fail` stands only if the plain pass confirms it (else `.uncertain`, `hipMayBeHidden`). The user explicitly chose
  this over "flipped only" after seeing that flipped-only loses 5296 and cannot confirm fails.
- Storage: `CandidateSetCodec` v2 with the plain companion stored for mirrored clips (needed so history re-measure,
  re-pick and `.squatdiag` replay reconcile the same way). The user accepted "stores both passes for flipped clips".
- Cost: always ~2x Vision time in stage 1; measure in T5 and add the phone check to the device list.
- All other recommended defaults: SquatCore `RepResult.uncertaintyReason`; the reason replaces the uncertain row's
  reason text; margin 0.10 plus the no-`.chosen`-to-ambiguous rule (tune in T5 from logged numbers); CLI `pass` line
  and key only for mirrored clips; live framing guide stays plain-only.


## T6. Same-person pass scoring (cv-engineer; tests first). Added after T5, from the user's device test.
Finding: on IMG_7327 (three people, both passes `.ambiguous`) `passScore` compared different people. Plain's
strongest squatter is the lifter (track 0, coverage 0.55); mirrored's is the other person (track 1, 0.61), so the lead
was +0.06 and plain was kept. The lifter's own mirrored track (mirrored track 0) has coverage 0.92 and sees the hip in
155 of 156 frames during the descent at 84.4-89.6 s, where plain sees it in 27. The user approved the fix.

Rule (replaces "score each pass on its own lifter"):
- Base person: the plain pass's lifter (`PassChooser.lifter`, unchanged). If plain has none, the base is the
  mirrored lifter and the counterpart is searched in plain. If neither pass has a lifter, both scores are 0 (plain).
- Counterpart: the track in the other pass with the most frames whose anchor (same anchor rule as linking, mirrored
  anchors already unmirrored) lies within `SubjectSelection.Config.pointTolerance`, aspect-corrected, of the base's
  anchor on the same frame index. Ties go to the lower id. No co-located frame means no counterpart, score 0.
- Scores: plain coverage = validCoverage of the plain-side person, mirrored coverage = validCoverage of the
  mirrored-side person. `PassScore.lifter` records each side's track id. Margin 0.10, tolerance and the status guard
  are unchanged. Pure, in `PassChooser`; needs the image aspect ratio (the candidate set's own).
- `--debug` summary keeps its pass lines; the mirrored line's `lifter track N` is the counterpart, and a line
  `pass match: plain track A <-> mirrored track B (F co-located frames)` follows them when both passes ran.

Tests (tester, first): synthetic selections where each pass's strongest squatter is a different person but the
same person's coverage leads by > margin in mirrored (mirrored chosen) and by < margin (plain kept); no plain lifter
(mirrored lifter is the base); no counterpart (score 0, plain); tie on co-located frames (lower id); the status guard
still blocks `.chosen` to ambiguous. Fixture tests: IMG_7327 auto chooses mirrored, and with `--track` = the
lifter's mirrored id the rep near 89.4 s is not a fail and >= 90% of frames in 84.4-89.6 s have the hip; the five
committed fixture clips keep their pass choice and verdicts exactly (5296/5569/5643 plain, 7330/7510 mirrored, the
same table as the baseline). Update CLAUDE.md's pass-choice wording. Any `PipelineVersion` bump: not needed if only
the choice changes (history re-measures from stored candidates, which already record the pass).
