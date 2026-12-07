# SquatDepth

iOS 18+ app (SwiftUI, Swift 6 concurrency) that analyzes squat depth from a phone video, fully on-device (no network, no accounts). User records/imports a set; the app detects each rep, measures depth, and shows results with a skeleton/depth-line overlay.

Bundle ID: `com.fradin.SquatDepth` (confirm before signing). Camera angle assumed side or 45°; front views are warned about.

## Architecture
- `Packages/SquatCore` (pure Swift, no UIKit/AVFoundation/Vision, unit-testable with `swift test`):
  - `PoseProvider` protocol (frame in, keypoints + confidence out) so models are swappable.
  - `SquatAnalyzer`: keypoint time series in, reps + metrics out. Smooths hip-Y, segments descent/bottom/ascent, depth = hip below top of knee, hip-knee-ankle angle at bottom, confidence score; occlusion, or low confidence on a non-pass basis => `uncertain`, never a guess. Camera-angle check. Knee-bend rule: reps whose min hip-knee-ankle angle is > `maxRepKneeAngleDegrees` (120, legs-straight bobs) are not reported. Depth rule (depth ever below, sustained): a rep passes if, anywhere in the rep, the hip stays below the knee line (d >= `depthBand`) on consecutive real-measurement frames (not holes, raw hip and knee valid) for >= `minDepthHoldFrames` (3) and >= `minDepthHoldSeconds` (0.1 s); fails if the largest d over qualifying frames <= -`depthBand`; else uncertain; `RepResult.depthTime` is the decisive frame (nil when no frame qualifies), and all existing gates still force uncertain, except that a rep cut off at the clip start/end (`truncated`) keeps a sustained pass (a seen dip is depth) and only forces uncertain on a fail/uncertain basis; the same holds for the rep-confidence gate (`minRepConfidence`), while holes, measurability and valid fraction gate every verdict.
  - `FrontViewRule` (per-frame front-view test shared with the live guide), `FramingAssessor` (one frame: head/feet/sides, distance, facing, other person, visibility, tilt) and `FramingGuide` (1 s share smoothing, 3 s standing height, raise/clear/min-display/ready timers).
  - `RepResult`: depth pass/fail/uncertain, min hip-knee angle, bottom timestamp, duration, confidence, `depthTime` (decisive depth frame, may differ from the bottom).
- `Packages/SquatPipeline` (depends on SquatCore; iOS 18 + macOS 15, so it builds and tests with `swift test` without a simulator):
  - `VisionPoseProvider` (VNDetectHumanBodyPoseRequest; Vision coords are already bottom-left, y-up).
  - `VideoProcessor` (AVAssetReader, orientation normalized, downsampled to ~1280px, ~30 fps cap by timestamp, streaming, progress, cancellation).
  - Fixture harness library and the `squat-cli` macOS executable (`swift run squat-cli <video>`).
  - Live/recording (`Capture/`, M5): `UprightDownscaler`, `LiveFrameGate`, `LiveFramingPipeline` (640 px, newest-only framing observations), `ClipWriter` (HEVC video-only .mov, ~10 Mbps, accepted/dropped/stopped), `RecordingLimits` (5 min, 4:30 warning, 2 s minimum, 600 MB reserve), `CaptureSessionController` (iOS-only AVCaptureSession; 1080p 420v 30 fps, HDR/stabilization/Center Stage off, no audio) plus pure helpers (format choice, rotation, event mapping, `ClipTimeline`).
  - Person picking: `SubjectSelection.pickableTracks()` (eligible or squatting tracks, top 6 by score, left to right), `pickerFrame(for:in:config:)` (the frame with the most pickable people; among those, frames inside the deepest down-up window of the top-squatMotion pickable track when it has squatMotion >= `minSquatMotion`, else nearest the clip midpoint; `PickerFrame.basis` records which; pass the same config as to `pickableTracks`), and `PosePipeline.report(from:selection:choice:analyzer:)` re-runs a chosen track on the stored candidates without re-linking.
  - Fixtures: videos are local-only and gitignored (`Fixtures/videos/`); labels (`Fixtures/labels/*.json`) and `Fixtures/manifest.json` (name, size, SHA-256) are committed.
- `Packages/SquatUI` (iOS 18 + macOS 15, swift-tools 6.0; `swift test` without a simulator): all SwiftUI and app logic.
  - Model: `Phase` (incl. `.choosingPerson(session, returnTo:)`) + pure `PhaseReducer`, `AnalysisSession`, `AnalysisFailure` + `FailureMapping`, `@MainActor @Observable AnalysisViewModel` (`changePerson`/`choosePerson`/`dismissChoice`), `PlaybackModel` (`.rebuilding` while a new person's overlay is built), `RecordingPhase` + pure `RecordingReducer`, `@MainActor @Observable RecordingModel`, `RecorderPresenter` (the recorder cover).
  - Services: `VideoAnalyzing` + `LiveVideoAnalyzer`, `VideoImporter`, `VideoStore`, `SecurityScopeAccessing`, `FrameImageProviding` (upright still frame at a player time), `CameraCapturing` (controller contract in its doc comments) + `LiveCamera` and the system authorizer/storage/clock/background-task services, `VideoStore.makeRecordingDestination()`.
  - Presentation: `ResultsFormatter`, `ResultsPresentation`, `PersonPickerPresentation`, `Copy` (the single home for user-facing strings, enforced by the copy-lint test).
  - Overlay: `OverlayTimeline`/`OverlayGeometry`, `PersonPickerLayout` (picker outlines, 44 pt hit targets, nearest-anchor hit test).
  - Views: read only presentation types.
- App target `SquatDepth`: thin shell (`@main`, assets, Info.plist keys); depends only on `Packages/SquatUI` (SquatCore + SquatPipeline arrive transitively).
- Vision's hip approximates the hip crease; document in UI.

## Commands
```bash
# Generate the Xcode project from project.yml (XcodeGen)
xcodegen generate
# Fast logic tests
swift test --package-path Packages/SquatCore
swift test --package-path Packages/SquatPipeline
# Run the pipeline on a video from the console
swift run --package-path Packages/SquatPipeline squat-cli Fixtures/videos/<clip>.mov
# Also: a directory of clips as input; --json for machine-readable stdout
# Fixture regression table: --fixtures [dir]; --strict (or SQUAT_STRICT_FIXTURES=1/true/yes) fails on 'uncertain' vs definite labels
swift run --package-path Packages/SquatPipeline squat-cli --fixtures --strict
# Debug one clip: frames.csv (every frame), summary.txt, annotated PNGs of key frames only, index.html (default Fixtures/debug/<clip>/, gitignored; --out <dir> to override)
# frames.csv ends with chosen_track; summary.txt has a selection line and a per-track table; PNGs draw every candidate track in its own colour (chosen = thick white, id label above the head)
# summary.txt/CLI add a `selection note: only 1 of N tracks eligible` line when a lone eligible track was chosen among several; guard: a lone eligible track loses to .ambiguous if an ineligible track squats >= minSquatMotion and >= 1.5x as much
swift run --package-path Packages/SquatPipeline squat-cli --debug Fixtures/videos/<clip>.mov
# summary.txt adds `pickable: [...]` and `picker frame: F (t=...s) present [...] missing {id: frame}` and `picker basis: most people present` or `picker basis: strongest rep of track N (frames A-B)` when >= 2 tracks are pickable; PNG 'chosen' = the analyzed track (auto, or --track N)
# Analyze a chosen track (ONE video; not with a directory or --fixtures; ids from --debug/summary.txt; an unknown id exits 1 listing them). Adds `choice: track N (manual)` (JSON "choice": {"track": N}); with --debug the PNGs and frames.csv follow N while the stdout Subject line is labelled (automatic) and the summary table column `auto`
swift run --package-path Packages/SquatPipeline squat-cli --track N Fixtures/videos/<clip>.mov
# Add --sample N (1...60) for N evenly spaced skeleton-annotated frames (sample_NNN_fNNNN.png), even with no reps
# Stage timing (also with --json and/or --track N): appends `timing <stage>: ...` lines (open, decode+convert, vision, link/score, analyze, total, frames/s, peak footprint MB); with --json a `timing` object per clip (open, decodeConvert, vision, linkScore, analyze, total, framesPerSecond, peakFootprintMB). Output is byte-identical without the flag. Rejected with --debug or --fixtures (exit 2). Peak footprint is process-wide, so for a directory it is cumulative (the peak so far)
swift run --package-path Packages/SquatPipeline squat-cli --timing Fixtures/videos/<clip>.mov
swift test --package-path Packages/SquatUI   # add --no-parallel when the machine is loaded (timing-based waits)
# Build the app (no signing)
xcodebuild build -project SquatDepth.xcodeproj -scheme SquatDepth -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO
```
`xcodebuild test` has NOT been run (no simulator runtime installed). XcodeGen is not installed system-wide: regenerate with a downloaded binary; never hand-edit the .xcodeproj.

## Behaviour and policies (UI)
- Suspected front/rear view: verdicts, summary and overlay lines/markers as on a side view, plus a "less reliable than a side view" warning banner and a per-rep "Less reliable from this angle." caveat (rows, marker labels, under the player); confidence shown as measured.
- The hip-crease note is always shown. Zero reps shows the footnote without a count.
- Confidence = tier + percent clamped to the tier; thresholds 0.7/0.4 are named constants in the formatter, unvalidated on real clips.
- Imports are copied to `tmp/SquatDepthImports/<uuid>/` (excluded from backup), swept at launch, deleted on new import/reset/failure. A cancelled run keeps its copy until reset, new import or next launch. Photos picks use `preferredItemEncoding: .current` (no transcode: original codec, HDR and frame rate), are staged, then copied again (a large original briefly needs ~2x its size free; imports have no free-space check).
- `PosePipeline.reportWithSelection` returns the report plus the automatic selection. `AnalysisSession` keeps candidates, selection, choice, report and analyzerConfiguration for the milestone 4 overlay.
- Progress covers stage 1 only, then indeterminate "Analyzing...".
- Person picker: an ambiguous run with >= 2 pickable people goes straight to the picker (one frame with numbered, coloured outlines, thumbnails for people not in that frame, a button list that is the VoiceOver path, "None of these" back to the banner results). Results show "Change person" whenever >= 2 are pickable (`SubjectSelection.offersPersonChoice`); a pick re-runs on stored candidates (no decode), last pick wins, and the video stays on screen (`.rebuilding`: overlay off, seek/play disabled) until the new overlay lands. Positions/numbers come from median position over the clip, not the frame shown. The picker frame (T4.3) is, among the frames showing the most pickable people, one inside the strongest squatter's deepest rep (top squatMotion, >= `minSquatMotion`, ties to the lower id), else today's rule (tallest smallest box, then nearest the clip midpoint).
- Recording (M5): "Record a set" opens a full-screen recorder; front camera by default with a switch; portrait only (iPhone and iPad); no audio; 3/5/10 s countdown (default 5); auto-stop at 5:00 with a 4:30 warning; clips under 2 s are discarded; Start needs 600 MB free; no Save to Photos. The framing guide only advises (Record is never disabled). A finished clip goes through the staged import path into analysis; an interrupted clip is offered ("Analyze what was recorded" / "Discard"). Recordings live in the import workspace and are swept at launch.
- Idle timer stays disabled while importing/processing, while a Photos export is loading, and while the recorder is open.
- Backgrounding the app mid-analysis is UNHANDLED (no auto-cancel). The recorder does handle it: going to the background (not `.inactive`) or a capture interruption stops recording, finishes the clip inside a background task, and hands it over only once the app is active again.

## Rules
- Build and run tests after every change; fix failures before moving on.
- Never hand-edit the .xcodeproj; edit `project.yml` and regenerate, add files via folders or Swift packages.
- Small focused commits, one feature at a time.
- Keep analysis logic pure and UI-free so it is unit-testable.
- Flag anything needing a real device (camera capture, performance).
- Device-only, not yet verified: PhotosPicker export (large/HDR/iCloud videos, cancelling it); Files picker security-scoped URLs from iCloud Drive and `.movie` coverage; idle timer and background/return mid-run; responsiveness, memory and thermals on a 2-5 minute clip; nothing left in the app tmp folder after reset/cancel/failure/relaunch; VoiceOver (one element per rep, banner announcements); largest Dynamic Type; Reduce Motion and Differentiate Without Color; runtime effect of `.task`/`.onChange`/`.onAppear` (no test executes them; smoke tests only render); real rear-view, multi-person and corrupt/non-video files. Person picker: frame-grab time and HDR tone-mapping on 4K/HEVC/HDR clips; leaving the picker mid-load stops the generator; picture lines up with outlines (portrait, landscape, rotated, front camera); tap accuracy for small/distant/overlapping people and inside the ScrollView; VoiceOver (one element per person, "Not in this picture." hint, dimmed while re-choosing); largest Dynamic Type; the Change person -> pick loop and the `.rebuilding` look; ambiguous clip -> pick/none/reset during a re-run with nothing left in tmp; up to 6 people and people entering/leaving; backgrounding with the picker open. Recording and the live framing guide: see `docs/m5-device-checklist.md`. Photos `.current` encoding: IMG_7510 2 picked from Photos gives the same tracks and verdicts as the Mac run; large ProRes/4K60 HDR originals from iCloud (download time, peak disk); Cinematic/spatial clips decode and the first video track is analyzed.
- Ask before any hard-to-reverse architectural decision.

## Workflow per feature
planner (tasks + acceptance criteria) -> tester (failing tests first) -> engineer implements -> tester runs full suite -> reviewer (pass/fail) -> user approves -> commit. Nothing merges to main without a reviewer pass. Agents live in `.claude/agents/`.

## Milestones
Status: M4 and the depth rules are on main and were checked on the user's iPhone. M5 (person picker after analysis; in-app recording with the live framing guide) is code complete on `feature/recording-m5`, pending device verification (`docs/m5-device-checklist.md`); verified only by package tests and simulator/device builds.

1 SquatAnalyzer + synthetic-data tests. 2 VideoProcessor + VisionPoseProvider on a fixture video (console). 3 Basic SwiftUI import/process/results. 4 Overlay playback. 5 Recording with framing guide + angle check. 6 Polish: errors, long-video perf, history.
