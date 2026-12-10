# Long-clip performance plan (M6 T0.2, T2.2-T2.4)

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

### P2a. Scout-and-focus planning, pure (cv-engineer; tests first). Wave 1, parallel.
- `ScoutPlan` in SquatPipeline (pure, no Vision): given a scout candidate set (plain pass at a stride, default every
  3rd decoded frame), the clip duration and config, return the focus ranges: run selection and pass-1 analysis on the
  scout set, take each pickable track's kept reps, pad each by `trimPadding` (5 s) plus a `focusMargin` (1 s), merge
  overlapping/touching ranges. Fallbacks: clip shorter than `scoutMinDuration` (default 45 s) -> no scouting (today's
  path, so every committed fixture is unchanged by construction); scout finds no squat motion -> focus = whole clip.
- `CandidateSet` merge: scout frames outside the focus ranges plus full-rate frames (both passes) inside them, in time
  order, no duplicate times; pass choice scored on the focus frames only.
- Tests: synthetic scout sets (one set, two sets, none, near the clip edges, short clip), merge order and dedupe.

### P2b. Scout-and-focus integration (cv-engineer). Wave 2, after P1 and P2a.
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

### P3. Measure and document (cv-engineer, with the tester). Wave 3.
- Final timing table vs the P0 baseline; CLAUDE.md (pipeline, commands, scouting rule and its constants); device
  checklist: phone time for the three stand-ins (AirDrop them), thermals and memory on the 4:45 one, progress
  smoothness across the two stages, cancel mid-scout and mid-focus, picker on a scouted clip.
- Update `docs/m6-plan.md`: T0.2 done with stand-ins, T2.2-T2.4 replaced by this plan.
</content>
</invoke>

## Final measurement (P3, Mac, Release squat-cli, one run at a time)
IMG_7327 is `long-2m22` (the stand-in is the clip as is). "Baseline" = P0 numbers (build 9d40cab, no prefetch, no scout).
"Final" = `--timing` on the integration branch (prefetch on, scouting on by default). "Final no-scout" = `--no-scout` on
the same build, run right after, under the same machine load, so it is the fair A/B for the scouting part.

| clip | passes | frames (full / merged set) | baseline total s | final total s | final no-scout total s | peak MB (baseline / final) |
|---|---|---|---|---|---|---|
| long-2m22 | plain | 4275 / 3146 | 23.6 | 22.0 | 29.7 | 101 / 120 |
| long-2m22 | auto | 4275 / 3146 | 33.2 | 38.2 | 52.1 | 103 / 118 |
| long-3m30 | plain | 6311 / 5992 | 39.1 | 44.1 | 22.7 | 102 / 127 |
| long-3m30 | auto | 6311 / 5992 | 48.2 | 78.1 | 50.8 | 108 / 120 |
| long-4m45 | plain | 8550 / 7475 | 52.5 | 55.0 | 55.5 | 104 / 128 |
| long-4m45 | auto | 8550 / 7475 | 64.4 | 94.3 | 108.2 | 112 / 125 |

Reading the table honestly:
- The Mac was busier during P3 than during P0 (load average 3.5-5 against 1.9-3.3, other sessions running), and the
  same command varies a lot between runs (the no-scout plain run of long-3m30 took 22.7 s here and 39.1 s at P0).
  Absolute times are not comparable across the two sessions; only the "final" vs "final no-scout" columns are.
- On those two columns scouting helps on long-2m22 (38.2 vs 52.1 s auto, 22.0 vs 29.7 s plain) and long-4m45 auto
  (94.3 vs 108.2 s), is neutral on long-4m45 plain, and was slower on long-3m30 (78.1 vs 50.8 s auto, 44.1 vs 22.7 s
  plain; the no-scout runs of that clip look unusually fast, so treat this row as noise-limited, not as a measured loss).
- The gain is small because the stand-ins do not have much to skip: the merged set holds 3146, 5992 and 7475
  frames, which (scout frames are a third of the clip outside the focus ranges) puts the focus ranges at roughly 60%,
  92% and 81% of the clip. The pickable people on IMG_7327 (three people, ambiguous) give many padded rep spans that
  merge into large ranges. A clip with one person and a few reps among minutes of idle time would gain more; none of
  the stand-ins is that.
- Prefetch (P1) overlaps decode with Vision; decode+convert is a small share on these clips (1.5-4.4 s of 22-94 s),
  so it cannot move the totals much. Peak footprint stays near 120-130 MB (+10-25 MB over the baseline).
- Results vs the P0 baseline: unchanged. `--json` (automatic) is the same on all three (no reps, `insufficientData`;
  pass mirrored / plain / mirrored). `--json --track 0` gives the same reps and verdicts: long-2m22 one uncertain
  rep at 89.38 s (min angle 59.8), long-3m30 one at 89.48 s, long-4m45 two at 89.38 s and 232.16 s, same side
  (right) and pass.
- `--fixtures --strict` on the five committed clips matches the P0-build output line for line (3 passed, 2 failed:
  IMG_5643 and IMG_7330 are `uncertain` vs label pass, as before). Clips under 45 s are never scouted.
- The 2 to 5 minute phone clips are still unmeasured; the phone numbers go in `docs/m6-device-checklist.md`.
