# Studio Recorder

A macOS screen recorder for the recording scripts of OpenDLE Studio. It shows
the script like the Studio prompter, in a small floating window, and records
one take for each line of the script. Each take goes to Studio as a `take`
revision of the shot of its line.

## How it works

1. Select the project, the recording script, and the window (or display) to
   record. Optionally, set the window size and the video height.
2. Push **Start**. The recorder waits on the first line.
3. Read the line. Push the shortcut (`fn` `` ` ``) to start the take. A
   cursor in the voice-over text shows where the voice is.
4. Push the shortcut again to stop. The take never stops before the end of
   the voice: an early push stops it at that point. After the end of the
   voice, the take continues until you push. The clock shows the time over
   the slot (amber, then red after 3 s).
5. The recorder waits on the next line. Read it, then start again.

`fn` `⇧` `` ` `` drops the running take, or goes back one line. When the window
has focus: `Space` and `Return` do the same as the shortcut, `Esc` drops the
running take, the arrows move between lines, and `+` and `-` change the text
size. A click on a segment of the top strip opens that line.

### Timing

When the project timeline has voice-over clips (`audio_clips`, track
`voiceover`) with the `line_id` of a line, the recorder uses them: the
sentences, their start times, and their durations. The minimum length of a
take is the spoken span of the line. The slot also includes the pause before
the next line (up to 3 s). Lines without clips use the script duration and
spread the sentences by length.

With **Play voice-over** (speaker button), the recorder plays the clips of
the line during the take. Takes record no audio.

### Takes and uploads

- Each take is an MP4 file (H.264, or HEVC in Settings, up to 60 fps) in
  `~/Movies/Studio Recorder/<project>/`.
- `~/Library/Application Support/Studio Recorder/takes.json` keeps the state
  of each take. The upload queue sends one take at a time and tries again
  after a failure (10 s, then up to 10 min).
- The upload uses the studiotools client: resumable chunks, a SHA-256 check
  of the stored file, and an idempotency key for each take. A repeat never
  makes a second revision.
- The shot of a line has the line ID as its code (`B1-L3`, else `L03`).
  The recorder makes the shot when it does not exist, and never changes an
  existing shot. It adds the `shots` stage when the project has none.
- A take that stopped before its end (quit, closed window) stays on disk with
  a warning in the takes list. It goes to Studio only when you push **Retry**.
- A file stays on disk for 7 days after Studio holds it.

The revision recipe (`studiorecorder.recipe/v1`, kind `capture`) records the
line, the planned and recorded durations, the sentence times, the timeline
start, the script revision, and the capture settings. Agents use it to place
the voice-over on the takes.

## Install

Requirements: macOS 15 or later, Xcode command-line tools, `uv`, and the
studiotools checkout next to this one (`../studiotools`) with the Studio key
files in `~/.config/studiotools/` (see the studiotools README).

```bash
scripts/build-app.sh --install   # builds, signs, copies to /Applications, opens
```

On first use, allow **Screen Recording** and **Accessibility** (for the `fn`
shortcut and the window size). The build signs with a stable identity, so
macOS keeps both permissions after a rebuild. Without Accessibility, set a
shortcut without `fn` in Settings.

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
  studiotools environment (`whoami`, `projects`, `project`, `media`,
  `upload`). Each prints one JSON object.

For checks without a person, see `AGENTS.md`.
