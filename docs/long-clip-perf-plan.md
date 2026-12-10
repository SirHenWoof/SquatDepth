# Long-clip performance plan (M6 T0.2, T2.2-T2.4)

Status: P0, P1 and P3 are on main (merged from `feature/long-clip-perf`). P2a/P2b (scout-and-focus) were built, measured
and then REMOVED at the user's request (see "Decision: scouting removed" at the end). What remains is P1's prefetch:
results byte-identical, the app's path (both passes) 11-12% faster on the stand-ins on the Mac. Phone times are pending
(`docs/m6-device-checklist.md`, "Long clips").

## Context
Analysis runs Vision on every frame (up to ~30 fps) of the whole clip, and since the mirror pass it runs two Vision
requests per frame. On the Mac, IMG_7327 (2:22, 4275 frames) takes about 34 s in total, 29 s of it in Vision (both
passes; 21 s plain only). The phone is unmeasured and likely slower. Trim to squats cuts the analysis afterwards, but
stage 1 (decode + Vision) still covers the whole clip, so long clips with little squatting pay for every frame.

## User decisions (binding)
- Stand-in clips for now: IMG_7327 plus stitched versions made locally (Mac numbers only; real 2/3.5/5-minute clips
  replace them later).
- Speedups that may change results are allowed. Bar: no committed fixture clip worse than today (same `--fixtures
  --strict` table, same pass choice and verdicts), and on the stand-ins the same reps (bottom within 0.15 s), verdicts,
  chosen person and pass as today's full analysis.

## Tasks (tests first within each)

### P0. Stand-in clips and baseline (cv-engineer, with the tester). Wave 1.
- `tools/longclip/MakeStandIns.swift` (run with `swift tools/longclip/MakeStandIns.swift <IMG_7327> <out-dir>`; no
  personal paths in the repo): passthrough `AVMutableComposition` export of
  - `long-2m22.mov` = IMG_7327 as is,
  - `long-3m30.mov` = IMG_7327 + its first 68 s,
  - `long-4m45.mov` = IMG_7327 twice.
  Output goes to `Fixtures/videos/long/` (gitignored by `Fixtures/**/*.mov`).
- Baseline, before any speedup, saved outside the repo in the scratchpad given in the run context: per stand-in
  `squat-cli --json`, `--json --track 0`, and `--timing` in both `--passes plain` and `--passes auto`; plus a short
  table (frames, total, Vision, decode+convert, frames/s, peak MB).
- Tests: a local-only `LongClipStandInTests` suite (skips when the stand-ins are absent) that pins today's reps and
  verdicts per stand-in with `--track 0` so later tasks are checked against it.

### P1. Pure speedups, identical results (cv-engineer). Wave 1, parallel with P0 and P2a.
- Overlap decode with Vision: a bounded producer/consumer (2-3 frames ahead) between `VideoProcessor` and the Vision
  calls, keeping frame order, progress, `PauseGate` before each Vision call, and cancellation.
- Remove avoidable copies/conversions on the frame path if the profile shows them (e.g. BGRA conversion cost, request
  object reuse). Keep the BGRA contract unless Vision accepts the source format with identical keypoints.
- Bar: `--json` byte-identical (except `processingTime`) on all fixtures and IMG_7327; report before/after timing.

### P2a. Scout-and-focus planning, pure (cv-engineer; tests first). Wave 1, parallel. (REMOVED, see "Decision: scouting removed")
- `ScoutPlan` in SquatPipeline (pure, no Vision): given a scout candidate set (plain pass at a stride, default every
  3rd decoded frame), the clip duration and config, return the focus ranges: run selection and pass-1 analysis on the
  scout set, take each pickable track's kept reps, pad each by `trimPadding` (5 s) plus a `focusMargin` (1 s), merge
  overlapping/touching ranges. Fallbacks: clip shorter than `scoutMinDuration` (default 45 s) -> no scouting (today's
  path, so every committed fixture is unchanged by construction); scout finds no squat motion -> focus = whole clip.
- `CandidateSet` merge: scout frames outside the focus ranges plus full-rate frames (both passes) inside them, in time
  order, no duplicate times; pass choice scored on the focus frames only.
- Tests: synthetic scout sets (one set, two sets, none, near the clip edges, short clip), merge order and dedupe.

### P2b. Scout-and-focus integration (cv-engineer). Wave 2, after P1 and P2a. (REMOVED, see "Decision: scouting removed")
- `VideoProcessor` decodes a time range (`AVAssetReader.timeRange`) and a stride; the pipeline runs the plain scout
  over the whole clip, then both passes at full rate on the focus ranges, then the existing analysis on the merged
  set. One progress bar over both stages (scout weighted by its frame share). Cancellation, `PauseGate`, the picker
  (cards may come from scout frames), history (merged set stored as is; no `PipelineVersion` bump unless the stored
  format changes) and `.squatdiag` replay keep working.
- Bar: the binding bar above on fixtures and stand-ins; report timing before/after per stand-in, plain and auto.
- As built, three additions were needed to meet the bar (found on long-3m30 / long-4m45):
  - Bridges (`ScoutBridge`): at stride 3 the scout split the lifter's track where he is only seen on scattered
    frames (IMG_7327 6.7-8.9 s: full-rate gaps up to 0.97 s, scout gaps 1.2 s, over `maxGapSeconds`), which
    renumbered tracks (`--track 0` lost the rep) and cut him into two pickable people. After the scout, the plain
    pass runs at full rate between each focus person's track piece and any piece within 3 s of it, and 1.2 s
    around each of their piece edges; the plan and the merge use that bridged scout set.
  - Pass margin in clip units: `PassChooser.margin` is a fraction of the clip's frames, so the focus-frame decision
    uses `margin x clip frames / focus frames` (on long-3m30 the focus-only lead of 0.14 otherwise flipped the
    clip to mirrored; the whole-clip lead is 0.007).
  - Reuse: a frame the scout or a bridge ran plain on is not run plain again (Vision gives identical people for the
    same frame: checked on IMG_7327); the focus runs only the mirrored pass there.
- `squat-cli --no-scout` runs today's path for A/B.

### P3. Measure and document (cv-engineer, with the tester). Wave 3. (Its scouting items are moot since the removal.)
- Final timing table vs the P0 baseline; CLAUDE.md (pipeline, commands, scouting rule and its constants); device
  checklist: phone time for the three stand-ins (AirDrop them), thermals and memory on the 4:45 one, progress
  smoothness across the two stages, cancel mid-scout and mid-focus, picker on a scouted clip.
- Update `docs/m6-plan.md`: T0.2 done with stand-ins, T2.2-T2.4 replaced by this plan.

## Final measurement (P3)
Historical: "final" below is the removed scouting build (e13fb4f); the app now runs the "final `--no-scout`" column
(prefetch only).

Mac, Release `squat-cli`, one run at a time, `--timing` with `--passes plain` and `--passes auto`. For each clip and
passes setting three builds ran back to back, so they share the machine's conditions: the P0 build (9d40cab: no
prefetch, no scout), the final build (e13fb4f, the integration head: prefetch, scouting on by default) and the final
build with `--no-scout` (prefetch only). Three rounds; a run that started while another process (WindowServer
excluded) used 40% CPU or more is dropped with its round's triple (round 1's first two clips ran under heavy load
from another app); the table gives the median of the remaining rounds (1 to 3 per row). Within a row the final and
no-scout runs agree within 2% across rounds; the P0 build's plain runs vary by up to 30%. "P0 total" is the same P0
binary measured during P0, for reference only: same-session numbers are the comparison.

| clip | passes | frames full / merged | P0 total s | P0 build s | final s | final `--no-scout` s | final / P0 build | final / no-scout | peak MB P0 build / no-scout / final |
|---|---|---|---|---|---|---|---|---|---|
| long-2m22 | plain | 4275 / 3146 | 23.6 | 22.9 | 12.8 | 15.3 | 0.56 | 0.84 | 100 / 110 / 120 |
| long-2m22 | auto | 4275 / 3146 | 33.2 | 32.2 | 21.2 | 28.5 | 0.66 | 0.74 | 103 / 110 / 118 |
| IMG_7327 | plain | 4275 / 3146 | - | 19.3 | 12.8 | 15.4 | 0.66 | 0.83 | 105 / 114 / 126 |
| IMG_7327 | auto | 4275 / 3146 | - | 32.2 | 21.2 | 28.5 | 0.66 | 0.74 | 107 / 115 / 125 |
| long-3m30 | plain | 6311 / 5992 | 39.1 | 28.7 | 23.3 | 22.6 | 0.81 | 1.03 | 104 / 111 / 125 |
| long-3m30 | auto | 6311 / 5992 | 48.2 | 47.5 | 43.8 | 42.2 | 0.92 | 1.04 | 107 / 115 / 121 |
| long-4m45 | plain | 8550 / 7475 | 52.5 | 41.9 | 29.7 | 30.4 | 0.71 | 0.98 | 105 / 113 / 131 |
| long-4m45 | auto | 8550 / 7475 | 64.4 | 64.4 | 53.5 | 56.7 | 0.83 | 0.94 | 112 / 118 / 125 |

The app ran the auto rows (both passes) with scouting on; since the removal it runs the auto `--no-scout` column. "merged" is the frame count `--timing` and the Diagnostics
line report on a scouted run (frames/s is merged frames / total, so it understates the work). IMG_7327 is the
original file; `long-2m22` is its passthrough copy, and the two give identical frames, times and results.

What each part bought (scouting bullets describe the removed build):
- Overall (final vs the P0 build): 8% (long-3m30 auto) to 44% (long-2m22 plain) faster; on the auto rows the app
  uses, 34% / 8% / 17% faster on the 2:22 / 3:30 / 4:45 clips.
- Prefetch (P1; no-scout vs the P0 build): plain 20-33% faster, auto 11-12%. Decoding no longer adds to the total:
  `decode+convert` (now the decoding not hidden behind Vision) is 0.04-0.07 s against 2.8-7.4 s. On plain runs the
  Vision time itself also drops by 7-19% (e.g. long-2m22 18.7 -> 15.1 s); on auto runs it does not (not investigated).
  Cost: +6-10 MB peak (two frames ahead).
- Scouting (P2b; final vs no-scout): it depends on how much of the clip the focus ranges cover. The plain pass runs
  once per merged frame and the mirrored pass once per focus frame, so a scouted auto run makes about `merged +
  focus` Vision calls against `2 x full` (plain: `merged` against `full`). The merged counts put the focus at about
  60%, 92% and 81% of the 2:22, 3:30 and 4:45 clips (upper bounds: bridge frames outside the focus count as scout
  frames). Measured: 26% faster on long-2m22 auto (16% plain), 6% on long-4m45 auto (2% plain), and 3-4% slower on
  long-3m30. The scout decodes the whole clip and the focus decodes its ranges again (decode work about 1 + focus
  share times the clip, visible as 0.7-2.0 s of exposed decoding), which the few Vision calls saved on long-3m30 do
  not pay for. Cost: +6-18 MB peak over no-scout (the scout, bridge and focus candidate sets until the merge).
- Why so little to skip: IMG_7327 has three pickable people, and their padded rep spans (each kept rep +/- its
  duration + 6 s) merge into ranges covering most of the clip; on long-3m30 the appended first 68 s raise that to
  about 92%. Estimate, not measured: a clip whose focus covers 20% (one lifter, one or two sets in a few minutes)
  would need about a third of the auto Vision calls (`N/3 + 0.2 N x 2/3` plain + `0.2 N` mirrored against `2 N`);
  the user's real clips will show where they fall.
- Memory: peak footprint (process-wide) now 110-118 MB with prefetch only (118-131 MB with the removed scouting on), against 100-112 MB for the P0 build; it grows
  slightly with clip length (+7-11 MB from 2:22 to 4:45, the candidate sets), not with frames in flight.

Results against the bar (all unchanged; measured on the scouting build, and the prefetch-only build is byte-identical to
the P0 baseline):
- `--json` (automatic) on the four clips: identical to the P0 baseline (for IMG_7327, the P0 build run in this
  session) except `diagnostics.frameCount` (the merged set): no reps, `insufficientData`, pass mirrored (2:22,
  IMG_7327, 4:45) / plain (3:30).
- `--json --track 0`: the same reps with the same bottoms, verdicts, minimum angles and confidence, the same side
  (right) and pass: long-2m22 and IMG_7327 one uncertain rep at 89.377 s (min angle 59.8), long-3m30 one at 89.477 s
  (66.6, plain pass), long-4m45 two at 89.377 s and 232.158 s (mirrored). The only numeric change is long-3m30's rep
  duration, 7.616 -> 7.605 s. The diagnostics' frame counts and detection rate describe the merged set.
- `--fixtures --strict` (all five committed clips are 5-11 s, never scouted): identical line for line to the P0 build,
  3 passed, 2 failed (IMG_5643 and IMG_7330 `uncertain` against label pass, the known gap), exit 1 as before.
- SquatPipeline suite (`swift test --no-parallel`, with the stand-ins, fixtures, IMG_7327 and the slow 5-minute
  streaming test enabled): 892 tests in 111 suites passed, with the 2 known issues of the IMG_5643 mirrored-pass gap
  (`MirrorPassFixtureTests`). The 10 tests that read only the checkout's own `Fixtures/videos` skip in a git worktree;
  they pass when the fixture clips are linked there.
- Phone: not measured yet; the checks are in `docs/m6-device-checklist.md` ("Long clips").

## Decision: scouting removed
After P3 the user chose to simplify: the scout-and-focus code (P2a `ScoutPlan`/`ScoutMerge`, P2b range/stride decode,
`ScoutBridge`, focus reuse, `--no-scout`; about 1,000 lines of code plus tests) is reverted; the merges stay in git
history (0efaf80, e13fb4f) if a later clip set makes it worth bringing back. Reason: on the stand-ins the focus covered
60-92% of the clip because several people squat, so scouting saved -4% to +26% on top of prefetch, for that much
complexity. What the app runs now is the "final `--no-scout`" column above: 28.5 / 42.2 / 56.7 s on the 2:22 / 3:30 /
4:45 clips against 32.2 / 47.5 / 64.4 s for the P0 build, peak 110-118 MB. Results are byte-identical to the P0
baseline (prefetch only changes timing). Revisit with the user's real long clips: a single lifter with one short set
is where scouting would pay off (estimated at about a third of the Vision calls).
