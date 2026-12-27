"""Package locale resources and translate system permission prompts at build time."""

import json
from pathlib import Path
import plistlib
import re
import shutil
import sys


def write_plist(path, data, fmt=plistlib.FMT_XML):
    with path.open("wb") as handle:
        plistlib.dump(data, handle, fmt=fmt)


def package(contents):
    root = Path(__file__).resolve().parents[1]
    resources = contents / "Resources"
    resources.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(root / "Sources/process_session.py", resources / "process_session.py")
    shutil.copyfile(root / "LICENSE", resources / "LICENSE")
    shutil.copyfile(root / "THIRD_PARTY_NOTICES.md", resources / "THIRD_PARTY_NOTICES.md")
    for notice in sorted((root / "docs/licenses").glob("*.txt")):
        destination = resources / "docs/licenses" / notice.name
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(notice, destination)
    locales = resources / "i18n"
    source = root / "Resources/i18n"
    for item in sorted(source.rglob("*.json")):
        if item.is_symlink() or not item.is_file() or source not in item.resolve().parents:
            raise ValueError(f"Expected a regular localization file: {item}")
        target = locales / item.relative_to(source)
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(item, target)

    names = {
        "CFBundleDisplayName": "appName",
        "CFBundleName": "appName",
        "NSMicrophoneUsageDescription": "micPermission",
        "NSScreenCaptureUsageDescription": "screenPermission",
    }
    defaults = {
        "appName": "Screen Feedback",
        "micPermission": "Record your voice to transcribe feedback locally on this Mac.",
        "screenPermission": "Record the display you choose and save the areas you mark.",
    }
    translations = {"en": defaults}
    for file in sorted((locales / "ui").glob("*.json")):
        if not re.fullmatch(r"[a-z]{2,3}(?:-[a-zA-Z0-9]+)*", file.stem):
            raise ValueError(f"Invalid language tag: {file.stem}")
        strings = json.loads(file.read_text(encoding="utf-8"))
        translations[file.stem] = {key: strings[key] for key in defaults}
    for locale, values in translations.items():
        if any(not isinstance(value, str) or not value.strip() for value in values.values()):
            raise ValueError(f"Missing app name or permission text in {locale}")
        folder = resources / f"{locale}.lproj"
        folder.mkdir()
        result = {key: values[source_key] for key, source_key in names.items()}
        write_plist(folder / "InfoPlist.strings", result, plistlib.FMT_BINARY)
    info = {
        "CFBundleIdentifier": "io.github.sds33233.ScreenFeedback",
        "CFBundleExecutable": "ScreenFeedback",
        "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": "3.0.0",
        "CFBundleVersion": "300",
        "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundleIconFile": "AppIcon.icns",
        "CFBundleDevelopmentRegion": "en",
        "LSMinimumSystemVersion": "15.0",
        "LSUIElement": True,
        "NSHighResolutionCapable": True,
        **{key: translations["en"][source_key] for key, source_key in names.items()},
    }
    write_plist(contents / "Info.plist", info)


if __name__ == "__main__":
    package(Path(sys.argv[1]))
