/// Every user-facing string in the package lives here (a lint test enforces it for presentation/views).
public enum Copy {
    // Verdicts
    public static let verdictPass = "Depth met"
    public static let verdictFail = "Above parallel"
    public static let verdictUncertain = "Couldn't tell"
    public static let symbolPass = "checkmark.circle.fill"
    public static let symbolFail = "xmark.circle.fill"
    public static let symbolUncertain = "questionmark.circle.fill"

    // Uncertain reasons
    public static let reasonLowConfidence = "Low confidence in the joint positions."
    public static let reasonNearKneeLine = "Hip is very close to the knee line."
    public static let reasonMissingData = "Not enough joint data for this rep."
    public static let reasonHipMayBeHidden =
        "Your hip may have been hidden at the bottom of this rep, so it couldn't be confirmed. Try filming from the other side or further back."

    // Summary
    public static let noSquatsSummary = "No squats detected."

    // Banners
    /// A warning, not a refusal: front/rear views still get verdicts and lines (see `viewCaveat`).
    public static let frontViewBanner =
        "This looks filmed from the front or back, so these results are less reliable than from a side view. For the best results, film from the side or at 45 degrees."
    public static let lowConfidenceBanner = "The app had trouble seeing your joints, so results may be unreliable."
    /// Ambiguous automatic run where "Change person" is offered (>= 2 pickable); names that button.
    public static let ambiguousBanner =
        "Several people were in view and the app couldn't tell who was lifting. Tap “Change person” to choose who to analyze."
    /// Ambiguous automatic run where "Change person" is NOT offered (< 2 pickable); must not mention it.
    public static let ambiguousBannerNoChoice =
        "Several people were in view and the app couldn't tell who was lifting. Try a clip with only the lifter in view."
    public static let noSubjectBanner = "We couldn't find a person squatting."
    public static let untrackableBanner = "We couldn't track your legs well enough to measure."

    /// Per-rep caveat (rows, rep markers and under the player) when the clip looks filmed from the front or back.
    public static let viewCaveat = "Less reliable from this angle."

    // Footnotes
    public static let hipCreaseNote =
        "Depth is estimated from the hip joint, which approximates the hip crease. Treat results as a guide, not a judging decision."
    public static let zeroRepFootnote = "Only movements with a clear knee bend are counted."

    // Failures
    public static let chooseAnotherVideo = "Choose another video"
    /// Failure action for `notEnoughSpace`; returns to the start screen (iOS has no public link to Storage settings).
    public static let freeUpSpace = "Free up space"
    public static let failureFileMissing = "We couldn't find that video. It may have been moved or deleted."
    public static let failureUnreadable = "That file couldn't be opened as a video. It may be damaged or in an unsupported format."
    public static let failureNoVideoTrack = "That file doesn't contain any video."
    public static let failureCouldNotImport =
        "We couldn't copy that video into the app. Make sure it's fully downloaded and available, then choose it again."
    /// Names the real Storage path (the "Free up space" button cannot open it) and the real next step: the
    /// copy is gone, so the video must be chosen again (pinned by FailureRecoveryTests).
    public static let failureNotEnoughSpace =
        "There isn't enough free space on this device to open that video. Free up some space in Settings > General > iPhone Storage (iPad Storage on iPad), then choose the video again."
    /// Names `VideoProbe.minDuration` (2 s); pinned by the T1.4b tests.
    public static let failureTooShort =
        "That video is too short to analyze. Choose a video of at least 2 seconds that shows a full squat."
    /// Names `VideoProbe.maxDuration` (10 min); pinned by the T1.4b tests.
    public static let failureTooLong =
        "That video is too long to analyze. Choose a video of 10 minutes or less, or trim it first."
    public static let failureUnexpected = "Something went wrong while analyzing the video. Choose the video again, or choose another one."

    // Recording failures (M5 C8)
    /// Must name `RecordingLimits.defaultMinClipDuration` (pinned by RecordingFailureTests).
    public static let recordingFailureTooShort = "The recording was too short to analyze. Record at least 2 seconds."
    public static let recordingFailureWriterFailed = "The recording couldn't be saved. Please try again."
    public static let recordingFailureCameraUnavailable =
        "The camera isn't available right now. Close any other app using it, then try again."
    public static let recordingFailureLowStorage = "Not enough free space to record. Free up some space and try again."
    public static let recordingFailureConfigurationFailed = "The camera couldn't be set up. Please try again."

    // Progress / controls
    public static let preparingVideo = "Preparing video..."
    public static let analyzing = "Analyzing..."
    public static let cancel = "Cancel"
    public static let analyzeAgain = "Analyze again"
    public static let interruptedTitle = "Analysis interrupted"
    public static let interruptedMessage = "The analysis was interrupted while the app was in the background. Your video is still here."
    public static let cancelledTitle = "Cancelled"

    // Screens and controls (views)
    public static let appTitle = "SquatDepth"
    public static let importIntro =
        "Choose a video of your squats. For the best results film from the side or at 45 degrees, with your whole body and the floor in view."
    public static let chooseFromPhotos = "Choose from Photos"
    public static let chooseFromFiles = "Choose from Files"
    public static let chooseFromPhotosHint = "Opens your photo library to pick a video."
    public static let chooseFromFilesHint = "Opens the Files app to pick a video."
    public static let cancelHint = "Stops the analysis and discards the video."
    public static let progressLabel = "Analysis progress"
    /// T1.3: Photos export (possibly an iCloud download) with a known fraction.
    public static let gettingVideoFromPhotos = "Getting the video from Photos..."
    public static let photosDownloadProgressLabel = "Photos download progress"
    public static let cancelPhotosExportHint = "Stops getting the video from Photos."
    public static let cancelledMessage = "The analysis was cancelled. No results were saved."
    public static let failureTitle = "Couldn't analyze this video"
    public static let resultsTitle = "Results"

    // Rep rows (formatted values come from the formatter; wording lives here)
    public static let notAvailable = "n/a"
    public static let tierHigh = "High"
    public static let tierMedium = "Medium"
    public static let tierLow = "Low"

    // Playback overlay (Milestone 4, D6-D8)
    /// SF Symbol shown next to `viewCaveat` (the caveat is never colour alone).
    public static let symbolViewCaveat = "exclamationmark.triangle"
    /// Knee (depth) line label when `topOfKneeOffset == 0`: the line is the model's knee-joint centre.
    public static let kneeLineJointLabel = "Knee joint (model)"
    /// Knee (depth) line label when `topOfKneeOffset != 0` (the line is no longer the joint centre).
    public static let kneeLineGenericLabel = "Knee reference line"
    /// Hip line label.
    public static let hipLineLabel = "Hip (approx. crease)"
    /// Legend under the player (only true for the joint-centre line, i.e. `topOfKneeOffset == 0`).
    public static let overlayLegend =
        "The line marks the centre of the knee joint as the model sees it, not the top of the knee. Depth counts as met when the hip point drops below it."
    /// Small chip on frames that have no measurement (hole frames).
    public static let noMeasurementChip = "No measurement"

    // Playback controls (Milestone 4, D10)
    public static let play = "Play"
    public static let pause = "Pause"
    /// Frame steps move between the frames the analysis used, not every video frame.
    public static let previousFrame = "Previous analyzed frame"
    public static let nextFrame = "Next analyzed frame"
    /// The scrubber (an adjustable slider); its value is `playbackPosition(current:duration:)`.
    public static let scrubber = "Playback position"
    /// One fixed label; the toggle's on/off value is read out separately.
    public static let overlayToggle = "Show overlay"
    /// Shown in place of the player when the working copy is gone (the results stay).
    public static let videoUnavailable = "Video unavailable"
    /// While the player and the overlay are being prepared.
    public static let loadingVideo = "Loading video..."
    /// Accessibility label of the video area.
    public static let videoAreaLabel = "Analyzed video"
    /// Accessibility label of the rep marker strip under the player.
    public static let repMarkersLabel = "Rep markers"
    /// Rep row button and VoiceOver action: jump the player to this rep's bottom.
    public static let showInVideo = "Show in video"

    // Trimmed playback (T5). Playback shows only the analyzed part (the analysis windows) by default.
    /// Scope button in the trimmed scope (where the tap goes).
    public static let showFullVideo = "Show full video"
    public static let showFullVideoHint = "Plays the whole recording"
    /// Scope button in the full scope.
    public static let showAnalysedPart = "Show analyzed part"
    public static let showAnalysedPartHint = "Plays only the part that was analyzed"
    /// The scope button's accessibility value naming the current scope.
    public static let scopeValueTrimmed = "Analyzed part"
    public static let scopeValueFull = "Whole recording"
    /// Announced after the scope changed.
    public static let scopeAnnouncementTrimmed = "Showing the analyzed part"
    public static let scopeAnnouncementFull = "Showing the whole recording"
    /// Overlay chip on a frame outside every analysis window (full video only).
    public static let notAnalysedChip = "Not analyzed"
    /// History detail note when the saved video holds only the analyzed part.
    public static let historyVideoTrimmedNote = "Only the analyzed part of this video was saved."

    // History detail (M6, T3.5).
    /// Bottom action of a saved result: back to the history list.
    public static let historyDone = "Done"
    /// Shown in place of the player when the entry was saved without its video (D3); the results stay.
    public static let videoNotKept = "Video not kept"
    /// Shown under the summary when the saved entry was measured by an older version (D4) and re-measured on open.
    public static let remeasuredNote =
        "These results were re-measured with the current version of the app, so they may differ from what you saw before."
    /// While a saved result is being re-measured from its stored keypoints.
    public static let historyOpening = "Opening saved result..."
    /// The saved result could not be read (missing or damaged files).
    public static let historyOpenFailed = "This saved result couldn't be opened."
    /// Toolbar button and confirmation action on a saved result.
    public static let historyDeleteResult = "Delete result"
    public static let historyDeleteConfirmTitle = "Delete this result?"
    public static let historyDeleteConfirmMessage = "The saved result and its video, if kept, are removed from this device."
    public static let historyCancel = "Cancel"
    /// A delete from the detail screen failed; the result stays open.
    public static let historyDeleteFailed = "Couldn't delete this result. Try again."
    public static let historyOK = "OK"

    // Share diagnostics (M6, T4.2, D9).
    /// Results footer button that opens the confirmation sheet.
    public static let diagnosticsShareButton = "Share diagnostics"
    public static let diagnosticsConfirmTitle = "Share diagnostics?"
    /// Must say: body keypoints only, no video, no file paths.
    public static let diagnosticsConfirmMessage =
        "The file holds the body keypoints the app measured, its settings and version numbers. No video, no pictures, no file paths and no names. Share it only with someone helping you check a result."
    /// Confirmation action that writes the file and opens the share sheet.
    public static let diagnosticsConfirmShare = "Share"
    public static let diagnosticsCancel = "Cancel"
    /// Writing the file failed.
    public static let diagnosticsFailed = "Couldn't prepare the diagnostics file. Try again."
    public static let diagnosticsOK = "OK"

    // Person picker (Milestone 5, P6).
    /// Shown on results when the user chose who to analyze (any choice other than automatic).
    public static let manualChoiceNote = "You chose who to analyze."
    public static let changePersonButton = "Change person"
    public static let personPickerTitle = "Who's lifting?"
    public static let personPickerInstructions = "Tap a person to analyze."
    public static let noneOfTheseButton = "None of these"
    /// Re-running on a chosen person reads the same as the first run.
    public static let rechoosingLabel = analyzing
    // Picker cards (T5): one card per person, each at their own moment; "See full frame" shows the whole picture.
    public static let seeFullFrameButton = "See full frame"
    public static let backToPeopleButton = "Back to people"
    public static let fullFrameInstructions = "Tap a person in the picture, or choose below."
    /// On a card whose picture could not be loaded (the card is still choosable).
    public static let cardUnavailable = "Picture unavailable"
    /// VoiceOver hint on a person card (the named action "See full frame" is listed by VoiceOver itself).
    public static let personCardAccessibilityHint = "Analyzes this person's squats."
    // Live framing guide (Milestone 5, C10). Advice only (D4): nothing here may imply recording is blocked.
    // Titles are short headlines readable at about 3 m; details are one short sentence of advice.
    public static let framingWaitingTitle = "Getting ready..."
    public static let framingWaitingDetail = "Stand where the camera can see you."
    public static let framingReadyTitle = "Ready"
    public static let framingReadyDetail = "Your whole body is in view."
    public static let framingNoPersonTitle = "No one in view"
    public static let framingNoPersonDetail = "Step into the frame."
    public static let framingCutOffTitle = "Body cut off"
    public static let framingCutOffDetail = "Get your whole body in the frame."
    public static let framingTooFarTitle = "Too far"
    public static let framingTooFarDetail = "Move closer to the camera."
    public static let framingTooCloseTitle = "Too close"
    public static let framingTooCloseDetail = "Step back from the camera."
    public static let framingFacingCameraTitle = "Turn sideways"
    public static let framingFacingCameraDetail = "Side-on or 45\u{00B0} gives the best depth reading."
    public static let framingOtherPersonTitle = "Someone else in view"
    public static let framingOtherPersonDetail = "Ask others to step out of view."
    public static let framingPoorVisibilityTitle = "Hard to see you"
    public static let framingPoorVisibilityDetail = "Add light or move out of shadow."
    public static let framingPhoneTiltedTitle = "Phone tilted"
    public static let framingPhoneTiltedDetail = "Level the phone."
    /// One SF Symbol per framing status (distinct, so colour is never the only signal).
    public static let framingSymbolWaiting = "hourglass"
    public static let framingSymbolReady = "checkmark.circle.fill"
    public static let framingSymbolNoPerson = "person.fill.questionmark"
    public static let framingSymbolCutOff = "viewfinder"
    public static let framingSymbolTooFar = "plus.magnifyingglass"
    public static let framingSymbolTooClose = "minus.magnifyingglass"
    public static let framingSymbolFacingCamera = "arrow.turn.up.right"
    public static let framingSymbolOtherPerson = "person.2.fill"
    public static let framingSymbolPoorVisibility = "lightbulb.fill"
    public static let framingSymbolPhoneTilted = "level"

    // Recorder (Milestone 5, C10)
    public static let recordButton = "Record"
    public static let recordHint = "Starts a countdown, then records your set."
    public static let stopButton = "Stop"
    public static let stopHint = "Stops the recording."
    public static let switchCamera = "Switch camera"
    public static let switchCameraHint = "Switches between the front and back cameras."
    /// Accessibility label of the elapsed-time readout (the value is `FramingFormatter.formatElapsed`).
    public static let recordingElapsedLabel = "Recording time"
    /// Shown at 4:30 (D6: the cap is 5 minutes).
    public static let recordingTimeWarning = "30 seconds left"
    public static let recordingTooShortTitle = "Recording too short"
    // Camera permission
    public static let cameraDeniedTitle = "Camera access is off"
    public static let cameraDeniedMessage =
        "To record a set, allow camera access in Settings. You can also import a video you've already filmed."
    public static let openSettings = "Open Settings"
    public static let importInstead = "Import a video instead"
    public static let cameraRestrictedTitle = "Camera access is restricted"
    public static let cameraRestrictedMessage =
        "Camera access is restricted on this device, so recording isn't available. You can still import a video."
    // Interrupted recording
    public static let recordingInterruptedTitle = "Recording interrupted"
    public static let recordingInterruptedMessage =
        "The recording stopped early. You can analyze what was recorded or discard it."
    public static let analyzeRecorded = "Analyze what was recorded"
    public static let discardRecording = "Discard"

    // Recorder views and wiring (Milestone 5, C12/C13)
    /// ImportView button that opens the recorder.
    public static let recordSet = "Record a set"
    public static let recordSetHint = "Opens the camera to film your set from the side."
    public static let tryAgain = "Try again"
    public static let close = "Close"
    /// Failed-screen title for every failure except `.tooShort` (which uses `recordingTooShortTitle`).
    public static let recordingFailedTitle = "Recording failed"
    /// Configuring (and checking permission, if shown).
    public static let startingCamera = "Starting the camera..."
    /// Finishing (the writer is saving the clip).
    public static let savingRecording = "Saving the recording..."
    /// Preview interrupted (call, Siri, another app using the camera, backgrounding).
    public static let cameraPausedTitle = "Camera paused"
    public static let cameraPausedMessage = "The camera will come back when it is available again."
    /// Finished: brief note before the cover closes and analysis starts.
    public static let recordingSaved = "Recording saved. Starting the analysis..."
    /// Countdown-length picker label.
    public static let countdownLengthLabel = "Countdown"
    /// Countdown cancel button hint (the button label is `cancel`).
    public static let cancelCountdownHint = "Cancels the countdown without recording."

    /// Countdown-length picker option, e.g. "5 s". Must contain the number.
    public static func countdownOption(_ seconds: Int) -> String {
        "\(seconds) s"
    }

    /// Record button accessibility value naming the countdown length, e.g. "5-second countdown". Must contain the number.
    public static func recordButtonValue(countdownSeconds: Int) -> String {
        "\(countdownSeconds)-second countdown"
    }

    /// Spoken elapsed time for VoiceOver: "4 minutes, 30 seconds", "1 minute, 1 second", "1 minute", "59 seconds",
    /// "0 seconds". Whole seconds rounded DOWN (as `FramingFormatter.formatElapsed`); minutes not capped; negative, NaN
    /// or infinite -> "0 seconds". A zero part is omitted unless the whole value is zero.
    public static func spokenDuration(_ seconds: Double) -> String {
        let whole = seconds.isFinite && seconds > 0 ? Int(min(seconds, 1e9).rounded(.down)) : 0
        let minutes = whole / 60
        let rest = whole % 60
        var parts: [String] = []
        if minutes > 0 { parts.append(minutes == 1 ? "1 minute" : "\(minutes) minutes") }
        if rest > 0 || minutes == 0 { parts.append(rest == 1 ? "1 second" : "\(rest) seconds") }
        return parts.joined(separator: ", ")
    }

    /// "Starting in 3".
    public static func countdownLabel(_ remaining: Int) -> String {
        "Starting in \(remaining)"
    }
    /// Framing banner accessibility label: title then detail. "Too far. Move closer to the camera."; a title that
    /// already ends in "." (e.g. "Getting ready...") is followed by a single space, never a doubled period.
    public static func framingAccessibilityLabel(title: String, detail: String) -> String {
        title.hasSuffix(".") ? "\(title) \(detail)" : "\(title). \(detail)"
    }

    /// "Person 2".
    public static func personLabel(_ number: Int) -> String { "Person \(number)" }
    /// "Person 2, on the right" / "Person 2, in the centre" / "Person 1, on the left";
    /// nil position -> just `personLabel(number)`.
    public static func personAccessibilityLabel(_ number: Int, position: PersonPickerPresentation.Position?) -> String {
        let label = personLabel(number)
        switch position {
        case nil: return label
        case .left?: return "\(label), on the left"
        case .centre?: return "\(label), in the centre"
        case .right?: return "\(label), on the right"
        }
    }

    /// Visible time readout: "0:01.5 / 0:10.0" (times already formatted).
    public static func playbackTime(current: String, duration: String) -> String { "\(current) / \(duration)" }
    /// Scrubber accessibility value: "0:01.5 of 0:10.0" (times already formatted).
    public static func playbackPosition(current: String, duration: String) -> String { "\(current) of \(duration)" }

    /// "Knee angle: 92" + degree sign, or "Knee angle: n/a".
    public static func kneeAngle(_ degrees: Int?) -> String {
        guard let degrees else { return "Knee angle: \(notAvailable)" }
        return "Knee angle: \(degrees)\u{00B0}"
    }
    /// "Bottom at 1:05.5".
    public static func bottomTime(_ formatted: String) -> String { "Bottom at \(formatted)" }
    /// "Duration: 2.4 s" (`formatted` is the number already rounded to tenths).
    public static func duration(_ formatted: String) -> String { "Duration: \(formatted) s" }
    /// "Confidence: High (86%)".
    public static func confidence(tierName: String, percent: Int) -> String {
        "Confidence: \(tierName) (\(percent)%)"
    }
    /// "Rep 3".
    public static func repLabel(_ number: Int) -> String { "Rep \(number)" }
    /// "N reps: a depth met, b above parallel, c couldn't tell." ("1 rep" when singular).
    public static func summary(total: Int, passed: Int, failed: Int, uncertain: Int) -> String {
        let noun = total == 1 ? "rep" : "reps"
        return "\(total) \(noun): \(passed) depth met, \(failed) above parallel, \(uncertain) couldn't tell."
    }

    // History (T3.4/T3.6)
    public static let historyTitle = "History"
    public static let historyEmptyTitle = "No saved sets yet"
    public static let historyEmptyMessage = "Analyzed sets are saved here automatically, on this device only."
    public static let historyDelete = "Delete"
    public static let historyDeleteAll = "Delete all"
    public static let historyDeleteAllConfirmTitle = "Delete all saved sets?"
    public static let historyDeleteAllConfirmMessage = "This removes every saved result and video from this device. It can't be undone."
    public static let historyDeleteAllCancel = "Cancel"
    public static let historyUnreadableTitle = "Can't open this entry"
    public static let historyUnreadableCorrupt = "The saved files are damaged. Delete all removes them."
    public static let historyUnreadableNewer = "Saved by a newer version of the app. Update to open it."
    public static let historyLoadFailed = "Couldn't load your history."
    public static let historyActionFailed = "Couldn't delete. Please try again."
    public static let keepVideosToggle = "Keep videos in history"
    public static let keepVideosFootnote = "Off: only results are saved. On: new sets also keep their video, which uses more storage."
    /// "N reps: a depth met, b above parallel, c couldn't tell." ("1 rep" when singular).
    public static func historyRepSummary(total: Int, passed: Int, failed: Int, uncertain: Int) -> String {
        summary(total: total, passed: passed, failed: failed, uncertain: uncertain)
    }
    /// "Storage used: 12 MB".
    public static func historyStorageUsed(_ size: String) -> String { "Storage used: \(size)" }
}
