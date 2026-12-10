# Milestone 6 device checklist

Everything in the main sections is merged on `feature/polish-m6` and covered by package tests, but has NOT run on a
device. Check on an iPhone before merging `feature/polish-m6` to main. Long-clip performance work (T2.2-T2.4) was
replaced by `docs/long-clip-perf-plan.md` (on `feature/long-clip-perf`, measured on the Mac with stand-in clips);
its phone checks are the last section, "Long clips: prefetch and scout-and-focus". Recording items from M5 stay in
`docs/m5-device-checklist.md`.

## Imports: staging and space
- Staging: a large Photos original (4K/HDR/ProRes) is moved into the workspace when possible, copied otherwise;
  peak disk use is about 1x (move) or 2x (copy) the file size.
- Low storage: the import fails with the "not enough space" message and its "Free up space" action, with no
  `<uuid>` folder left behind. Check the boundary (just enough space passes) and a Files import as well as Photos.
- Failure screens: each failure shows its own message and one action, "Free up space" (not enough space) or
  "Choose another video" (everything else). A failure always discards the working copy, so there is no retry
  there; "Analyze again" appears only on the cancelled and interrupted screens.
- Zero-byte, renamed text, truncated and audio-only files show unreadable / no video track, never a partial verdict.
- Clip length (T1.4b): under 2 s shows "too short", exactly 2 s analyzes; over 10 minutes shows "too long" and is
  rejected before Vision runs; both offer "Choose another video". A recorder clip right at 2 s (60 frames) may have a
  container duration slightly under 2.0 s and be rejected as too short: record several ~2 s clips and check.
- Photos download (T1.3): a large or iCloud-only video shows a percent while downloading (indeterminate when the
  system reports none; a local original may jump 0 -> 100%). Cancel really stops the transfer, the screen returns,
  busy clears, a late completion is ignored and its staged file removed, nothing is left in tmp. Also: whether
  `.onDisappear` fires when the recorder cover opens over ImportView; clearing the picker selection mid-export;
  VoiceOver reads "Photos download progress" with its value; largest Dynamic Type; screen stays awake.

## Background during analysis (pause / resume)
- Lock or go home mid-analysis: Vision work pauses; returning resumes where it stopped and finishes with the
  same verdicts as an uninterrupted run. Notification pull-down / Control Center (`.inactive`) does not pause.
- Check progress and the "Analyzing..." stage both survive; the screen stays awake while processing.
- If iOS kills or fails the run after a background episode: the "Analysis interrupted" screen offers
  "Analyze again" on the kept working copy (no re-import, no new copy in tmp); Reset discards it.
- Cancelled run: "Analyze again" re-runs on the kept copy; it is hidden when no working copy was kept.
- Long clip (2-5 min): background for 30 s, 5 min, and long enough for the app to be suspended.
- Nothing left in tmp after reset / cancel / failure / relaunch.

## History store
- Every finished result is saved without any action; a re-pick (Change person) updates the same entry.
- Failed, cancelled and interrupted runs save nothing; "None of these" is saved as shown.
- Persistence: entries survive force-quit and relaunch (inspect Application Support/History in the app container);
  `.staging` leftovers are swept before the first save of each launch.
- Backup exclusion: Application Support/History is excluded from iCloud/iTunes backup; confirm with a device
  backup or `isExcludedFromBackup` on the folder.
- Videos are not kept by default: entries hold `entry.json`, `candidates.sqdc` and `thumb.jpg` only. Thumbnails (320 px, upright, HDR tone-mapped) look right.
- A 5-minute, 2-person entry: file size (~1.5-3 MB).

## History list and detail (T3.4-T3.6)
- List on the import screen: swipe delete, "Delete all" with confirmation, empty state, total size, unreadable
  rows listed and never auto-deleted; VoiceOver one element per row; largest Dynamic Type; Reduce Motion.
- Detail: tapping an entry row (chevron) pushes it, unreadable
  rows do not open; Done, the back button and swipe-back return to the list and stop the player; a delete from
  the detail returns to the list with the row and storage line updated (package tests call the `onDeleted`
  closure directly; the `.onChange` that fires it only runs on a device); the "re-measured
  with the current version" note appears only after a pipeline version change; no Change person. Open time for
  a 5-minute, 2-person entry (re-measure from stored candidates).
- "Keep videos in history" toggle: off by default. Off: detail shows results and "Video not kept". On: new
  entries keep their video and play with the overlay; total size includes it. Turning it off should affect only
  sets saved afterwards (the setting is read at save time; no test pins that existing videos survive): confirm
  that videos saved while it was on still play after turning it off.
- iPad: the "Delete all" confirmation dialog placement.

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

## Trimmed playback and history video
Clips where trim to squats cut something (two sets with a long gap, or a long lead-in/out). Compare with the Mac
(`squat-cli --debug` lists the analysis windows).
- Passthrough export on real iPhone clips: HEVC, HDR (HLG) and Dolby Vision, portrait and landscape, 4K30 and
  4K60. The saved `video.mov` keeps HDR / Dolby Vision (check in the history player and by AirDropping the file
  out of the app container), the rotation (`preferredTransform`), and frame accuracy: the first and last frame of
  each segment match the source (step frame by frame across each join in history and in the live view).
- Edit-list pre-roll: segment starts that are not sync samples. No grey/garbled or repeated frame at the start of
  each segment, in the live composition and in the exported file; the exported duration equals the sum of the
  segments.
- Audio at joins: no click, pop or gap where segments meet; A/V stays in sync after each join (clips with audio:
  imports; recordings have none).
- Export time and disk: a 143 s 4K clip with two or three windows. Note the time from result to entry saved and
  the size of `video.mov` against the old full clone; peak free-space use during the export.
- Backgrounding mid-export (lock / home right after results appear, with Keep videos on): the export runs with
  NO background task, so the expected result is that the entry is saved without a video ("Video not kept"), or
  not saved at all if iOS kills the app; a trimmed video only if the export finished first. Never a broken
  video; nothing left in `History/.staging` after relaunch, also after a force-quit during the export.
- Re-pick (Change person) with Keep videos on: the entry's video is replaced by the new person's segments
  (`RENAME_SWAP` directory exchange on the device file system); a failure keeps the old video and its segments
  together. "Delete all" during an export or re-pick: the entry does not reappear.
- Composition build time when the results appear (2-5 minute clip, several windows): no long "Loading video";
  the same after Change person with new windows.
- Smooth playback across a join: no stall, black frame or audio gap; the periodic time observer keeps the
  readout moving through the join.
- Overlay sync across a join (ProMotion 60/120 Hz display, 4K60 source; also a 60 Hz phone): the skeleton lines up on the last frame before and the first frame after each join,
  while playing and when paused at a window boundary.
- Zero-tolerance seeks at joins: scrubbing onto a join, rep strip taps, "Show in video" and frame steps land on
  the right frame (the step from the last frame of one window goes to the first frame of the next).
- Scope switch ("Show full video" / "Show analyzed part") while playing, paused, mid-scrub and during
  `.rebuilding` (button disabled): the moment is kept (a gap snaps forward), playing resumes, no flicker to
  "Loading video". In the full video, frames outside the windows show only "Not analyzed".
- Change person mid-session on a trimmed clip: the player item is rebuilt with the new person's windows, the
  scope (trimmed or full) is kept, the playhead keeps its moment, and there is no flicker or stale overlay from
  the previous person; the scope button is visible but disabled while rebuilding (`.rebuilding`).
- Slow-motion clips (edit ramps; 120/240 fps from the Camera app): segment edges land on the right frames, the
  exported history video has the expected length, and the overlay stays in sync in the composition, the full
  video and the history video.
- First video track only: Cinematic and spatial clips play in the composition and the full video, and the
  history video matches the overlay.
- History: an entry with a trimmed video opens quickly, plays in sync, shows "Only the analyzed part of this video
  was saved." and no "Show full video". An entry saved before this change still plays the whole clip.
- Photos `.current` picks with non-standard timescales or a non-zero first PTS: the composition and the export
  line up with the overlay.
- Narrow phones (iPhone SE, 375 pt and 393 pt widths): the scope button has its own full-width line below the
  transport row and is fully visible; long labels wrap rather than truncate.
- Accessibility: VoiceOver reads the scope button (label, hint, value) and announces the change; the rep strip
  reads display times; a "Show in video" for a rep outside the saved video (an entry re-measured with different
  windows) is shown disabled and reads as dimmed. Largest Dynamic Type stacks the controls
  vertically with the scope button visible; Reduce Motion.

## Long clips: prefetch and scout-and-focus
On `feature/long-clip-perf` (`docs/long-clip-perf-plan.md`); measured on the Mac only. Setup: build the stand-ins on
the Mac with `swift tools/longclip/MakeStandIns.swift <IMG_7327.MOV> Fixtures/videos/long` (`long-2m22.mov` = IMG_7327
as is, `long-3m30.mov` = plus its first 68 s, `long-4m45.mov` = twice; about 420 / 620 / 840 MB, HEVC passthrough),
then AirDrop them to the phone (they land in Photos; also save one to Files to cover both import paths). The app
always runs both passes with scouting on, so compare with the Mac "auto" rows of the plan's final table (final build
on the Mac: about 21 s, 44 s and 54 s for the 2:22, 3:30 and 4:45 clips). Clips of 45 s or more are scouted (plain
pass on every 3rd frame, then both passes at full rate around the reps); shorter ones, including every committed
fixture, take the old full-rate path.
- Phone time for each stand-in: stopwatch from tapping the clip to the person picker, run each clip twice, and note
  the device, iOS version, battery level, Low Power Mode (off) and whether it was the first run after launch. Also
  note roughly when the bar passes 40% (the scout/focus hand-over).
- Thermals and memory on the 4:45 clip: Xcode memory gauge (or Instruments, VM Tracker) through the whole run: flat,
  not growing with clip time, the 4:45 peak within about 10 MB of the 2:22 one (Mac, both passes: 118 and 125 MB
  process-wide); no jetsam kill; touch temperature, any "iPhone needs to cool down", and `ProcessInfo.thermalState`
  before and after when the debugger is attached; a second back-to-back run is not much slower (thermal throttling).
- Progress across the two stages: one bar, the scout first (about the first 40%), then a short full-rate bridge stage,
  then the focus. It never moves backwards and reaches 100% only when detection ends, then "Analyzing...". Expected
  unevenness, not a stall: the bar's split assumes the focus is a quarter of the clip, but on the stand-ins it is
  about 60-90%, so after the hand-over the bar moves about 2-3x slower per percent than before it; on a clip with one
  short set it can jump forward at the hand-over instead. Note any pause of more than a few seconds with no movement
  (the plan and the merge run between stages).
- Cancel mid-scout (bar below about 35%) and mid-focus (above about 50%): the cancel is prompt, the cancelled screen
  appears, "Analyze again" re-runs the whole clip (scout included) and gives the same result, and nothing is left in
  the app tmp folder after reset.
- Background and return mid-scout and mid-focus (D1): the run pauses (`PauseGate` is awaited before every Vision call
  in every stage, bridges included) and resumes on return, or ends as interrupted with "Analyze again".
- Picker on a scouted clip: the stand-ins are ambiguous, so the picker opens (on the Mac, long-2m22 has three pickable
  people, cards at about 56 s, 89.5 s and 137 s). A card may come from a scout frame (one in three outside the focus);
  each card's picture shows the moment of its outline, close-ups are centred with the head intact, and "See full
  frame" lines up with the outlines. Picking the lifter (the person who squats at about 1:29) re-runs on the stored
  candidates and gives the Mac's `squat-cli --track 0` reps: 2:22 one uncertain rep at about 89.4 s (mirrored pass),
  3:30 one at about 89.5 s (plain pass), 4:45 two at about 89.4 s and 232.2 s (mirrored pass). Change person to
  another card and back gives the same reps again.
- Overlay on a scouted clip: inside the analyzed part the skeleton is drawn at full rate (the analysis windows lie
  inside the focus by construction), with no stutter at the window edges; "Show full video" shows only "Not analyzed"
  outside the windows.
- History: the entry from a scouted clip opens, re-measures from the stored merged set and shows the same reps; with
  Keep videos on, its trimmed video plays in sync. Share diagnostics, then `squat-cli --replay` on the Mac gives the
  same report as the app.
