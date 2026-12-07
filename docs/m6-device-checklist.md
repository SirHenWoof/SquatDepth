# Milestone 6 device checklist

Everything here is code complete and covered by package tests, but has NOT run on a device. Check on an iPhone
before merging `feature/polish-m6` to main. Long-clip performance work (T2.2-T2.4) is blocked on the user's
2/3.5/5-minute clips (T0.2) and is not covered here. Recording items from M5 stay in `docs/m5-device-checklist.md`.

## Photos import: progress, cancel, space
- Download progress: a large or iCloud-only Photos video shows a percent while downloading; indeterminate when
  the system reports none.
- Cancel during the download: the transfer really stops (progress cancelled), the screen returns, busy state clears,
  a late completion is ignored, nothing is left in tmp.
- Staging: a large original (4K/HDR/ProRes) is moved into the workspace when possible, copied otherwise; peak disk
  use is about 1x (move) or 2x (copy) the file size.
- Low storage: the import fails with "not enough space" (Free up space action), no `<uuid>` folder left behind.
  Check the boundary (just enough space passes) and a Files import as well as Photos.
- Failure screens: each failure shows its own message and a fitting action (Free up space, Try again where a
  copy exists, otherwise start over).

## Import length checks
- A clip under 2 s shows "too short"; a clip of exactly 2 s analyzes.
- A clip over 10 minutes shows "too long" and is rejected before Vision runs.
- Zero-byte, renamed text, truncated and audio-only files show unreadable / no video track, never a partial verdict.

## Background during analysis (pause / resume)
- Lock or go home mid-analysis: Vision work pauses; returning resumes where it stopped and finishes with the
  same verdicts as an uninterrupted run. Notification pull-down / Control Center (`.inactive`) does not pause.
- Check progress and the "Analyzing..." stage both survive; the screen stays awake while processing.
- If iOS kills or fails the run after a background episode: the interrupted screen offers "Analyze again" on the
  kept working copy (no re-import, no new copy in tmp); Reset discards it.
- Cancelled run: "Analyze again" re-runs on the kept copy; it is hidden when no working copy was kept.
- Long clip (2-5 min): background for 30 s, 5 min, and long enough for the app to be suspended.
- Nothing left in tmp after reset / cancel / failure / relaunch.

## History
- Every finished result appears in History without any action; a re-pick (Change person) updates the same entry.
- Failed, cancelled and interrupted runs save nothing; "None of these" is saved as shown.
- Persistence: entries survive force-quit and relaunch; staging leftovers are swept at launch.
- Backup exclusion: History (Application Support/History) is excluded from iCloud/iTunes backup; confirm
  with a device backup or `isExcludedFromBackup` on the folder.
- Keep videos in history: off by default. Off: detail shows results and "Video not kept". On: new entries keep
  video and play with the overlay; turning it off does not delete existing videos. Storage used is correct.
- Detail: Done returns to the list; delete from detail returns to the list; "Re-measured with the current version"
  appears only after a pipeline version change; no Change person inside history.
- List: swipe delete, Delete all with confirmation, empty state, total size, unreadable rows are listed and never
  auto-deleted; thumbnails (320 px, upright, HDR tone-mapped) look right.
- A 5-minute, 2-person entry: open time (re-measure from stored candidates) and file size (~1.5-3 MB).
- VoiceOver: one element per row; largest Dynamic Type; Reduce Motion.

## Share diagnostics
- Results footer button opens a confirmation saying what is inside (keypoints only, no video, no paths).
- The system share sheet shows a `.squatdiag` file; AirDrop / Mail / Files save works; cancelling leaves nothing in tmp.
- On the Mac, `squat-cli --replay <file.squatdiag>` reproduces the on-device verdicts (also with `--track N`).
- File contains no video, file paths or user name.

## Recorder
- Finishing watchdog: with the writer never reporting, a foreground `.finishing` fails after 15 s with a writer
  failure and discards the clip; a normal stop finishes well inside it (cold camera, hot phone, 5-minute clip).
  Backgrounded stops keep the background-task expiry instead.
- Rapid A -> B -> A camera switch: a failing second switch reverts to the last confirmed camera, preview stays upright.
- Free-space read is throttled (one per 2 s): Start still refuses on low space; running low mid-recording is caught
  within a couple of seconds.

## Framing guide timers
- `raiseAfter` 0.4 s and `readyAfter` 0.5 s (was 0.7 / 1.0); `thighWindow` stays 3 s. Judge on a live preview:
  warnings should feel prompt without flicker; "Ready" should not appear while still moving into place.
- Expected lag: issue appears ~0.8 s, "Ready" ~2.3 s after a clear. Check a brief problem does not flash a warning
  after it ended, and no flicker at the edges.
