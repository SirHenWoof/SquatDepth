# Compare two videos: device checklist

Covered by package tests on the Mac (fake players, and two real `AVPlayer`s on small generated clips), but NOT run on an
iPhone. No test taps a button, opens the cover, the pickers, a sheet or an alert, or runs `.onChange`; those only run in
the app.

## Sync
- Two real clips: the bottoms of rep 1 meet at the same moment. Check by eye and with a slow-motion recording of the
  screen; more than about one frame apart is a bug.
- After play, pause, seek while playing, scrub and release, frame step, a row tap, a nudge and a new alignment.
- Pause and play ten times in a row: no growing offset, and neither side plays alone.
- Seeking while playing plays on. A "paused" that lasts under 0.1 s is ignored on purpose; if playback still stops by
  itself after a seek, the phone needs a longer delay (`AVPlayerAdapter.pauseConfirmationDelay`).
- Different frame rates (30 with 60, 120 or 240 fps slow motion) and different lengths: the shorter side holds its last
  frame ("Holding last frame") while the other plays on, then both stop.
- Trimmed clips: no drift across a join on either side.
- An incoming call, Siri, unplugged headphones: both sides pause together. Both videos stay muted. Note whether music from
  another app keeps playing.

## Heat, memory and time
- Two 4 to 5 minute clips: temperature, peak memory with both results on screen, no memory warning. Compare with one clip.
- Time for both analyses; the second waits for the first ("Waiting for the other video...").
- Two overlays and two videos play smoothly at 60 and 120 Hz.
- Open and close the comparison five times: memory returns to where it was.
- The screen stays awake while loading or analyzing, also during a Photos export, and may sleep again afterwards.

## Sources
- HDR, Dolby Vision, 4K60 and ProRes, also paired with an SDR clip: both decode, play together and look right.
- Two iCloud-only videos from Photos at the same time: each side shows its own percent, Cancel stops only that side, and
  each video lands on its own side.
- Swap the sides during a Photos export: the export goes on, in its new place.
- Files, including iCloud Drive; the same video on both sides; portrait next to landscape.
- Low storage when picking the second video: only that side fails, the first one goes on.
- Close during an export, an import and an analysis: nothing is left in the app's tmp folder.

## Screen
- The Photos and Files pickers open from either side inside the cover.
- Choose person and Change person: the sheet names the video. Closing it (Cancel or swipe) returns to the results, or to
  "Choose who to analyze." when there are none yet. The sheet may look empty for a moment while it slides away.
- Change person, choose someone (or "None of these"), Replace that side, then pick a clip with several people: the side
  only says "Choose who to analyze."; the picker does not open by itself, also while the other side's Photos or Files
  sheet is open.
- A row tap scrolls back up to the videos. Close asks only while something is loading or analyzing.
- Closing the cover shows the start screen without a flash. The recorder and the single-video flow work as before.
- iPad, and the narrowest iPhone (also with Display Zoom on): nothing runs off the right edge, and "Show overlay" goes on
  its own line when it does not fit beside the play and step buttons; the same at the largest standard text sizes.

## Backgrounding
- Lock the phone or go home during the first analysis, while the second waits, and during playback: the analysis goes on
  after returning, playback stays paused, and nothing is lost.
- If iOS ends a run in the background, only that side says so and offers "Analyze again".
- Control Center and a notification pull-down pause playback but not the analysis.

## History
- Each video gets its own entry; a changed person updates that entry. Close right after the second result: both entries
  are complete, also with "Keep videos in history" on.

## Accessibility
- VoiceOver: every slot, video, marker, button and row says Video A or Video B. Status changes and failures are announced
  with the name, and progress does not talk over everything else. Order: Video A, Video B, transport, alignment, table.
- VoiceOver: a side that finishes says "Video A: Ready" once, also while the other one is still analyzing, and again
  after Change person. A swap never says "Ready".
- Voice Control: "Tap Replace video" offers both sides by number.
- Largest text on a narrow phone: nothing cut off, the table goes one side under the other. The Mac tests render this
  screen but macOS does not enlarge the text, so only a phone shows it.
- Differentiate Without Color, Reduce Motion (the row tap jumps without animation), dark mode.
