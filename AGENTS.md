# ScenesRecorder agent instructions

ScenesRecorder is a native macOS app (Swift 6, SwiftUI, ScreenCaptureKit)
that records one screen take for each line of a Scenes recording script and
uploads it to Scenes. Read `README.md` first.

## Principles

- Never lose a take. A file stays on disk until Scenes holds it with the same
  SHA-256. Do not add a path that deletes a file before that, except a
  person's explicit discard (to the Trash).
- Send nothing to Scenes without the person's action. Automatic uploads are
  only for takes that the person finished.
- The UI is small, dark, and quiet. No help text, no taglines. A shortcut
  shows as keycaps on its control.
- Keep the script parser equal to the Scenes prompter parser. Update
  `Sources/ScenesRecorderCore/RecordingScript.swift` and its tests when the
  script format changes.
- The system sound is always the first audio track of a take, and the
  microphone the second: Scenes plays and measures only the first one.
- An installed app updates only to a release with the same bundle ID and
  Developer ID team, and with `ScenesRecorder.dmg` as its disk image. Do not
  change these: the installed apps could not update again.
- Ask for the least access, and only when an action needs it. Never ask for
  "Override System Protections" (access to all apps and data). The shortcuts are
  Carbon hot keys, which need no permission. Only the resize of a window needs
  Accessibility, for that app alone: use `Permission.resize`.
- The app is ScenesRecorder. Keep the wire names `studiorecorder.recipe/v1`,
  `"provider": "studiorecorder"`, and `studiorecorder-take-` unchanged:
  existing takes use them.
- Texts for users say Scenes.run. The code and these instructions say Scenes.
- A take that shows another app, or whose window closed, is never uploaded
  without the person's action.
- Use the native Scenes client in `ScenesRecorderCore`. Keep tokens in the
  keychain and uploads in the workspace of the user who recorded the take.

## Checks

- Run `scripts/check.sh` before each commit. The Swift build must have no
  warnings.
- Write tests only for behaviour that matters: timing, take state, upload
  rules, sign-in, parser equality.

### Check the app without a person

- The person uses this Mac at the same time. Prefer a check that opens no window
  and takes no focus. Ask first before a check that does: `--selftest`,
  `scripts/screenshots.sh`, a start of the app, or System Settings.
- `SCENESRECORDER_SANDBOX=DIR .build/release/ScenesRecorder --previews DIR` draws
  the permission steps, the settings and the project list off screen, and checks
  the keys of the list. Look at the pictures in DIR. Add new views to `Previews.swift`.
- `.build/release/ScenesRecorder --selftest [window name]` records two takes
  of a window on one stream and checks the files. It plays a short system
  sound to check the audio track. Run it from a terminal that has Screen
  Recording access.
- Add `--mic` to record the microphone too, and check its track.
- `.build/release/ScenesRecorder --selftest --resize NAME WIDTHxHEIGHT`
  resizes a window with the app code. Put the window back after the check.
- `SCENESRECORDER_SANDBOX=DIR` keeps the takes and their records in DIR and
  turns uploads off. Always set it when you start the app for a check.
- `SCENESRECORDER_AUTOSTART=1` starts a session at launch with the last
  project, script, and source. `=record` also starts a take; `=flow` also
  stops it early, to check the stop at the end of the voice.
- To check the update, build an old version with the Developer ID certificate:
  `BUILD=1 scripts/build-app.sh`. Start `build/ScenesRecorder.app` with
  `SCENESRECORDER_AUTOSTART=update`: it replaces itself with the latest release
  and opens it. Start the executable in the app, not with `open`.
- Take window pictures with `screencapture -o -l <window id>`.
- Stop a check copy by its PID (`pgrep -f "release/ScenesRecorder$"`).
  Never `pkill -x ScenesRecorder`: it also closes the installed app.
- Test real uploads only in a project that you create for the check. Set
  `"status": "draft"` in the job. Delete the test project after the check.

### README pictures

- When a change shows in setup, a take or the end of a session, run
  `scripts/screenshots.sh`, look at the pictures in `docs/screenshots`, and
  commit them with the change.
- Use only the demo project (`Demo.swift`) in public pictures. Never show a real
  account, project, or window.

## Release

- After a big change is on `main`, ask the person: "Do you want to publish a new
  version?" Do not tell the person to run the release. After a yes, or when the
  person asks for a release, publish it yourself.
- Set `SIGN_IDENTITY` to the Developer ID Application name from
  `security find-identity -v -p codesigning`, and `NOTARY_PROFILE` to the
  `notarytool` profile of this Mac. Then run `scripts/release.sh`.
- Then check that an old version updates to the new release (see above). Wait
  one minute first: GitHub caches the latest release.

## Git

- Commit and push finished work to `main` at once. Stage explicit paths.
  Never force-push.
- Write docs and commit messages in ASD-STE100 Simplified Technical English.
