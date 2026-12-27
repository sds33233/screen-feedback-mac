# Testing Screen Feedback

Run `./build.sh`, then `./scripts/test.sh`. This verifies the catalogs, language preferences, return target selection, multi-display selection, disk handling, cleanup policy, recording completion, timestamp matching, offline previews and bundled resources. Install FFmpeg before running media tests. Some tests skip when it is unavailable.

Run `./scripts/check-panels.sh` in a macOS login session. It creates the actual AppKit controls for 11 locales in five states and checks button fit, picker availability and report visibility. It does not launch a status item, record a screen, change the clipboard or test real focus transitions.

The bundled executable supports `--self-check` and `--check-shortcuts`. The former checks resource and runtime paths. Verify the model with `./scripts/setup-model.sh --check` as well. A path check alone cannot guarantee accurate transcription.

## Cloud checks

The GitHub Actions workflow builds a universal app on macOS 15 (Intel) and macOS 26 (Apple silicon). Each job checks both binary slices, then runs the tests, shortcut checks and offscreen controls on its native architecture. The jobs use synthetic media and a temporary Python environment with hash-checked [macOS wheels](../.github/ffmpeg-macos.txt) for FFmpeg. They do not request access to a microphone, the screen or personal recordings.

## Manual acceptance on a Mac

Use a disposable document with no private information. Do not submit a message.

- Choose a display, switch the interface language and restart. Verify the chosen language persists. Choose a different speech language or leave it on automatic.
- Start recording. Speak a sentence without drawing. Draw on the selected display, describe the edit and save with Esc. Click through to the underlying document. Repeat with a different custom exit key.
- Pause, wait and resume. Stop normally. Confirm that the report retains speech outside the mark, excludes the pause and links the intended screenshot. Check the MP4 microphone track and report warnings.
- With another app frontmost, open the menu and choose Copy & Return. Paste in a disposable editor. Confirm the local path is correct and nothing is sent. Try Copy Only. Close the original app before returning and check that no unrelated app is launched.
- Test the macOS sharing stop control and a display change during capture. Confirm input is released. Check the end of the video and any warning about an unsaved drawing.
- Select an external disk, finish a test recording and eject the disk while idle. Starting again should require the selected disk or an explicit new folder.
- Review cleanup with disposable sessions only. The current and unfinished recordings should remain protected.

Automated tests do not establish live microphone or recording authorization, speech accuracy in every language, or compatibility with every Mac and display.
