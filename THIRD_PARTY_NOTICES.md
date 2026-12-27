# Credits and third-party notices

Screen Feedback is an independent macOS application. The [MIT license](LICENSE) covers the project's original code, localization files and icon generator. It grants no rights to other products' brands or interface artwork visible in the demonstration. The demo is included for viewing as project documentation.

## Local runtime

No third-party app, command-line binary, model, library or recording is embedded in the app bundle. The app uses Apple system frameworks and runs the following separately installed tools as local subprocesses.

| Component | Purpose | License and source |
| --- | --- | --- |
| Python 3 | Runs the included standard-library report processor | [PSF license](https://docs.python.org/3/license.html) |
| FFmpeg | Extracts and aligns microphone audio from recorded clips | [FFmpeg licensing](https://ffmpeg.org/legal.html). The build can be LGPL or GPL depending on its configuration. Check the installed tool with `ffmpeg -L`. |
| whisper.cpp | Optional offline speech recognition through `whisper-cli` | [Project and upstream license](https://github.com/ggml-org/whisper.cpp/blob/master/LICENSE) · [MIT notice](docs/licenses/whisper.cpp.txt) |
| OpenAI Whisper | Optional multilingual weights for speech recognition | [OpenAI Whisper license](https://github.com/openai/whisper/blob/main/LICENSE) · [MIT notice](docs/licenses/Whisper.txt) |

The [model setup script](scripts/setup-model.sh) downloads the [converted multilingual base model](https://huggingface.co/ggerganov/whisper.cpp/blob/fb5ed9369c26eaf08392504d8446da431e0fffb9/ggml-base.bin) only when you run it. It checks the SHA-256 before installation. The weights are separate from both the source and application package.

## Test environment

Cloud tests install [imageio-ffmpeg 0.8.2](https://pypi.org/project/imageio-ffmpeg/0.8.2/) in a temporary environment. The Python wrapper uses the [BSD 2-Clause license](docs/licenses/imageio-ffmpeg.txt). The separate FFmpeg executable inside its macOS wheel is governed by its own [FFmpeg license](https://ffmpeg.org/legal.html). Neither the wheel nor its executable is distributed with this project.

## Earlier experiments and references

The following projects informed early experiments. Their app code and runtime files are excluded from this distribution. Their notices are preserved here for attribution.

- [MarkuprPlus 3.2.0](https://github.com/hashfunction/MarkuprPlus/tree/4ab4e6e4b337df961ec49f5120d89687dd94a52b) by Eddie San Juan inspired the annotated issue and nearby narration workflow. [MIT notice](docs/licenses/MarkuprPlus.txt).
- [Annotate 1.7.0](https://github.com/epilande/Annotate/tree/63e4fc7148c484d2849e95a9f36ffda3c5afd7f6) by Emmanuel Pilande was used to explore desktop annotation. [MIT notice](docs/licenses/Annotate.txt).
- [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts) by Sindre Sorhus was a reference for shortcut recording. The app registers its own shortcuts with macOS. [MIT notice](docs/licenses/KeyboardShortcuts.txt).

The demonstration shows other software to illustrate a clipboard workflow. No affiliation, endorsement, account, API key or vendor-specific extension is required.
