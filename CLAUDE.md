# SquatDepth

iOS 18+ app (SwiftUI, Swift 6 concurrency) that analyzes squat depth from a phone video, fully on-device (no network, no accounts). User records/imports a set; the app detects each rep, measures depth, and shows results with a skeleton/depth-line overlay.

Bundle ID: `com.fradin.SquatDepth` (confirm before signing). Camera angle assumed side or 45°; front views are warned about.

## Architecture
- `Packages/SquatCore` (pure Swift, no UIKit/AVFoundation/Vision, unit-testable with `swift test`):
  - `PoseProvider` protocol (frame in, keypoints + confidence out) so models are swappable.
  - `SquatAnalyzer`: keypoint time series in, reps + metrics out. Smooths hip-Y, segments descent/bottom/ascent, depth = hip below top of knee, hip-knee-ankle angle at bottom, confidence score; low confidence/occlusion => `uncertain`, never a guess. Camera-angle check. Knee-bend rule: reps whose min hip-knee-ankle angle is > `maxRepKneeAngleDegrees` (120, legs-straight bobs) are not reported.
  - `RepResult`: depth pass/fail/uncertain, min hip-knee angle, bottom timestamp, duration, confidence.
- `Packages/SquatPipeline` (depends on SquatCore; iOS 18 + macOS 15, so it builds and tests with `swift test` without a simulator):
  - `VisionPoseProvider` (VNDetectHumanBodyPoseRequest; Vision coords are already bottom-left, y-up).
  - `VideoProcessor` (AVAssetReader, orientation normalized, downsampled to ~1280px, ~30 fps cap by timestamp, streaming, progress, cancellation).
  - Fixture harness library and the `squat-cli` macOS executable (`swift run squat-cli <video>`).
  - Fixtures: videos are local-only and gitignored (`Fixtures/videos/`); labels (`Fixtures/labels/*.json`) and `Fixtures/manifest.json` (name, size, SHA-256) are committed.
- App target `SquatDepth`: SwiftUI only (record/import, progress, results list, playback overlay); depends on SquatCore and SquatPipeline.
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
# Add --sample N (1...60) for N evenly spaced skeleton-annotated frames (sample_NNN_fNNNN.png), even with no reps
# Build / test the app
xcodebuild build -project SquatDepth.xcodeproj -scheme SquatDepth -destination 'platform=iOS Simulator,name=iPhone 16'
xcodebuild test  -project SquatDepth.xcodeproj -scheme SquatDepth -destination 'platform=iOS Simulator,name=iPhone 16'
```

## Rules
- Build and run tests after every change; fix failures before moving on.
- Never hand-edit the .xcodeproj; edit `project.yml` and regenerate, add files via folders or Swift packages.
- Small focused commits, one feature at a time.
- Keep analysis logic pure and UI-free so it is unit-testable.
- Flag anything needing a real device (camera capture, performance).
- Ask before any hard-to-reverse architectural decision.

## Workflow per feature
planner (tasks + acceptance criteria) -> tester (failing tests first) -> engineer implements -> tester runs full suite -> reviewer (pass/fail) -> user approves -> commit. Nothing merges to main without a reviewer pass. Agents live in `.claude/agents/`.

## Milestones
1 SquatAnalyzer + synthetic-data tests. 2 VideoProcessor + VisionPoseProvider on a fixture video (console). 3 Basic SwiftUI import/process/results. 4 Overlay playback. 5 Recording with framing guide + angle check. 6 Polish: errors, long-video perf, history.
