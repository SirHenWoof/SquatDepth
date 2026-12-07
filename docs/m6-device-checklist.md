# Milestone 6 device checklist

Everything in the main sections is merged on `feature/polish-m6` and covered by package tests, but has NOT run on a
device. Check on an iPhone before merging `feature/polish-m6` to main. Long-clip performance work (T2.2-T2.4) is
blocked on the user's 2/3.5/5-minute clips (T0.2) and is not covered here. Recording items from M5 stay in
`docs/m5-device-checklist.md`.

The last section lists checks for work that is NOT merged yet (T1.3, T1.4b, T3.4+T3.6). Move each item into its
section when its branch lands, and drop any that do not land.

## Imports: staging and space
- Staging: a large Photos original (4K/HDR/ProRes) is moved into the workspace when possible, copied otherwise;
  peak disk use is about 1x (move) or 2x (copy) the file size.
- Low storage: the import fails with the "not enough space" message and its "Free up space" action, with no
  `<uuid>` folder left behind. Check the boundary (just enough space passes) and a Files import as well as Photos.
- Failure screens: each failure shows its own message and one action, "Free up space" (not enough space) or
  "Choose another video" (everything else). A failure always discards the working copy, so there is no retry
  there; "Analyze again" appears only on the cancelled and interrupted screens.
- Zero-byte, renamed text, truncated and audio-only files show unreadable / no video track, never a partial verdict.

## Background during analysis (pause / resume)
- Lock or go home mid-analysis: Vision work pauses; returning resumes where it stopped and finishes with the
  same verdicts as an uninterrupted run. Notification pull-down / Control Center (`.inactive`) does not pause.
- Check progress and the "Analyzing..." stage both survive; the screen stays awake while processing.
- If iOS kills or fails the run after a background episode: the "Analysis interrupted" screen offers
  "Analyze again" on the kept working copy (no re-import, no new copy in tmp); Reset discards it.
- Cancelled run: "Analyze again" re-runs on the kept copy; it is hidden when no working copy was kept.
- Long clip (2-5 min): background for 30 s, 5 min, and long enough for the app to be suspended.
- Nothing left in tmp after reset / cancel / failure / relaunch.

## History store (saving only; there is no list on screen yet, see the last section)
- Every finished result is saved without any action; a re-pick (Change person) updates the same entry.
- Failed, cancelled and interrupted runs save nothing; "None of these" is saved as shown.
- Persistence: entries survive force-quit and relaunch (inspect Application Support/History in the app container);
  `.staging` leftovers are swept before the first save of each launch.
- Backup exclusion: Application Support/History is excluded from iCloud/iTunes backup; confirm with a device
  backup or `isExcludedFromBackup` on the folder.
- Videos are not kept (the keep-videos setting has no UI yet, so it is always off): entries hold `entry.json`,
  `candidates.sqdc` and `thumb.jpg` only. Thumbnails (320 px, upright, HDR tone-mapped) look right.
- A 5-minute, 2-person entry: file size (~1.5-3 MB).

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
- `raiseAfter` 0.4 s and `readyAfter` 0.5 s (were 0.7 / 1.0); `conditionWindow` 1.0 s, `clearAfter` 1.2 s,
  `minDisplay` 1.5 s and `thighWindow` 3 s unchanged. Judge on a live preview: warnings should feel prompt without
  flicker; "Ready" should not appear while still moving into place; a brief problem should not flash a warning
  after it ended. No end-to-end lag is pinned by tests, so there is no expected number: note what you see.

## Not merged yet (check once the branch lands)
- T1.3 (`PhotoLoadModel`, branch `m6/T1.3`): a large or iCloud-only Photos video shows a percent while downloading,
  indeterminate when the system reports none. Cancel during the download really stops the transfer, the screen
  returns, busy state clears, a late completion is ignored, nothing is left in tmp. Until then the Photos load
  shows an indeterminate spinner and Cancel only cancels the load task (whether the transfer stops is unverified).
- T1.4b (`AnalysisFailure.tooShort` / `.tooLong`, `VideoProbe` called from `LiveVideoAnalyzer`, branch `m6/T1.4b`,
  tests and stubs only so far): a clip under 2 s shows "too short", exactly 2 s analyzes; a clip over 10 minutes
  shows "too long" and is rejected before Vision runs; both offer "Choose another video".
- T3.4+T3.6 (`HistoryListView`, `HistoryListModel`, `UserDefaultsHistorySettings`, branch `m6/T3.4+T3.6`):
  - List on the import screen: swipe delete, "Delete all" with confirmation, empty state, total size, unreadable
    rows listed and never auto-deleted; VoiceOver one element per row; largest Dynamic Type; Reduce Motion.
  - Detail (merged in T3.5 but reachable only from the list): tapping an entry row (chevron) pushes it, unreadable
    rows do not open; Done, the back button and swipe-back return to the list and stop the player; a delete from
    the detail returns to the list with the row and storage line updated (package tests call the `onDeleted`
    closure directly; the `.onChange` that fires it only runs on a device); the "re-measured
    with the current version" note appears only after a pipeline version change; no Change person. Open time for
    a 5-minute, 2-person entry (re-measure from stored candidates).
  - "Keep videos in history" toggle: off by default. Off: detail shows results and "Video not kept". On: new
    entries keep their video and play with the overlay; total size includes it. Turning it off should affect only
    sets saved afterwards (the setting is read at save time; no test pins that existing videos survive): confirm
    that videos saved while it was on still play after turning it off.
