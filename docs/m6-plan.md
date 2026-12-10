# Milestone 6 plan: errors, long-video performance, history

Branch: `feature/polish-m6` (from main 20db2b6). All recommended decisions below are APPROVED by the user.
Every task: tests first (failing), then implementation, full suite of the touched packages (`--no-parallel` for
SquatUI/SquatPipeline), reviewer PASS, then commit. Keep analysis logic pure; never hand-edit the .xcodeproj.
Flag anything that needs a real device; add it to `docs/m6-device-checklist.md` (T4.9).

## Approved decisions
- D1 Background during analysis: pause/resume (PauseGate before each Vision call; `.background` closes, `.active` opens, `.inactive` ignored); if the run throws after a background episode -> `.interrupted` phase with "Analyze again" on the kept working copy.
- D2 History store: plain files, one directory per entry (Codable JSON + binary candidates), NOT SwiftData.
- D3 Videos not kept by default; "Keep videos in history" toggle (UserDefaults). Entries without video show results + "Video not kept".
- D4 Re-measure saved entries on open from stored candidates + analyzer configuration; store `pipelineVersion`; show "Re-measured with the current version" when it differs; store the chosen track's median anchor so a `.point` fallback finds the same person if ids change.
- D5 History excluded from backup.
- D6 Candidates stored as Float64.
- D7 Imports: `.tooShort` below 2 s (shared constant with `RecordingLimits.defaultMinClipDuration`); `.tooLong` above 10 minutes (reject).
- D8 Framing guide: `raiseAfter` 0.7 -> 0.4, `readyAfter` 1.0 -> 0.5; `thighWindow` stays 3 s.
- D9 Ship "Share diagnostics" with a confirmation saying what is inside (keypoints only, no video, no paths); button in the results footer.
- D10 Do NOT lower resolution or the 30 fps cap.
- D11 Keep D13 (pickable = eligible or squatting); do the picker-frame fix (T4.3) only.
- D12 Auto-save every finished result (re-pick updates the same entry), no expiry, swipe delete + "Delete all" with confirmation, total size shown.
- D13 No "Change person" inside history in M6.

## Code facts
- `AnalysisFailure` (CaseIterable, no payloads): fileMissing, unreadable, noVideoTrack, couldNotImport, unexpected. `VideoImporter.importVideo` maps every I/O error to `copyFailed`; Vision errors fall to `.unexpected`; Photos failures always show `couldNotImport`.
- Only the recorder gets scenePhase (`RootView.onChange(of: scenePhase)` -> `recorder.scenePhaseChanged`). `AnalysisViewModel` has no scene hook. `CancelledView` only offers reset.
- `VideoFileTransferable` copies the system file inside the closure (2x peak). `loadTransferable(type:)` async exposes no progress.
- Stage 1 is sequential (decode -> convert -> Vision, awaited per frame). Only `PipelineDiagnostics.processingTime`. (As planned; since the long-clip plan, `VideoProcessor` decodes up to 2 frames ahead of Vision and clips of 45 s or more are scouted: `docs/long-clip-perf-plan.md`.)
- `RecordingModel.evaluateLimits` calls `storage.freeBytes()` every 0.25 s tick on the main actor.
- `FramingConfiguration`: conditionWindow 1.0, raiseAfter 0.7, clearAfter 1.2, readyAfter 1.0, minDisplay 1.5, thighWindow 3.0.
- CandidateSet/PersonDetection/Keypoint/Joint/SubjectSelection/SquatAnalyzer.Configuration/AnalysisResult are not Codable; `Joint` has no raw value. Selection and stage 3 are pure and deterministic. `SubjectChoice` has `.point`. `PlaybackModel.load` with a missing file gives `.unavailable` while results stay.
- 5 min x 2 people ~4.3 MB raw Doubles; ~1.5-3 MB with lzfse.

## Tasks
### Phase 0 measure
- T0.1 `squat-cli --timing` (cv-engineer): per-stage lines (open, decode+convert, Vision, link/score, analyze, total, frames/s, peak footprint MB), JSON `timing` object; optional stage-timing callback in PosePipeline (don't change PipelineDiagnostics Equatable); output byte-identical without the flag. Tests: CLITimingTests.
- T0.2 long-clip baseline: DONE with stand-ins (IMG_7327 as is, +68 s, twice: 2:22 / 3:30 / 4:45, built by `tools/longclip/MakeStandIns.swift`) instead of the user's clips; Mac numbers only. See `docs/long-clip-perf-plan.md`.

### Phase 1 errors
- T1.1 Import free-space check (ui-engineer): inject StorageChecking into VideoImporter; `VideoImportError.insufficientSpace`; map `CocoaError.fileWriteOutOfSpace`; `AnalysisFailure.notEnoughSpace` + FailureMapping + Copy. No `<uuid>` dir left behind; boundary passes.
- T1.2 Photos staging (ui-engineer, after T1.1): pull VideoFileTransferable's closure into pure `stageReceivedFile(_:store:storage:)`; space check on received size; moveItem first, copy fallback; ImportView shows the specific failure. Tests with temp dirs; nothing left behind on any failure/cancel.
- T1.3 Photos download progress + real cancel (ui-engineer, after T1.2): `Model/PhotoLoadModel.swift` (@MainActor @Observable) behind `PhotoLoading`, using `loadTransferable(type:completionHandler:)` Progress; ProcessingView shows percent when known; cancel calls progress.cancel(); late completion after cancel discarded; busy cleared on every exit.
- T1.4 VideoProbe (cv-engineer, then ui-engineer): `SquatPipeline/VideoProbe.swift` (duration, has-video, cheap asset load); LiveVideoAnalyzer calls it before Vision; `AnalysisFailure.tooShort`/`.tooLong` (D7) + Copy. Tests with TestVideoWriter: 1 s -> tooShort and Vision never called; 2 s passes; zero-byte / renamed text / truncated -> unreadable, no partial verdict; audio-only -> noVideoTrack; > 10 min -> tooLong (use a cheap long synthetic or injected duration).
- T1.5 Background policy D1 (cv-engineer gate + ui-engineer model): `SquatPipeline/PauseGate.swift` (Mutex; candidate source awaits it before each Vision call; cancel while suspended throws promptly); LiveVideoAnalyzer takes the gate; `AnalysisViewModel.scenePhaseChanged(_:)`; RootView forwards scenePhase to the model too; `Phase.interrupted` + PhaseReducer; tests PauseGateTests, AnalysisViewModelBackgroundTests, PhaseReducerTests.
- T1.6 "Analyze again" (ui-engineer, after T1.5): `AnalysisViewModel.retry()` from `.cancelled`/`.interrupted` re-runs on the kept copy (importer called once total); reset during retry discards; no-op elsewhere; CancelledView + Copy.
- T1.7 Failure copy pass (ui-engineer, last of phase 1): every failure has a fitting action ("Free up space", "Try again" where a copy exists). CopyLint, accessibility contract.

### Phase 2 performance
- T2.1 Throttle recorder free-space check (ui-engineer): `Services/ThrottledStorageChecker.swift` (injected clock, 2 s, separate fresh read); fresh reads in startCountdown and requestWriter; tests: 40 ticks over 10 s -> at most 6 reads; canStart always fresh; low space caught within interval + one tick.
- T2.2 / T2.3 / T2.4: REPLACED by `docs/long-clip-perf-plan.md` (P1 decode/Vision overlap, P2a/P2b scout-and-focus, P3 measurement), on `feature/long-clip-perf`. D10 holds: resolution and the 30 fps cap are unchanged; the scout's every-3rd-frame stride applies only outside the full-rate focus ranges around the reps. Phone times for the stand-ins are still to be measured (`docs/m6-device-checklist.md`, "Long clips").
- T2.5 Framing-guide timers D8 (cv-engineer): first pin today's end-to-end lags on step-function streams as tests, then change to raiseAfter 0.4 / readyAfter 0.5 and update the pinned lags.

### Phase 3 history (D2-D6, D12, D13)
- T3.1 `SquatPipeline/CandidateSetCodec.swift` (cv-engineer): binary magic `SQDC`, u16 version, aspect, originalStartTime, Float64 times, per frame person count, per person u16 joint bitmask + Float64 x/y/confidence; lzfse; explicit joint-name string table; `PipelineVersion` constant. Tests: bit-exact round trip incl. empty frames; 9000 frames x 2 people < 4 MB and < 1 s encode+decode; truncated/corrupt/wrong magic throw (no crash); future version -> `.unsupportedVersion`; committed golden v1 file decodes.
- T3.2 `SquatUI/History/HistoryEntry.swift` + `HistoryStore.swift` (ui-engineer, after T3.1): Application Support/History/<uuid>/ {entry.json, candidates.sqdc, thumb.jpg, video.mov?}; atomic via `.staging/<uuid>` + rename, staging swept at launch; list() reads entry.json only; load(id) rebuilds the session via PosePipeline off main; updateChoice, delete, deleteAll, totalBytes; excluded from backup; corrupt/future entries listed as unreadable, never auto-deleted; pipelineVersion mismatch -> remeasured flag.
- T3.3 Auto-save (ui-engineer, after T3.2): inject `HistoryRecording` into AnalysisViewModel; `.finished` -> one save off main; re-pick updates the same entry; failed/cancelled/interrupted save nothing; "None of these" saves as shown; a throwing save leaves phase/playback untouched; keep-video clones the working copy. Thumbnail 320 px JPEG via FrameImageProviding at the first rep's bottom (else mid-clip).
- T3.4 History list (ui-engineer, after T3.2): pure HistoryListPresentation, HistoryListView, "History" entry on ImportView (NavigationStack, outside the Phase machine), swipe delete, Delete all with confirmation, empty state, unreadable rows, storage used. CopyLint, accessibility (one element per row), smoke.
- T3.5 History detail (ui-engineer, after T3.3/T3.4): HistoryDetailModel with its own PlaybackModel; ResultsView configurable bottom action ("Done") and the re-measured note; "Video not kept" copy; no Change person (D13); delete from detail returns to list.
- T3.6 Keep-video toggle (ui-engineer, after T3.3): UserDefaults setting decides whether video.mov is written; totalBytes correct.

### Phase 4 diagnostics and M5 backlog
- T4.1 `squat-cli --replay <file.squatdiag>` (cv-engineer, after T3.1): normal report, `--track`, `--debug` CSV/summary only (PNGs skipped with a note); corrupt file exits 1.
- T4.2 Share diagnostics D9 (ui-engineer, after T3.1/T4.1): `DiagnosticsExport.swift`; codec + JSON (choice, configuration, selection summary, app + pipeline version); no video, no paths, no user name; written to tmp workspace and swept; confirmation sheet; results footer button.
- T4.3 Picker frame from the strongest squatter's rep (cv-engineer): among frames with the most people present, prefer frames inside the top-squatMotion pickable track's deepest down-up window, else today's rule; SubjectPickingTests with SyntheticCrowd; debug summary line.
- T4.5 Finishing watchdog (ui-engineer): `CaptureTimeouts.writerFinish` 15 s; foreground `.finishing` with no writer event -> cancel writer, discard clip, `.failed(.writerFailed)`; background keeps background-task expiry; fake-clock tests.
- T4.6 Rapid double camera switch (tester first): A->B->A, second switch fails, revert to the last confirmed camera; fix only if the test fails.
- T4.7 deferred.
- T4.8 RecorderWiringTests retain-cycle warning (test-only fix).
- T4.9 Docs (last): `docs/m6-device-checklist.md`; CLAUDE.md for the background policy, history, backup, diagnostics, new failures, Analyze again, timers.
