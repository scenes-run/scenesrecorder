# ScenesRecorder

Record a screen demo one line at a time on macOS 15 or later. ScenesRecorder
shows a timed script in a floating window. It sends each finished take to
its shot in [Scenes.run](https://app.scenes.run) for review.

<!-- Made by scripts/screenshots.sh -->
<p align="center">
  <img src="docs/screenshots/setup.png" width="32%" alt="Setup: the project, the script, the window to record and its size">
  <img src="docs/screenshots/recording.png" width="32%" alt="A take: a cursor in the voice-over text shows where the voice is">
  <img src="docs/screenshots/done.png" width="32%" alt="The end of the script: each line with its take and its state">
</p>

## Start

1. Open `ScenesRecorder.dmg` from [Releases](https://github.com/scenes-run/scenesrecorder/releases).
   Drag **ScenesRecorder** to **Applications** and open it.
2. Select **Sign In with Scenes.run**. In the browser, check the workspace and
   select **Approve**. The app can read projects and scripts, and add and edit
   production work. It cannot approve, delete or publish. You need the Writer
   role in the workspace.
3. Follow the steps in the app to allow **Screen Recording**. macOS asks for
   microphone access when you turn the microphone on. The shortcuts need no
   permission. When you set the size of a window, macOS asks you to allow the
   control of that app. On macOS 27.3 or later, select **Choose Apps** there,
   add the app, and set it to **Always**. The recorder does not need
   **Override System Protections**.

The app uses OAuth with PKCE. It keeps the connection in the macOS login
keychain. To switch workspaces, go to setup, select the workspace name, and
select **Sign Out**. Then sign in again. You can also end the connection in
Scenes.run under **Settings → Agents**.

### Updates

When the app opens, it asks GitHub one time for the latest release. If there is
a new version, a banner shows in setup. Select **Update**: the app downloads
the disk image, checks its SHA-256 and its signature, replaces itself, and
opens again. Your permissions and takes stay, and a stopped upload continues.
A build from source does not look for updates.

## Try a script

Select a project. Open the script menu and select **Open File…** to use a
Markdown file. For example, save these lines as `demo.md`.

```markdown
### [5s] B1-L1 — Find a project
Say: Select the project you want to show.
Show: Open the project list and select a project.

### [6s] B1-L2 — Open the timeline
Say: The timeline shows the shots in order.
Show: Open the timeline and select the first shot.
```

## How it works

1. Select the project, the recording script, and the window (or display) to
   record. The frame field shows the size of the window now; a size from its
   menu resizes the window at once. Set the video height.
2. Push **Start**. The recorder waits on the first line.
3. Read the line. Push the shortcut (`fn` `` ` ``) to start the take. A
   cursor in the voice-over text shows where the voice is.
4. Push the shortcut again to stop. The take never stops before the end of
   the voice: an early push stops it at that point. After the end of the
   voice, the take continues until you push. The clock shows the time over
   the slot (amber, then red after 3 s).
5. The recorder waits on the next line that still needs a take. Read it,
   then start again.

`fn` `⇧` `` ` `` drops the running take, or goes back one line. When the window
has focus: `Space` and `Return` do the same as the shortcut, `Esc` drops the
running take or, between takes, goes back to setup, the arrows move between
lines, and `+` and `-` change the text size. A click on a segment of the top
strip opens that line.

Between takes, the source button in the top bar (app icon and window size)
changes the recorded window or display, the window size, and the video
height without leaving the session.

### Timing

When the project timeline has voice-over clips (`audio_clips`, track
`voiceover`) with the `line_id` of a line, the recorder uses them: the
sentences, their start times, and their durations. The minimum length of a
take is the spoken span of the line. The slot also includes the pause before
the next line (up to 3 s). Lines without clips use the script duration and
spread the sentences by length.

The recorder plays no audio: the cursor only shows what the voice will say,
and when.

### Lines that have a take

A line is **Approved** or **In review** when a shot with an approved or
in-review take names its line ID in its code, beat label, or title (also a
range such as `B2-L1–B2-L4`). For example, `S01` with the beat label
`B1-L1 + B1-L2` covers two lines. A take of this Mac on its way to
Scenes.run, or uploaded after the last read of the shots, also puts its line
in review. For the other takes, Scenes.run decides: a rejected take opens its
line again. The strip shows these lines in green and amber, and the line
shows a badge. By default, the recorder skips them when it moves
to the next line; **Skip Approved and In Review** in the `…` menu turns this
off. The arrows and the strip still open any line. The recorder reads the
shots when you select the project; **Sync with Scenes.run** in the takes menu
(cloud button) reads them again, for example after an approval.

### Picture and sound

For a window, a take records the area of the window on its display, with
the system audio of all apps except this one. So the take also shows the
menus and pop-ups of the recorded app. The recorder brings the window to the
front at the start of the session and of each take, and follows a new
window position or size before each take. When the window is hidden, or
another window covers it, a red line tells it, and a take does not start.
When this occurs during a take, the take stays on this Mac. A take stops when
its window closes.

### Microphone

The microphone button (or `fn` `⇥`) turns the recording of your voice on and
off, in setup and between takes. Its icon fills with the level of your voice
during a session. A right click, or Settings, selects the input device. The
first time, macOS asks for the permission.

A Bluetooth headset plays all sound in call quality while its microphone is
open. So **Automatic** uses the input of the system, but replaces a Bluetooth
one with the built-in microphone, a camera, or another wired input. Select the
headset in the menu to record with it.

The voice goes into the same MP4 file as a second audio track, on the same
clock as the picture:

| Track | Sound | Format |
| --- | --- | --- |
| `0:a:0` | System | AAC stereo |
| `0:a:1` | Microphone, only when it is on | AAC mono |

The microphone track is off by default in the file, so players and Scenes.run
play only the system sound. The recipe lists the tracks in `settings.audio`.
To get the voice, with its times equal to the times of the take:

```bash
ffmpeg -i take.mp4 -map 0:a:1 voice.wav
```

### Takes and uploads

- Each take is an MP4 file (H.264, or HEVC in Settings, up to 60 fps, AAC
  sound) in `~/Movies/ScenesRecorder/<project>/`.
- `~/Library/Application Support/ScenesRecorder/takes.json` keeps the state
  of each take. The upload queue sends one take at a time and tries again
  after a failure (10 s, then up to 10 min).
- The app uses the Scenes.run upload API. It sends parts of at most 8 MiB,
  below the 100 MB request limit. If a part fails, the app asks Scenes.run how
  many bytes it received. A new attempt can reuse a complete video with the
  same SHA-256. The take ID prevents a second revision on a retry.
- The app sends a queued take only for the user and workspace that recorded
  it.
- The shot of a line has the line ID as its code (`B1-L3`, else `L03`).
  The recorder makes the shot when it does not exist (with `shot_audio:
  model`, so that Scenes.run keeps the sound of the take), and never changes an
  existing shot. It adds the `shots` stage when the project has none.
- **Retry** starts the next attempt now for uploads that retry automatically.
- If the capture fails, the window is covered, or the take stops before its
  end, the take stays on this Mac. To send it, select **Upload…** on that take
  and confirm. After a crash, the file plays up to the last 2 seconds.
- Scenes.run takes files of up to 5 GiB: about 18 minutes at 4K, 60 fps, H.264.
- A file stays on disk for 7 days after Scenes.run holds it.

The revision recipe (`studiorecorder.recipe/v1`, kind `capture`) records the
line, the planned and recorded durations, the sentence times, the timeline
start, the script revision, the capture settings, and the audio tracks.
For window capture, this includes the app identifier and window title.
When the microphone is on, it includes the name of the input device.
Agents use it to place the voice-over on the takes.

## Build from source

On a Mac, install Xcode with Swift 6 and the macOS 15 SDK or later. Clone this
repository and run these commands in its directory.

```sh
scripts/check.sh
scripts/build-app.sh
open "build/ScenesRecorder.app"
```

The build selects a Developer ID Application or Apple Development certificate
when available. Otherwise it uses an ad hoc signature. Set `SIGN_IDENTITY`
to select a certificate. A stable signature helps macOS keep permissions
after an update. To install a local build, quit the app and run
`scripts/build-app.sh --install`.

- `Sources/ScenesRecorderCore` contains the parser, timing, take state, OAuth
  and Scenes.run API client. On Linux, `scripts/check.sh` builds and tests this
  target with Swift Crypto in place of CryptoKit.
- `Sources/ScenesRecorder` contains the SwiftUI app, ScreenCaptureKit capture,
  shortcuts, browser and keychain access, the upload queue, and the updater.
- Set `SCENESRECORDER_SANDBOX` to a test directory to keep test recordings
  separate and disable uploads. See [AGENTS.md](AGENTS.md) for capture checks.

### Screenshots

Run `scripts/screenshots.sh` to make the pictures of this page again. It shows
the real views with the demo project in `Sources/ScenesRecorderCore/Demo.swift`
and takes about 30 seconds. The terminal needs Screen Recording access.

## Release

On a Mac, sign in with GitHub CLI. Set `SIGN_IDENTITY` to the full name of
the Developer ID Application certificate and `NOTARY_PROFILE` to a saved
`notarytool` keychain profile.

Run `scripts/release.sh` from a clean copy of the latest commit on `main`.
It runs the checks, builds for Apple silicon and Intel, and signs and
notarizes the app and disk image. It uploads `ScenesRecorder.dmg` and its
checksum, checks the files on GitHub, then publishes the latest release
with the tag `v<app version>` on the build commit.

To check a draft or a published release, run `scripts/release.sh --check v0.1.14` with
the version tag. Omit `--check` to publish a draft. To build and notarize locally
without a GitHub release, run `scripts/notarize.sh`.

## License

[MIT](LICENSE)
