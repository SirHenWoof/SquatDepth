# Fixtures

Real squat clips used by the fixture harness (`FixtureRunTests`, `swift run squat-cli`).

- `videos/` - the clips themselves. LOCAL ONLY and gitignored (`.mov .mp4 .m4v .hevc`). Create the directory yourself and drop clips in.
- `labels/<clip-name>.json` - hand-written expected results, one per clip. Committed.
- `manifest.json` - name, byte size and SHA-256 of every clip, so a re-exported or edited video is detected instead of silently mis-compared. Committed.

If a labelled video is not present locally its fixture is SKIPPED (not failed). If it is present but its size/hash differs from `manifest.json` the fixture FAILS.

## Label schema (version 1)

```json
{
  "schemaVersion": 1,
  "video": "back-squat-side-01.mov",
  "notes": "free text: lighting, clothing, anything unusual",
  "cameraAngle": "side",
  "expectedWarnings": ["lowOverallConfidence"],
  "reps": [
    { "bottomTime": 2.4, "verdict": "pass", "notes": "optional" },
    { "bottomWindow": { "from": 5.8, "to": 6.6 }, "verdict": "fail", "notes": "long plateau at the bottom" },
    { "bottomTime": 9.8, "verdict": "uncertain", "notes": "right at parallel" }
  ]
}
```

- `schemaVersion`: must be `1`. Any other value is an error ("unsupported schemaVersion").
- `video`: file name inside `Fixtures/videos/`. Name the label after it (`back-squat-side-01.json`).
- `cameraAngle`: `"side"`, `"45"` or `"front"`. `"front"` means any head-on view, so it also covers a view from directly behind the lifter (depth cannot be measured from either).
- `expectedWarnings`: names of `AnalysisWarning` cases: `frontViewSuspected`, `insufficientData`, `lowOverallConfidence`. Compared as a set; `[]` means no warnings expected.
- `reps`: in chronological order.
  - Bottom, exactly ONE of these per rep (both or neither is a malformed label, reported with the rep number); times are seconds on the NORMALIZED timeline (first processed frame = 0), i.e. the time you see in a player that starts at 0:00:
    - `bottomTime`: a single number; the detected bottom may differ by up to 0.3 s.
    - `bottomWindow`: `{ "from": x, "to": y }`, finite, `from <= to` (equal is allowed); use it when the lifter pauses at the bottom and no single instant is right.
  - `verdict`: `pass` (hip crease below top of knee), `fail`, or `uncertain` (genuinely borderline; the analyzer may answer anything).
  - `notes`: optional.
  - Knee-bend rule: the analyzer does not report reps whose minimum hip-knee-ankle angle exceeds 120 degrees (legs-straight bobs, e.g. walking the bar back), so do not label those.

## Comparison rules

1. Rep count must match exactly.
2. Reps are matched in order (1st label rep vs 1st detected rep, ...).
3. Bottom time: with `bottomTime`, the detected time must be within +/-0.3 s (inclusive). With `bottomWindow`, it must lie within `from`..`to` inclusive, with NO 0.3 s slack. Both use a 1e-9 s floating-point epsilon.
4. Verdict must match exactly, except:
   - label `uncertain` accepts any result verdict;
   - result `uncertain` against a `pass`/`fail` label is a SOFT miss: reported, but not a failure unless strict mode (`SQUAT_STRICT_FIXTURES=1`).
5. A FALSE PASS (result `pass`, label `fail`) is always a hard failure, strict or not.
6. Warnings are compared as sets.

## Updating the manifest

Run `shasum -a 256 videos/<clip>` and `stat -f %z videos/<clip>` and add `{ "name": "<clip>", "size": <bytes>, "sha256": "<hex>" }` to `manifest.json`.

## Running from the CLI

`squat-cli --fixtures [dir]` runs every labelled clip and prints a table (add `--json` for machine-readable output). `--strict`, or `SQUAT_STRICT_FIXTURES=1`/`true`/`yes`, turns soft `uncertain` misses into failures.
`squat-cli <dir>` analyzes every video in a directory (hidden files and non-regular files are skipped). `label.video` must be a bare file name; paths are rejected.

`squat-cli --debug [--out <dir>] <clip>` writes `frames.csv` (every frame), `summary.txt`, annotated PNGs of the key frames only (standing, descent start, bottom, ascent end, first hole frame per rep) and `index.html` to `Fixtures/debug/<clip>/` (gitignored: it contains images of people). `frames.csv` has a last column `chosen_track` (the auto-chosen subject's id when it is detected on that frame, else empty); `summary.txt` has a `selection:` status line and a track table (id, frames, validCoverage, squatMotion, score, eligible, chosen `*`), plus a `selection note: only 1 of N tracks eligible` line (also printed by the CLI) when the choice was a lone eligible track among several; that lone choice becomes `ambiguous` if an ineligible track's squatMotion is >= minSquatMotion and >= dominanceRatio times the lone track's; PNGs draw every candidate track in its own colour with an id label above the head, the chosen track thick and white.
`--sample N` (with `--debug`, N in 1...60) also writes N evenly spaced skeleton-annotated frames as `sample_NNN_fNNNN.png` (and a Samples section in `index.html`), even when no reps or side are found.
