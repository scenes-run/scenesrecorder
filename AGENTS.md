# Studio Recorder agent instructions

Studio Recorder is a native macOS app (Swift 6, SwiftUI, ScreenCaptureKit)
that records one screen take for each line of a Studio recording script and
uploads it to Studio. Read `README.md` first.

## Principles

- Never lose a take. A file stays on disk until Studio holds it with the same
  SHA-256. Do not add a path that deletes a file before that, except a
  person's explicit discard (to the Trash).
- Send nothing to Studio without the person's action. Automatic uploads are
  only for takes that the person finished.
- The UI is small, dark, and quiet. No help text, no taglines. A shortcut
  shows as keycaps on its control.
- Keep the script parser equal to the Studio prompter parser
  (`../studio/web/src/prompter/recordingScript.ts`). Port each change there to
  `Sources/StudioRecorderCore/RecordingScript.swift` with its tests.
- The system sound is always the first audio track of a take, and the
  microphone the second: Studio plays and measures only the first one.
- Talk to Studio only through `bridge/recorder_bridge.py` and the
  studiotools client. Each bridge command prints one JSON object.

## Checks

- Run `scripts/check.sh` before each commit. The Swift build must have no
  warnings.
- Write tests only for behaviour that matters: timing, take state, upload
  rules, parser equality.

### Check the app without a person

- `.build/release/StudioRecorder --selftest [window name]` records two takes
  of a window on one stream and checks the files. It plays a short system
  sound to check the audio track. Run it from a terminal that has Screen
  Recording access.
- Add `--mic` to record the microphone too, and check its track.
- `.build/release/StudioRecorder --selftest --resize NAME WIDTHxHEIGHT`
  resizes a window with the app code. Put the window back after the check.
- `STUDIORECORDER_SANDBOX=DIR` keeps the takes and their records in DIR and
  turns uploads off. Always set it when you start the app for a check.
- `STUDIORECORDER_AUTOSTART=1` starts a session at launch with the last
  project, script, and source. `=record` also starts a take; `=flow` also
  stops it early, to check the stop at the end of the voice.
- Take window pictures with `screencapture -o -l <window id>`.
- Stop a check copy by its PID (`pgrep -f "release/StudioRecorder$"`).
  Never `pkill -x StudioRecorder`: it also closes the installed app.
- Never run the bridge `upload` command against the real Studio from a check,
  except into a project that you made for the check and delete after it. Use
  `"status": "draft"` in the job.

## Git

- Commit and push finished work to `main` at once. Stage explicit paths.
  Never force-push.
- Write docs and commit messages in ASD-STE100 Simplified Technical English.
