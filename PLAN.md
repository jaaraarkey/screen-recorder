# ScreenRecorder development plan

A native Mac app in Swift: record the screen, cut out what is not needed, add audio tracks, and save a file ready for YouTube.

Target: developed and tested on macOS 26.5.2. Minimum supported version is macOS 26.

## First version

- Record a whole screen or a single window, together with computer audio
- Trim the start and end, and cut pieces out of the middle
- Several audio tracks over the video, each with an offset and volume: voice recorded from the microphone inside the app, or existing music files
- Export to an MP4 that can be uploaded to YouTube by hand

Effects, transitions and uploading to YouTube from the app are not part of the first version.

## Architecture

Modules are independent: recording knows nothing about editing, and editing never changes the original file.

| Module | What it does | Technology |
| --- | --- | --- |
| Interface | Recording window, preview, timeline | SwiftUI |
| Recording | Captures the screen and computer audio, writes straight to disk | ScreenCaptureKit, AVAssetWriter |
| Project | Stores the list of edits and tracks separately from the video | JSON file |
| Editing | Builds video and audio from the list of edits | AVFoundation |
| Export | Saves the finished MP4 | AVFoundation |

New features are added as a new kind of edit in the project, without reworking recording.

## Stages

Every stage ends with a working app. The next one starts only after the previous one is checked.

- [x] **1. Foundation.** Xcode project, window, screen recording permission. Done when the app gets permission and clearly explains a refusal.
- [x] **2. Recording.** Choose a screen or window, choose a save folder (including on an external drive), start and stop. Done when a one-hour recording with audio is saved whole, in sync and without memory growth.
  - Checked on 2026-12-25 with a recording of 1 h 28 min: every frame decodes, no gaps in either track, app memory peaked at 49 MB.
  - Sync was confirmed by ear near 45 min, where the sound in the test ended. After that only the timestamps were checked, and they show no drift.
- [x] **3. Trimming.** Preview, timeline, cutting pieces out, undo. Done when edits survive an app restart.
  - Checked on 2026-12-25: cutting, restoring, undo, playback across cuts and reopening after a restart passed automated checks on a test video.
  - Cutting and sound sync were also confirmed by hand on a real recording.
- [x] **4. Audio.** Record voice while watching the video, add existing files, offset, volume. Done when audio stays in sync to the end of a one-hour video.
  - Checked on 2026-12-25. In a simulated one-hour voice recording, with the microphone and the player running at slightly different speeds, the voice stayed within 2 ms of the picture.
  - Sync was also confirmed by hand with a real microphone.
- [x] **5. Export.** MP4 with a progress bar and cancel. Done when YouTube accepts the video without errors.
  - Checked on 2026-12-25: H.264 and AAC in an MP4 with the index first. In an 8.5-minute test with 41 cuts, the sound stayed within 1 ms of the picture, and a one-hour export kept its length and sync.
  - YouTube accepted an exported video uploaded by hand.
- [x] **6. Testing and build.** Failure tests, fixes, a build for everyday use.
  - Tested on 2026-12-25 with the real code on temporary disk images and a simulated screen: a killed app, a full disk, a removed drive, a closed window, quitting while busy, and damaged or missing files.
  - A killed app or a removed drive cost about the last 5 seconds of a recording.
  - Fixed: a crash when the drive was removed or the export stopped at a bad moment, recording a frozen picture after the window was gone, and unclear messages.
  - Known limit: some apps keep a closed window in memory. Recording it goes on until it is stopped by hand.
  - Recording, editing and exporting were confirmed by hand in the everyday build.

## Reliability, security and cost

- **Crashes.** The recording is written to disk in parts, so a crash loses only the last few seconds.
- **Disk space.** Checked before the start; recording stops cleanly if space runs out.
- **Privacy.** Video stays on the Mac: no server, accounts or data collection.
- **Permissions.** Only screen recording with computer audio and files the user picks. Microphone access is requested at the first voice recording.
- **Cost.** No paid libraries. Tests run on the Mac; GitHub Actions only before a release.

## Ideas for later

New ideas go here and wait until the plan is finished.

- [ ] Zoom to the cursor
- [ ] Webcam bubble in the corner
- [ ] Video layers: more videos or pictures over the recording, each with its own position, size and time
- [ ] Upload to YouTube from the app
- [ ] Interface language choice: Ukrainian or English
- [ ] Full mixer: equalizer and effects for each track
