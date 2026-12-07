# Milestone 5 device checklist

Everything here is code complete and covered by package tests plus simulator/device builds, but has NOT run on a
device. Check on an iPhone (and an iPad for orientation) before merging `feature/recording-m5` to main.

## Person picker (after analysis)
- IMG_7330 / IMG_7510 imported: the picker appears; picking the lifter gives reps (compare `squat-cli --track N`).
- Cards: one per person, each a close-up at that person's own moment (`squat-cli --debug` `card frame:` lines say
  which frame); the lifter's card is at the bottom of their squat; centred, head intact, legible when distant.
- Card and full-frame grab time, peak memory and HDR tone-mapping on 4K/HEVC/HDR clips (up to 6 grabs at 2560 px);
  leaving the picker mid-load stops the generator.
- See full frame: the picture lines up with the outlines (portrait, landscape, rotated, front camera, non-zero
  start time); taps pick the nearest person; Back to people; quick card / full frame / back switching shows no
  stale picture; a failed picture shows "Picture unavailable" and the buttons still work.
- Taps: small/distant people (44 pt targets), overlapping people go to the nearest, taps inside the ScrollView.
- VoiceOver: one element per card with the "See full frame" action (the visible button is not read); in full
  frame one button per person plus Back; cards read as dimmed while re-choosing.
- Largest Dynamic Type: one column of cards, scrolling, "None of these" reachable.
- Change person -> pick: the video stays on screen (`.rebuilding`), scrubber and play greyed, nothing reloads.
- Ambiguous clip -> pick / None of these / reset during a re-run; nothing left in tmp; up to 6 people, people
  entering and leaving between card moments; backgrounding with the picker open (cards or full frame).

## Recording: camera and file
- Permission prompt; denied screen's Open Settings and Import instead; restricted screen.
- Preview upright on both cameras, after a switch and after a failed switch is reverted; front preview mirrored, file not.
- Recorded file: 1080p 420v, fixed 30 fps (also in low light), SDR (not HLG), HEVC, no audio; plays upright in results.
- Center Stage stays off; reaction effects / Studio Light (user-controlled) do not alter the file.
- Phone flat or landscape when the camera starts: rotation is read once at setup.
- A 60-frame (2 s) clip is kept; under 2 s shows "too short".
- 5-minute recording: auto-stop at 5:00, warning at 4:30, no dropped frames, camera buffer pool not starved,
  memory and thermals OK; re-importing the clip is fast with no doubled disk use (APFS clone).
- Low storage: Start refuses; space running out mid-recording finishes normally.
- First-frame latency vs the 5 s writer-start watchdog (cold camera, encoder warm-up, hot phone).

## Recording: interruptions and lifecycle
- Phone call, Siri, Control Center / notification pull-down (must NOT cancel a countdown), lock, home screen,
  Split View / multitasking, system pressure.
- Mid-recording interruption: clip finished in a background task and offered ("Analyze what was recorded").
  HEVC finish inside the ~30 s background window; expiry discards cleanly.
- Stop then background: the clip is handed over only after returning to the app.
- Resume after an interruption: `.interruptionEnded` then `.configured`; explicit restart does not fight AV's resume.
- Runtime error: one silent restart (a gap is counted in the clip's duration), then the failure screen.
- Retry/discard while an interruption is still on (shows configuring until it ends).
- No foreground watchdog if the writer never reports while finishing.
- Rapid double camera switch: a failure of the second switch is not reverted.
- Screen stays awake while the recorder is open; idle timer restored on close.
- Nothing left in tmp after cancel, discard, too-short, analysis, reset, relaunch.

## Framing guide (live)
- All thresholds are starting values, unvalidated on live Vision output.
- Lag: issue appears ~1.1 s, clears ~1.8 s, "Ready" ~2.8 s after a clear, "Too far" ~4 s after stepping back;
  a 0.6-1.1 s problem can warn just after it ended.
- One spurious tall reading can hold "Too close" for 3 s.
- Readable at ~3 m; no flicker; guide slows to 2 Hz when hot, pauses when critical, follows a camera switch.
- `VolumeStorageChecker.freeBytes` runs on the main actor every tick: watch for stalls.

## Accessibility and layout
- VoiceOver: framing banner one element; record button label/hint/value; elapsed time spoken ("4 minutes, 30 seconds");
  4:30 warning announced; whether each countdown number is spoken.
- Largest Dynamic Type: outcome, permission and import screens scroll; preview controls reachable on an SE-size phone.
- Reduce Motion (countdown has no scale animation), Differentiate Without Color.
- iPad stays portrait (`UIRequiresFullScreen` is deprecated on iOS 26 and may be ignored).
- No white flash when the recorder closes.
