# Studio Recorder

A macOS screen recorder for the recording scripts of OpenDLE Studio. It shows
the script like the Studio prompter, in a small floating window, and records
one take for each line of the script. Each take goes to Studio as a `take`
revision of the shot of its line.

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
`B1-L1 + B1-L2` covers two lines. A take of this Mac on its way to Studio,
or uploaded after the last read of the shots, also puts its line in review.
For the other takes, Studio decides: a rejected take opens its line again. The strip shows these lines in green and amber,
and the line shows a badge. By default, the recorder skips them when it moves
to the next line; **Skip Approved and In Review** in the `…` menu turns this
off. The arrows and the strip still open any line. The recorder reads the
shots when you select the project; **Sync with Studio** in the takes menu
(cloud button) reads them again, for example after an approval.

### Picture and sound

For a window, a take records the area of the window on its display, with
the system audio of all apps except this one. So the take also shows the
menus and pop-ups of the recorded app. The recorder brings the window to the
front at the start of the session and of each take, and follows a new
window position or size before each take. When the window is hidden, or
another window covers it, a red line tells it, and a take does not start.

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

The microphone track is off by default in the file, so players and Studio
play only the system sound. The recipe lists the tracks in `settings.audio`.
To get the voice, with its times equal to the times of the take:

```bash
ffmpeg -i take.mp4 -map 0:a:1 voice.wav
```

### Takes and uploads

- Each take is an MP4 file (H.264, or HEVC in Settings, up to 60 fps, AAC
  sound) in `~/Movies/Studio Recorder/<project>/`.
- `~/Library/Application Support/Studio Recorder/takes.json` keeps the state
  of each take. The upload queue sends one take at a time and tries again
  after a failure (10 s, then up to 10 min).
- The upload uses the studiotools client: resumable chunks, a SHA-256 check
  of the stored file, and an idempotency key for each take. A repeat never
  makes a second revision.
- The shot of a line has the line ID as its code (`B1-L3`, else `L03`).
  The recorder makes the shot when it does not exist (with `shot_audio:
  model`, so that Studio keeps the sound of the take), and never changes an
  existing shot. It adds the `shots` stage when the project has none.
- A take that stopped before its end (quit, closed window) stays on disk with
  a warning in the takes list. It goes to Studio only when you push **Retry**.
- Studio takes files of up to 5 GiB: about 18 minutes at 4K, 60 fps, H.264.
- A file stays on disk for 7 days after Studio holds it.

The revision recipe (`studiorecorder.recipe/v1`, kind `capture`) records the
line, the planned and recorded durations, the sentence times, the timeline
start, the script revision, the capture settings, and the audio tracks.
Agents use it to place the voice-over on the takes.

## Install

Requirements: macOS 15 or later, Xcode command-line tools, `uv`, and the
studiotools checkout next to this one (`../studiotools`) with the Studio key
files in `~/.config/studiotools/` (see the studiotools README).

```bash
scripts/build-app.sh --install   # builds, signs, copies to /Applications, opens
```

On first use, allow **Screen Recording** and **Accessibility** (for the `fn`
shortcut and the window size), and **Microphone** when you turn it on. The
build signs with a stable identity, so macOS keeps the permissions after a
rebuild. Without Accessibility, set a shortcut without `fn` in Settings.

## Development

```bash
swift build
swift test
scripts/check.sh        # all checks: build without warnings, tests, bridge lint and tests
```

- `Sources/StudioRecorderCore`: the script parser (a port of the Studio
  prompter parser), the line timing, and the take model. No UI.
- `Sources/StudioRecorder`: the app (SwiftUI in a floating `NSPanel`),
  ScreenCaptureKit capture, the shortcuts, the take store and its uploads.
- `bridge/recorder_bridge.py`: the commands that the app runs in the
  studiotools environment (`whoami`, `projects`, `project`,
  `upload`). Each prints one JSON object.

For checks without a person, see `AGENTS.md`.
