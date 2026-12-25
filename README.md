# ScreenRecorder

A native Mac app, written in Swift, for recording the screen and making simple edits. The goal is to record, cut out what is not needed, add audio tracks, and save a file ready for YouTube.

**Status:** version 1.0 is finished: recording, trimming, added audio and MP4 export. Version 2 is in progress: picture and video layers work.

## What works now

- Record a whole screen or a single window, together with computer audio
- Save to any folder you choose, including on an external drive
- Video is saved as a `.mov` file (HEVC video, AAC audio, up to 30 frames per second)
- The recording is written to disk in parts, so a crash or a removed drive should cost only the last few seconds
- Recording stops cleanly if the drive is almost full, or if the recorded window's app quits
- Trim the start and end, cut pieces out of the middle, restore them, undo and redo
- Record your voice while watching the video, with a choice of microphone
- Add music or other audio files, up to 8 added tracks in total
- Set the start and volume of each track, and the volume of the video's own sound
- Show up to 8 pictures (PNG, JPEG or HEIC) and videos (MOV or MP4) over the recording: move and resize them in the preview, set when they appear and which one is in front
- Trim each added video and set its volume
- Export an MP4 for YouTube (H.264 video, AAC audio) with a progress bar and cancel
- Edits are saved separately and come back when you reopen the recording. The original file is never changed

In a test recording of 1 h 28 min, every frame was readable, neither track had gaps, and the app's memory use peaked at 49 MB.

## Privacy

Recordings stay on your Mac. There is no server, account or data collection. The app is sandboxed and only gets access to screen recording, the files and folders you pick, and the microphone if you record your voice.

## Build and run

You need macOS 26 or later and Xcode 26. There is no ready-made download yet.

1. Clone the repository and open `ScreenRecorder.xcodeproj` in Xcode.
2. Press Cmd+R.
3. Click **Allow Screen Recording**, turn on ScreenRecorder in System Settings, then relaunch the app.
4. Choose what to record and where to save it, then click **Start Recording**.

### Build for everyday use

Cmd+R makes a separate test app, **ScreenRecorder Debug**, with its own permissions and settings. For everyday use, build the release version and move it to Applications:

```bash
xcodebuild -scheme ScreenRecorder -configuration Release -derivedDataPath build
```

The app is then in `build/Build/Products/Release`. It keeps its permission until you replace it with a new build.

If macOS keeps asking for permission after a rebuild, quit the app and remove it from **Privacy & Security > Screen & System Audio Recording**. Then add the new build to that list, turn it on and relaunch.

## Development plan

Every stage ends with a working app. The next one starts only after the previous one is checked.

- [x] **1. Foundation.** Xcode project, window and screen recording permission.
- [x] **2. Recording.** Choose a screen or window, choose a save folder, start and stop.
- [x] **3. Trimming.** Preview, timeline, cutting pieces out, undo.
- [x] **4. Audio.** Record voice while watching the video, add existing files, set offset and volume.
- [x] **5. Export.** MP4 with a progress bar and cancel.
- [x] **6. Testing and build.** Failure tests, fixes and a build for everyday use.

Version 2 adds layers over the recording:

- [x] **7. Picture layers.** Pictures with their own time, position and size.
- [x] **8. Video layers.** The same for video files, with trimming and volume.
- [ ] **9. Webcam bubble.** The camera recorded together with the screen, as a layer that can be moved or removed.

Effects, transitions and uploading to YouTube from the app are not part of the first version.

[PLAN.md](PLAN.md) has the architecture, the check each stage must pass, and ideas for later.
