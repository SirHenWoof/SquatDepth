# SquatDepth

An iPhone app that estimates how deep you squat from a video of your set. Everything runs on the phone: no account, no
server, and your videos are never uploaded.

> **An estimate, not a judging decision.** SquatDepth measures from a single phone camera, and body tracking can be
> wrong. Don't use it to settle a competition lift, and don't treat it as coaching or medical advice.

## Screenshots

*Coming soon.*

<!-- Put images in docs/screenshots/ and replace the line above with:
| Start | Results | Depth overlay | Compare |
|---|---|---|---|
| ![Start screen](docs/screenshots/start.png) | ![Rep results](docs/screenshots/results.png) | ![Skeleton and depth line](docs/screenshots/overlay.png) | ![Two videos side by side](docs/screenshots/compare.png) |
-->

## What it does

- **Import or record a set.** The built-in recorder has a countdown and live hints for placing the camera.
- **Finds each rep** and marks it as at depth, not at depth, or uncertain, with the knee angle, duration and a
  confidence level.
- **Draws the skeleton and depth line** over the video, and jumps to the moment that decided each rep.
- **Trims to the squats**, leaving out the walking around before and after.
- **Handles other people in the frame.** If it isn't clear who is lifting, it asks you to choose.
- **Compares two videos** side by side, lined up rep by rep.
- **Keeps a history** on the phone. Videos are not kept unless you turn that on.

## How it works

1. Apple's Vision framework finds body joints in the video frames, once normally and once mirrored. The app keeps
   whichever version tracks the lifter better.
2. The app follows each person through the clip and picks the lifter.
3. It smooths the hip movement and splits it into reps.
4. A rep is at depth when the hip stays below the top of the knee for at least 3 frames in a row and 0.1 seconds.
5. If the joints are hidden, or the measurement is too close or too weak to call, the answer is **uncertain**, not a
   guess.

The code is split into three Swift packages and a very small app:

| Part | Job |
|---|---|
| `Packages/SquatCore` | The squat maths: reps, depth, angles, confidence. Plain Swift. |
| `Packages/SquatPipeline` | Reads video, runs Vision, tracks people, records. Includes the `squat-cli` Mac tool. |
| `Packages/SquatUI` | All the screens and app logic. |
| `SquatDepth` | The app itself, which only starts `SquatUI`. |

## Build it

You need a Mac with a recent Xcode (built with Xcode 27.3) and an iPhone or iPad on iOS 18 or later. There is nothing
else to install.

1. Download the project and open `SquatDepth.xcodeproj`.
2. Select the **SquatDepth** target, then **Signing & Capabilities**. Choose your own team and change the bundle
   identifier to something of your own.
3. Connect your iPhone, select it at the top of the window and press Run.

To check that it compiles without signing:

```bash
xcodebuild build -project SquatDepth.xcodeproj -scheme SquatDepth -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO
```

The Xcode project is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen). You only need
XcodeGen if you change that file.

### Run the tests

The tests run on a Mac, without a phone or simulator:

```bash
swift test --package-path Packages/SquatCore
swift test --package-path Packages/SquatPipeline
swift test --package-path Packages/SquatUI --no-parallel
```

The real squat clips used in development are private and not included, so tests that need them are skipped.

### Try it on a video from the command line

```bash
swift run --package-path Packages/SquatPipeline squat-cli path/to/squat.mov
```

## Limits

- **Depth is approximate.** Vision reports a hip joint, not the hip crease that judges look at.
- **Camera angle matters.** Film from the side or at about 45°. From the front or behind, depth is much less reliable
  and the app warns you.
- **Plates, racks and baggy clothes can hide the hip or knee**, which leads to more uncertain reps.
- **It has been checked against only a handful of real clips.** Confidence levels have not been validated on a large set.
- **Some features are not fully tested on a phone**, including parts of recording, history, very long or
  high-resolution clips, and accessibility. The open checks are in the [recording](docs/m5-device-checklist.md),
  [history and long clips](docs/m6-device-checklist.md) and [comparison](docs/compare-device-checklist.md) checklists.
- Clips must be between 2 seconds and 10 minutes long.

## How it was made

Built with Claude Code. The planning notes are in [`docs/`](docs), and the instructions given to the AI agents are in
[`CLAUDE.md`](CLAUDE.md) and [`.claude/agents/`](.claude/agents).

## License

[MIT](LICENSE). You can use, change and share the code as long as you keep the copyright notice.
