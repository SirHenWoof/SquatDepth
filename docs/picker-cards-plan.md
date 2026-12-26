# Person picker cards plan

Branch `feature/picker-cards` (from main d931cee). User chose "Both": a card per person at their own best moment, plus "See full frame" per card. All six decisions at the end use the recommended defaults (approved by the main agent; none touches Phase, persistence or analysis).

## What I read (facts the plan rests on)
- SubjectPicking.swift (SquatPipeline): `pickableTracks`, `pickerFrame(for:in:config:)`, `PickerFrame{basis, frameIndex, present, missing}`, private `strongestSquatter`, and `repWindow(_:) -> (window, bottom)?`. `repWindow` is `static`, internal, so a new file in the same module can call it. `bottom` is already the deepest-squat frame; `tallestFrame` and `personHeight` are private.
- PersonPickerPresentation.swift: `Person{frameTime, isInSharedFrame}` and `frame`/`frameTime` all derive from the single `PickerFrame`.
- PersonPickerLayout.swift: its init takes `presentation.frame`. `outline(of:in:)` is private, with `padFraction` 0.06 and `headroomFraction` 0.12.
- PersonPickerView.swift: shared picture, thumbnail strip, list (the VoiceOver path), `loadShared` / `loadThumbnails`.
- FrameImageProviding: upright frame, long side <= 1280, forced SDR, cancellation-aware.
- DebugWriter.pickerSummary: prints the `pickable:`, `picker frame:` and `picker basis:` lines.
- I did not open the three test files or Copy-lint beyond grep. Test-file names below follow the existing pattern.

## Design decisions baked into the plan
1. The shared frame goes away from the app flow. The cards are the buttons (each is one VoiceOver element), so the old list and thumbnail strip would only duplicate them and are dropped.
2. `PickerFrame`, `pickerFrame` and their T4.3 tests stay untouched in SquatPipeline. The debug output and the CLI tests still use them. They become unused by the app.
3. No change to `Phase`, `PhaseReducer`, `AnalysisViewModel` or `PlaybackModel`. The full-frame view is in-view state inside `PersonPickerView`, not a new phase or a sheet. `.rebuilding`, last-pick-wins, Change person and "None of these" are therefore untouched.
4. Crops are computed in pure upright-normalized space, then mapped to the pixel size of the image actually returned (never an assumed 1280). Boxes come from the same file's upright decode as the image, so a front-camera clip needs no extra mirroring. This is checked on a device.

## Shared API contract (so tester and ui-engineer can start in parallel)
```swift
// SquatPipeline, new
public enum CardFrameBasis: Sendable, Equatable { case deepestRep(window: ClosedRange<Int>), clearest }
public struct CardFrame: Sendable, Equatable { public var frameIndex: Int; public var basis: CardFrameBasis }
extension SubjectSelection {
  public func cardFrames(for pickable: [TrackID], clipFrameCount: Int, config: Config = Config()) -> [TrackID: CardFrame]
  public func cardFrames(for pickable: [TrackID], in candidates: CandidateSet, config: Config = Config()) -> [TrackID: CardFrame]
}
```

## Tasks (tests first inside each task; the tester writes the tests before the engineer implements)

### T1. Pure per-person best frame (cv-engineer) [no device]. Parallel with T3.
Files:
- New: `Packages/SquatPipeline/Sources/SquatPipeline/SubjectCardFrames.swift`
- New: `Packages/SquatPipeline/Tests/SquatPipelineTests/SubjectCardFramesTests.swift`
- `SubjectPicking.swift` stays unchanged. If `personHeight` / `tallestFrame` are needed, relax them from `private` to internal (the only edit allowed there, with no behaviour change).

Rule, per pickable id:
- If `scores[id].squatMotion` is finite and >= `config.minSquatMotion` AND `repWindow(track)` is non-nil, the frame is `repWindow.bottom` with basis `.deepestRep(window)`.
- Otherwise it is the "clearest" frame, with basis `.clearest`. Order of tie-breaks:
  1. Largest finite person-box height.
  2. Highest detection confidence (cv-engineer: check which per-detection confidence field exists, for example mean joint confidence; if none, skip this step and say so).
  3. Nearest the clip midpoint, `Double(clipFrameCount - 1) / 2`.
  4. Lowest index.
- Ids not in `tracks`, repeats, and tracks with no detections are dropped, as `pickerFrame` does. The result is independent of the `tracks` array order.

Acceptance tests:
- A squatting track returns the bottom frame of its deepest rep, with basis `.deepestRep` and the same window as `repWindow`.
- A track with squatMotion exactly equal to `minSquatMotion` counts as squatting (the gate is inclusive).
- A track just below the gate falls to `.clearest`, even when `repWindow` is non-nil.
- A squatting track with fewer than 5 hip+knee samples (`repWindow` nil) falls to `.clearest`.
- Two squatters in one clip get DIFFERENT frames, each at its own bottom. Their cards are not tied to the strongest squatter's frame the way `pickerFrame` is.
- `.clearest` picks the tallest box.
- A box-height tie goes to the frame nearer the midpoint, then to the lower index.
- A NaN or missing box ranks last and never crashes.
- If every frame has a non-finite box, a frame is still returned (the lowest index tie-break).
- If a confidence field exists: a height tie goes to the higher confidence (otherwise this test is omitted).
- The midpoint tie-break uses `clipFrameCount`. `cardFrames(for:in:)` equals `cardFrames(for:clipFrameCount: candidates.candidates.count)`.
- Empty pickable returns `[:]`. Unknown ids are dropped. A shuffled `tracks` array gives an equal result.
- Existing `SubjectPickingTests` and `CLITrackChoiceTests` stay green unchanged.

### T2. `squat-cli --debug` card lines (cv-engineer) [no device]. After T1.
Files:
- `Packages/SquatPipeline/Sources/SquatPipeline/DebugWriter.swift` (extend `pickerSummary`)
- New tests `Packages/SquatPipeline/Tests/SquatPipelineTests/CardFrameSummaryTests.swift`, or an addition to `CLITrackChoiceTests.swift` if its fixtures are reusable.

Output: after the `picker basis:` line, and only when >= 2 tracks are pickable, one line per pickable track in `pickable` order.
- Squatting track: `card frame: track 1 frame 57 (t=1.900s) basis deepest rep (frames 40-80)`
- Otherwise: `card frame: track 2 frame 12 (t=0.400s) basis clearest`
- The time comes from the same `poseFrames` / `trace` lookup as the `picker frame:` line, with `?` if unavailable.

Acceptance tests:
- Lines appear for a 2-person synthetic clip and match the expected text exactly.
- No card lines when < 2 pickable (summary is byte-identical to today).
- A frame time of `?` is shown when the index is out of range.
- The card lines do not change the `picker frame:` / `picker basis:` lines.
- `--json` stdout is unchanged. Add a test or assertion that the JSON key set is the same.
- CLAUDE.md's `--debug` bullet is updated in T6.

### T3. Card crop geometry + layout generalised to any frame (ui-engineer) [no device]. Parallel with T1 (only needs `NormalizedBox`).
Files:
- New: `Packages/SquatUI/Sources/SquatUI/Overlay/PersonCardCrop.swift`
- New: `Packages/SquatUI/Tests/SquatUITests/PersonCardCropTests.swift`
- Edit: `Packages/SquatUI/Sources/SquatUI/Overlay/PersonPickerLayout.swift`
- Edit: `Packages/SquatUI/Tests/SquatUITests/PersonPickerLayoutTests.swift`

**PersonCardCrop** (pure): `static func rect(forBox: NormalizedBox, imageSize: CGSize) -> CGRect?`. It returns an integer pixel rect with a top-left origin, inside the image.
- Input is Vision-style normalized (y up) on an UPRIGHT frame. The output flips y.
- Pad `cardPadFraction` 0.15 per side, plus the existing head room 0.12 of box height upward. Grow the short axis to a fixed card aspect of 3:4 (w:h) about the padded box centre.
- Then shift into the image bounds. If the rect is bigger than the image on an axis, shrink it to the largest in-bounds rect of that aspect that keeps the box centre as far as possible (the box may then be clipped).
- Minimum crop height is 25% of the image height (a distant person is not an extreme zoom of noise). Outward rounding to integer pixels, clamped.
- nil for a non-finite, inverted or empty box, a box fully outside the frame, or an image size <= 0.
- Extract the existing private pad/head-room math from `PersonPickerLayout` into a shared internal helper (`PersonPickerLayout.paddedBox`, or similar). Layout constants and behaviour stay unchanged.

**PersonPickerLayout** (generalised):
- Add `init(people: [PersonPickerPresentation.Person], frameIndex: Int, selection:, viewSize:, contentAspect:)`. It outlines every given person whose track has a finite box at `frameIndex`.
- The old `init(presentation:...)` is kept for now as a thin wrapper over the new one, so T3 compiles alone. T5 removes it.

Acceptance tests:
- A centred box returns a rect of aspect 3:4 (+-1 px) that contains the padded box.
- Head room is present: the top margin is at least 0.12 x box height when space allows.
- A box at the top edge shifts the rect down, and its top edge is exactly 0.
- A box at each of the 4 edges and 4 corners gives a rect inside the image.
- A box taller than the image gives the full height, with the width derived from the aspect and the centre kept as far as possible.
- A tiny box gets the minimum 25% height.
- A wide squat-bottom box (width > height) still gets a 3:4 rect.
- A landscape image (1280x720) and a portrait image (720x1280) both work. The mapping is correct for a pixel size other than 1280 (for example 2560x1440), which proves that actual size is used.
- Y flip: a Vision box at the bottom of the image (y near 0) gives a rect at the bottom of the pixel space.
- Garbage inputs (NaN, inf, inverted, empty, outside, zero-size image) return nil, never trap.
- Layout, new init: outlines for people at frame F are the same as the old init gave for a `PickerFrame` at F.
- Layout, new init: a person without a box at F gets no entry.
- Layout, new init: `hitTest` works as before (all existing layout tests stay green via the wrapper).

### T4. Presentation model + card image loader (ui-engineer) [no device]. After T1 and T3.
Files:
- Edit: `Packages/SquatUI/Sources/SquatUI/Presentation/PersonPickerPresentation.swift`
- Edit: `Packages/SquatUI/Sources/SquatUI/Services/FrameImageProviding.swift`
- Edit: `Packages/SquatUI/Tests/SquatUITests/PersonPickerPresentationTests.swift`
- New: `Packages/SquatUI/Sources/SquatUI/Services/PersonCardLoader.swift`
- New: `Packages/SquatUI/Tests/SquatUITests/PersonCardLoaderTests.swift`
- Any test fakes of `FrameImageProviding` need a one-line fix only if the protocol change forces it. The addition below is source compatible.

**Presentation**
- `Person` gains `card: Card?` (`frameIndex`, `time` as a player time via `playerTime`, `basis: CardFrameBasis`, and the box at that frame as `NormalizedBox?`).
- `isInSharedFrame` and `frameTime` on `Person` are removed. `presentation.frame` and `presentation.frameTime` are removed.
- Add `fullFrame(for personID:) -> FullFrame?`: `frameIndex`, `time`, `people` = everyone with a detection at that frame (presentation order, same numbers and colours), and `focus` = the card person.
- Numbers and colours are unchanged (median-x order; `colorIndex = number - 1`). `showsNoneOfThese` and `returnsToResults` are unchanged.
- It uses one `SubjectSelection.Config()` for both `pickableTracks` and `cardFrames`.

**FrameImageProviding**
- Add `image(at:in:maximumDimension:)`, plus an extension default that forwards to the 1280 call. This keeps existing fakes compiling.
- The Live provider uses 2560 for cards. At 1280 a distant person is about 190 px tall after the crop, which is too soft.

**PersonCardLoader** (`enum`, static):
- `loadCards(for:videoURL:provider:onEach:) async`. Groups cards by `frameIndex` so each distinct frame is grabbed ONCE, even if two cards share it. Cards are produced sequentially in presentation order. Per card it crops via `PersonCardCrop` and redraws into a fresh `CGContext`.
- The redraw matters because `CGImage.cropping(to:)` keeps the whole parent image alive. After each grab the full image is released, so at most one 2560 frame is alive at a time.
- Delivers `.loaded(CGImage)` or `.failed` for each person. A failure is per card and does not affect the others.
- `loadFullFrame(for: FullFrame, ...) -> ImageState`: one grab at 1280 on demand. It does not reuse the card image, to avoid holding full frames in memory.

Acceptance tests:
- Presentation: a deepest-rep person's card frame equals `cardFrames` and its time equals `candidates.times[i] + originalStartTime`.
- Presentation: an out-of-range index gives `card.time == nil`.
- Presentation: two people at different frames get different `time`s.
- Presentation: number, label, position and colourIndex are unchanged from before.
- Presentation: `fullFrame(for:)` lists exactly the people detected at that frame. The focus person is always included. An unknown id returns nil.
- Presentation: a clip with < 2 pickable has no people.
- Loader: N cards at N distinct frames means exactly N provider calls.
- Loader: two cards sharing a frame means ONE provider call and two crops.
- Loader: a nil `card.time` means no provider call and a `.failed` card.
- Loader: a provider error on card 2 gives `.failed` for card 2 while cards 1 and 3 still load.
- Loader: cancelling the task after card 1 stops further provider calls. The fake provider counts calls and suspends. No `onEach` is delivered after cancel.
- Loader: a crop that comes back nil (garbage box) gives `.failed`.
- Loader: the delivered image size equals the `PersonCardCrop` rect size scaled to the returned image's actual pixel size.
- Loader: the `maximumDimension` passed is the card value.
- Loader: the full-frame request is made with time = `FullFrame.time`.

### T5. The view, Copy and accessibility (ui-engineer) [no device for tests; device checks below]. After T4.
Files:
- Edit: `Packages/SquatUI/Sources/SquatUI/Views/PersonPickerView.swift`
- Edit: `Packages/SquatUI/Sources/SquatUI/Presentation/Copy.swift`
- Edit: `Packages/SquatUI/Tests/SquatUITests/PersonPickerViewTests.swift`
- Edit: `PersonPickerLayout.swift` and its tests (remove the old init wrapper).
- Caller (RootView) edits only if the init signature changes. Prefer keeping the signature.

**Cards mode**
- A grid (2 columns; 1 column at accessibility Dynamic Type sizes) inside the existing ScrollView.
- Each card shows the crop, with the colour border and the number badge reused from `NumberBadge`, plus the label text.
- A loading card shows a spinner. A failed card shows a dark tile with the number badge and the label, and is still tappable.
- Tapping the card calls `select(id)`; it is disabled while `isRechoosing` and at 0.5 opacity, as today.
- A visible "See full frame" button under each card (>= 44 pt, a separate button, hidden from accessibility).
- "None of these" bottom inset and the rechoosing indicator are unchanged.

**Full-frame mode** (in-view `@State fullFrameFor: TrackID?`)
- Shows the frame at that card's time with `PersonPickerLayout` outlines for everyone present, with a single-tap overlay, today's behaviour.
- A "Back to people" button. Picking from it calls `onChoose`.
- Cancelling or backing out cancels its load.
- Fixed image area is 3:4 for cards.
- `.task` is keyed so cards load once, and a re-render does not restart them.

**Copy (new strings only in Copy.swift; the copy-lint test must stay green)**
- `personPickerInstructions` becomes "Tap a person to analyze."
- New: `seeFullFrameButton` = "See full frame", `backToPeopleButton` = "Back to people", `fullFrameInstructions`, `cardUnavailable` (a short label for a failed card), `personCardAccessibilityHint`.
- Remove `personNotInPictureHint`, `pickerImageUnavailable` (if unused) and any unused string, so the copy-lint test does not flag dead entries (check how the lint treats unused keys).

**Accessibility**
- Each card is one element: `.accessibilityElement(children: .ignore)`, the label from `personAccessibilityLabel(number, position:)`, a `.isButton` trait, the default action = choose, and `.accessibilityAction(named: Copy.seeFullFrameButton)` = open the full frame.
- The images, the badge and the visual "See full frame" button are `accessibilityHidden`.
- In full-frame mode the outlines are hidden and one element per present person (as today's list) plus "Back to people" is the VoiceOver path.
- Colour is never the only signal: the number badge stays. Large Dynamic Type works through the 1-column grid inside the ScrollView.

Acceptance tests (pure seams, the existing pattern: pinned `rows` / `cards` etc.; smoke renders for the rest):
- `cards` has one entry per person with the correct colour, label, accessibilityLabel, and an enabled flag that is `!isRechoosing`.
- The accessibility action list for a card is exactly [choose (default), "See full frame"].
- `select(id)` calls `onChoose` once, and not while rechoosing, and not for an unknown id.
- Open full frame sets the mode; `back` clears it; opening is allowed while loading. Whether it is allowed while rechoosing: disabled (a test pins it).
- `handleTap` in full-frame mode picks the person under the point via the layout, not while rechoosing, and not before the image is loaded.
- The failed card state is still selectable.
- Image states per card: loading, loaded, failed.
- Smoke renders (default, large Dynamic Type, rechoosing, all failed, full-frame mode, 6 people) do not crash.
- Copy-lint passes, with no raw strings in the view.
- Old-API tests (`thumbnailPeople`, `loadThumbnails`, `rows` hints) are removed or replaced.

### T6. Docs and device checklist (ui-engineer, or the main agent) [no device]. After T5.
Files:
- `CLAUDE.md`
- Device checklist: a new "Person picker cards" section. Check whether the picker items live in CLAUDE.md's device-only bullet, `docs/m5-device-checklist.md`, or both, and update where they are.

CLAUDE.md edits:
- Architecture / Presentation bullets: `SubjectSelection.cardFrames`, `CardFrame`/`CardFrameBasis`, `PersonCardCrop`, `PersonCardLoader`, the generalised `PersonPickerLayout`.
- Behaviour policy: replace "one frame with numbered, coloured outlines, thumbnails for people not in that frame, a button list" with the cards flow. Keep "None of these", the `.rebuilding` flow, last pick wins, and median-position numbering.
- State plainly that `pickerFrame` / `PickerFrame` are now only used for debug.
- Add the `--debug` `card frame:` line.

Acceptance: grep shows no stale "thumbnail" / "button list" claims; the copy matches the code; the final full run of `swift test` on SquatCore, SquatPipeline and SquatUI plus the `xcodebuild build` all pass.

## Parallelism
- T1 and T3 in parallel (disjoint packages and files).
- T2 after T1. T2 can overlap T4/T5 (different package).
- T4 after T1 and T3.
- T5 after T4.
- T6 last.

## Device-only checks (add to the checklist, none verified by tests)
- Time to all cards on a 4K / HEVC / HDR clip (up to 6 sequential grabs at 2560 max).
- Peak memory during card loading (one full frame at a time).
- Crop alignment (person centred, head not cut) on portrait, landscape and rotated clips, and on a front-camera recording from the recorder (mirroring).
- Legibility of a small or distant person's card.
- Full-frame outlines line up with the picture at the card's moment, and tap accuracy.
- VoiceOver: one element per card, the "See full frame" rotor action, and the outlines hidden.
- Largest Dynamic Type with 1 column and 6 cards; scrolling.
- Leaving the picker mid-load stops the generator.
- Change person from results, then pick, then the `.rebuilding` look; ambiguous clip then pick, none or reset during a re-run; backgrounding with the picker open.
- People entering/leaving (a card moment where the person is partly occluded).
- Nothing left in tmp.

## Decisions for the user (none is hard to reverse; no Phase, persistence or analysis change)
1. Drop the old list and thumbnail strip, because the cards are the buttons and the VoiceOver path. Recommended: yes. The alternative is to keep a list as well, which duplicates the VoiceOver elements.
2. Keep `pickerFrame` / `PickerFrame` in SquatPipeline as debug-only. Recommended: keep for now and delete later, so the T4.3 tests and debug lines stay stable.
3. Card grab resolution 2560 (instead of 1280) with a crop redraw. Recommended: yes. It adds a protocol method with a default, so existing fakes are unaffected.
4. Full-frame view as an in-view state, not a sheet or a new `Phase`. Recommended: in-view, so the reducer is untouched.
5. "Clearest" tie-break uses person-box height, then detection confidence if a field exists, then the midpoint. Confirm the user is happy that box size, not keypoint confidence, comes first.
6. Card aspect 3:4 (portrait) with a minimum crop height of 25% of the frame. Recommended default; easy to change later (constants in `PersonCardCrop`).
