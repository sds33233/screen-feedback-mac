# Screen Feedback for Mac

[简体中文](docs/README.zh-Hans.md) · [Watch the 55-second demo](docs/demo.mp4) · [Build and test](#build-on-your-mac)

Record a display and explain what you want to change as you use your apps. Drag to circle a problem, save the annotated screenshot and continue working. Screen Feedback pairs each screenshot with nearby speech and saves a full transcript, including comments made between drawings.

[![A red circle around a heading and two controls on a Mac display](docs/demo-preview.png)](docs/demo.mp4)

The [silent demo](docs/demo.mp4) uses a redacted recording of an earlier build. Selected menu labels and the pasted prompt were edited to reflect the public interface. [Chinese and English captions](docs/demo.zh-en.srt) are also available as text.

## Build on your Mac

Use macOS 15 or later, Xcode 16 or newer or compatible Command Line Tools, and Python 3.9 or later. The following commands use [Homebrew](https://brew.sh/) for the local speech tools.

```sh
git clone https://github.com/sds33233/screen-feedback-mac.git
cd screen-feedback-mac
brew install python ffmpeg whisper.cpp
./scripts/setup-model.sh
./build.sh
open "dist/Screen Feedback.app"
```

On Intel Macs, Homebrew may need to build [FFmpeg](https://formulae.brew.sh/formula/ffmpeg) and [whisper.cpp](https://formulae.brew.sh/formula/whisper.cpp) from source. If you already have those tools, skip the Homebrew step. You can point the app at existing executables using the runtime configuration below. For a build without speech recognition, skip both the Homebrew and model steps and keep Python installed.

The model setup downloads a multilingual Whisper base model (about 148 MB) and verifies its checksum. Use `./scripts/setup-model.sh --check` to check an existing installation. Recording and screenshot reports still work with Python alone. Without the speech tools or model, the app warns you and skips transcription.

The build is locally signed. For a universal binary use `UNIVERSAL=1 ./build.sh`. Move the app to its final location before granting permissions. macOS may ask for authorization again after a rebuild. Build from source if a downloaded binary is blocked. Keep macOS security protections enabled.

## Record and share feedback

1. Open **Feedback** in the menu bar. Choose a display and a save folder. Allow screen recording and microphone access when prompted. If macOS requests a restart, reopen the app.
2. Click **Start Recording** or press **⌃⌥F**. Keep speaking while you interact with other apps.
3. Press **⌃⌥F** again, release the keys, then drag to draw. Press **Esc** to save a screenshot, clear the overlay and restore normal clicks. You can change both shortcuts. The video shows Space as a custom exit key.
4. Use **Pause** and **Resume** for breaks. **Finish & Copy** processes the recording locally and copies a prompt containing the report path. Check **Screenshots & Text** before sharing.
5. **Copy & Return** returns to the app you were using. Press **⌘V**, review the text and send it yourself. **Copy Only** leaves the panel open. No app, project, window or conversation is selected by name. If the prior app is no longer available, paste manually wherever you choose.

An assistant with access to the recording folder can follow the path and open the screenshots. For a browser chat or a remote assistant without file access, attach the reviewed Markdown report and relevant PNGs. The clipboard contains a prompt and a local path. It does not transfer files.

## Languages

**Language** follows your Mac by default. Choose English, 简体中文, 繁體中文, 日本語, 한국어, Español, Français, Deutsch, Português (Brasil), Italiano or Русский. The panel updates immediately. New reports, local HTML previews and clipboard prompts follow the selected language. macOS controls system dialogs. Existing reports stay in their original language.

**Speech language** defaults to auto-detection. You can select a spoken language independently of the interface. Both Chinese interfaces use Chinese speech recognition. Transcripts retain the spoken language. Review recognition errors and check whether speech and nearby marks actually refer to the same issue.

## Files and privacy

- The default folder is `~/Movies/Screen Feedback`. You can choose a writable local or external folder. Changes apply to new recordings. A missing selected disk stops recording without redirecting files elsewhere.
- A session contains MP4 clips with microphone audio, PNGs, `feedback-report.md`, `feedback-preview.html`, `transcript.json`, metadata and processing files. Paused intervals are excluded from the transcript. Spoken feedback can be saved even when there are no marks.
- Screen and microphone capture start only on your command. The app does not upload recordings. Your clipboard, synced folders and any service you send files to have their own privacy settings. Review names, paths, other windows and notifications before sharing.
- **Clean Up** moves only selected eligible sessions to Trash after confirmation. This includes their recordings, reports, screenshots and transcripts.
- To use a different runtime, put a JSON object in `~/Library/Application Support/ScreenFeedbackMac/runtime-config.json`. Optional keys are `python`, `ffmpeg`, `whisperBinary` and `whisperModel`. Use absolute paths to trusted local tools and a multilingual model.

## Development

```sh
./scripts/test.sh
./scripts/check-panels.sh
"dist/Screen Feedback.app/Contents/MacOS/ScreenFeedback" --self-check
```

The tests use synthetic sessions and temporary folders. The AppKit layout test requires a Mac GUI session and renders the actual controls offscreen. Automated tests do not grant privacy permissions or perform a live screen recording. [Manual checks and coverage](docs/TESTING.md).

## License

Original code and translations are available under the [MIT License](LICENSE). See [third-party licenses, credits and demo terms](THIRD_PARTY_NOTICES.md).
