"""Local postprocessing for the unified recorder. Stdout is exactly one JSON object."""

from __future__ import annotations

import argparse
import datetime as dt
import fcntl
import hashlib
import json
import math
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import time
import uuid
import wave
from array import array
from html import escape
from pathlib import Path
from urllib.parse import quote

SCHEMA = "screen-feedback.unified.v1"
HERE = Path(__file__).resolve().parent
CATALOG_DIR = (HERE if (HERE / "i18n").is_dir() else HERE.parent / "Resources") / "i18n" / "reports"
SPEECH_LANGUAGES = ("auto", "zh", "en", "ja", "ko", "es", "fr", "de", "pt", "it", "ru")
BASE_STRINGS = json.loads((CATALOG_DIR / "en.json").read_text(encoding="utf-8"))
STRINGS = BASE_STRINGS
LOCALE = "en"


def use_locale(requested):
    """Resolve language tags against shipped files only. Each CLI run handles one session."""
    global LOCALE, STRINGS
    available = {p.stem.lower(): p for p in CATALOG_DIR.glob("*.json")}
    tag = requested.replace("_", "-").lower()
    lang = tag.split("-")[0]
    candidates = [tag]
    if lang == "zh":
        candidates.append(
            "zh-hant" if {"hant", "mo", "hk", "tw"}.intersection(tag.split("-")) else "zh-hans"
        )
        candidates.append("zh-hans")
    candidates += [lang, "pt-br" if lang == "pt" else "en", "en"]
    chosen = next(available[key] for key in candidates if key in available)
    LOCALE = chosen.stem
    STRINGS = BASE_STRINGS | json.loads(chosen.read_text(encoding="utf-8"))


def tr(key, *args):
    return STRINGS[key].format(*args)


class BridgeError(Exception):
    def __init__(self, status, message):
        super().__init__(message)
        self.status, self.message = status, message


def fail(status, message):
    raise BridgeError(status, message)


def finite(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def identity(path):
    stat = path.stat()
    return [stat.st_size, stat.st_mtime_ns]


def input_fingerprint(folder, files, snapshots, *, legacy_root=None):
    """New fingerprints survive moves; old ones retain their original path keys."""
    identities = {}
    for path in files:
        relative = path.relative_to(folder)
        key = str(legacy_root / relative) if legacy_root is not None else str(relative)
        identities[key] = snapshots[str(path)]
    return hashlib.sha256(
        json.dumps(
            {"input": sha(folder / "session-input.json"), "files": identities}, sort_keys=True
        ).encode()
    ).hexdigest()


def completed_report_root(trace, report_path):
    """A migrated report must still be reachable through its original location."""
    original = trace.get("reportPath")
    if not isinstance(original, str) or not Path(original).is_absolute():
        fail("incomplete", tr("noSession"))
    path = Path(original)
    if path.resolve() != report_path:
        fail("incomplete", tr("noSession"))
    return path.parent


def read_json(path):
    if path.stat().st_size > 16 * 1024 * 1024:
        fail("invalid_input", tr("invalid"))
    value = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(value, dict):
        fail("invalid_input", tr("invalid"))
    return value


def read_whisper_json(path):
    """Recover decoder-produced text bytes only; session/manifest JSON stays strict."""
    if path.stat().st_size > 16 * 1024 * 1024:
        fail("processing_failed", tr("invalidTranscript"))
    raw = path.read_bytes()
    replacements = 0
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError:
        # Whisper can end a repetitive token stream in the middle of a UTF-8
        # character while still writing a complete JSON document.
        text = raw.decode("utf-8", errors="replace")
        replacements = text.count("\ufffd")
    try:
        value = json.loads(text)
    except json.JSONDecodeError:
        fail("processing_failed", tr("invalidTranscript"))
    if not isinstance(value, dict):
        fail("processing_failed", tr("invalidTranscript"))
    discarded = 0
    if replacements and isinstance(value.get("transcription"), list):
        kept = []
        for entry in value["transcription"]:
            if isinstance(entry, dict) and isinstance(entry.get("text"), str) and "\ufffd" in entry["text"]:
                discarded += 1
            else:
                kept.append(entry)
        value = {**value, "transcription": kept}
    return value, replacements, discarded


def atomic(path, text):
    if path.is_symlink():
        fail("invalid_input", tr("invalidPath"))
    handle, name = tempfile.mkstemp(prefix=".processing-", dir=path.parent)
    try:
        with os.fdopen(handle, "w", encoding="utf-8") as stream:
            stream.write(text)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(name, path)
    finally:
        if Path(name).exists():
            Path(name).unlink()


def json_write(path, value):
    atomic(path, json.dumps(value, ensure_ascii=False, indent=2) + "\n")


def progress(folder, state, message, **extra):
    json_write(
        folder / "processing-status.json",
        {
            "state": state,
            "message": message,
            "updatedAt": dt.datetime.now(dt.timezone.utc).isoformat(),
            **extra,
        },
    )


def local_file(folder, relative, required=True):
    if not isinstance(relative, str) or not relative or Path(relative).is_absolute():
        fail("invalid_input", tr("invalidPath"))
    path = (folder / relative).resolve()
    if not path.is_relative_to(folder):
        fail("invalid_input", tr("invalidPath"))
    if required and (not path.is_file() or path.stat().st_size == 0):
        fail("incomplete", tr("incomplete"))
    return path


def executable(name, explicit=None):
    """Return a usable executable. An explicit missing path never falls back."""
    located = explicit or shutil.which(name)
    if not located:
        return None
    path = Path(located).expanduser()
    return str(path.resolve()) if path.is_file() and os.access(path, os.X_OK) else None


def validate_input(folder):
    source = folder / "session-input.json"
    value = read_json(source)
    if value.get("schema") != SCHEMA or value.get("state") != "stopped":
        fail("incomplete", tr("notStopped"))
    if not isinstance(value.get("sessionId"), str) or not value["sessionId"]:
        fail("invalid_input", tr("invalid"))
    start, end = value.get("startTime"), value.get("endTime")
    if (
        not finite(start)
        or not finite(end)
        or start <= 0
        or end < start
        or end > time.time() * 1000 + 300000
    ):
        fail("invalid_input", tr("invalidTime"))
    audio_start = value.get("audioStartTime", start)
    if not finite(audio_start) or not start - 10000 <= audio_start <= end:
        fail("invalid_input", tr("invalidTime"))
    recording_warnings = value.get("recordingWarnings", [])
    if (
        not isinstance(recording_warnings, list)
        or len(recording_warnings) > 20
        or any(
            not isinstance(warning, str) or not warning.strip() or len(warning) > 1000
            for warning in recording_warnings
        )
    ):
        fail("invalid_input", tr("invalid"))
    marks = value.get("marks", [])
    if not isinstance(marks, list) or len(marks) > 1000:
        fail("invalid_input", tr("invalid"))
    normalized, ids, files = [], set(), [source]
    for i, mark in enumerate(marks, 1):
        if (
            not isinstance(mark, dict)
            or not finite(mark.get("recordedAt"))
            or not start - 1000 <= mark["recordedAt"] <= end + 1000
        ):
            fail("invalid_input", tr("invalidTime"))
        identifier = mark.get("id", f"mark-{i:03d}")
        if not isinstance(identifier, str) or not identifier or identifier in ids:
            fail("invalid_input", tr("invalid"))
        ids.add(identifier)
        image = local_file(folder, mark.get("screenshotPath"))
        with image.open("rb") as stream:
            header = stream.read(24)
        if (
            len(header) < 24
            or header[:8] != b"\x89PNG\r\n\x1a\n"
            or min(struct.unpack(">II", header[16:24])) == 0
        ):
            fail("invalid_input", tr("invalid"))
        window_start = mark.get("commentStartTime", mark["recordedAt"] - 5000)
        window_end = mark.get("commentEndTime", mark["recordedAt"] + 2000)
        if not finite(window_start) or not finite(window_end) or window_end < window_start:
            fail("invalid_input", tr("invalidTime"))
        normalized.append(
            {
                **mark,
                "id": identifier,
                "ordinal": i,
                "screenshotPath": str(image.relative_to(folder)),
                "commentStartTime": max(start, window_start),
                "commentEndTime": min(end, window_end),
            }
        )
        files.append(image)
    recordings = []
    if "recordingSegments" in value:
        supplied = value["recordingSegments"]
        if not isinstance(supplied, list) or not supplied or len(supplied) > 1000:
            fail("invalid_input", tr("invalid"))
        previous_end, seen_paths = None, set()
        for index, item in enumerate(supplied, 1):
            if not isinstance(item, dict):
                fail("invalid_input", tr("invalid"))
            segment_start, segment_end = item.get("startTime"), item.get("endTime")
            if (
                not finite(segment_start)
                or not finite(segment_end)
                or segment_end < segment_start
                or segment_start < start
                or segment_end > end
            ):
                fail("invalid_input", tr("invalidTime"))
            if previous_end is not None and segment_start < previous_end:
                fail("invalid_input", tr("invalidTime"))
            segment_audio_start = item.get("audioStartTime", segment_start)
            if (
                not finite(segment_audio_start)
                or not segment_start - 10000 <= segment_audio_start <= segment_end
            ):
                fail("invalid_input", tr("invalidTime"))
            path = local_file(folder, item.get("path"))
            if path in seen_paths:
                fail("invalid_input", tr("invalid"))
            seen_paths.add(path)
            previous_end = segment_end
            files.append(path)
            recordings.append(
                {
                    **item,
                    "id": f"R-{index:03d}",
                    "path": str(path.relative_to(folder)),
                    "audioStartTime": segment_audio_start,
                    "media": path,
                }
            )
    else:
        audio = local_file(folder, value.get("audioPath", "microphone.wav"), required=False)
        recording = local_file(folder, value.get("recordingPath", "screen-recording.mp4"), required=False)
        media = audio if audio.is_file() else recording
        if not media.is_file():
            fail("incomplete", tr("incomplete"))
        files.append(media)
        recordings.append(
            {
                "id": "R-001",
                "path": str(media.relative_to(folder)),
                "startTime": start,
                "endTime": end,
                "audioStartTime": audio_start,
                "media": media,
            }
        )
    value = {**value, "audioStartTime": recordings[0]["audioStartTime"], "marks": normalized}
    return value, files, recordings


def stable_files(files, timeout=8):
    deadline = time.monotonic() + timeout
    previous = None
    while time.monotonic() < deadline:
        current = {str(p): identity(p) for p in files}
        if current == previous and all(time.time_ns() - x[1] >= 2_000_000_000 for x in current.values()):
            return current
        previous = current
        time.sleep(0.2)
    fail("incomplete", tr("incomplete"))


def run(command, log, timeout=1800, cwd=None):
    try:
        temporary = log.parent / "temporary"
        if temporary.is_symlink():
            fail("invalid_input", tr("invalidPath"))
        temporary.mkdir(exist_ok=True, mode=0o700)
        environment = os.environ.copy()
        for name in ("TMPDIR", "TMP", "TEMP"):
            environment[name] = str(temporary)
        with log.open("ab") as stream:
            result = subprocess.run(
                command,
                check=False,
                stdout=stream,
                stderr=stream,
                timeout=timeout,
                cwd=cwd,
                env=environment,
            )
        if result.returncode:
            fail("processing_failed", tr("failed"))
    except (OSError, subprocess.TimeoutExpired):
        fail("processing_failed", tr("failed"))


def transcribe(command, log, work, cpu_only):
    """Use the CPU on machines with no usable GPU backend."""
    if cpu_only:
        run([*command, "-ng"], log, cwd=work)
        return
    try:
        run(command, log, cwd=work)
    except BridgeError as exc:
        if exc.status != "processing_failed" or not log.is_file():
            raise
        # Some Metal installations load the model but fail to allocate GPU
        # buffers. Limit the retry to backend errors, never arbitrary timeouts.
        with log.open("rb") as stream:
            stream.seek(max(0, log.stat().st_size - 16384))
            tail = stream.read().lower()
        if not any(
            msg in tail
            for msg in (
                b"metal buffer",
                b"ggml_metal_buffer_init: error",
                b"ggml_metal_init: error",
                b"failed to initialize metal",
            )
        ):
            raise
        run([*command, "-ng"], log, cwd=work)


def normalize_audio(ffmpeg, media, wav_path, log):
    # MP4 microphone samples can begin later than video PTS zero. Preserve that
    # delay as silence so transcript offsets retain the recording's time origin.
    run(
        [
            ffmpeg,
            "-v",
            "error",
            "-nostdin",
            "-i",
            str(media),
            "-map",
            "0:a:0",
            "-vn",
            "-af",
            "aresample=16000:async=1:first_pts=0",
            "-ac",
            "1",
            "-ar",
            "16000",
            "-c:a",
            "pcm_s16le",
            str(wav_path),
        ],
        log,
    )


def waveform_activity(wav_path):
    with wave.open(str(wav_path), "rb") as wav:
        if wav.getnchannels() != 1 or wav.getsampwidth() != 2 or wav.getframerate() != 16000:
            fail("processing_failed", tr("failed"))
        duration = wav.getnframes() / 16000
        windows, index = [], 0
        while data := wav.readframes(1600):
            samples = array("h", data)
            if sys.byteorder != "little":
                samples.byteswap()
            rms = math.sqrt(sum(s * s for s in samples) / max(1, len(samples))) / 32768
            if rms >= 10 ** (-50 / 20):
                windows.append((index * 0.1, index * 0.1 + len(samples) / 16000))
            index += 1
    return duration, windows


def parse_transcript(raw, duration, active, audio_start):
    entries = raw.get("transcription")
    if not isinstance(entries, list):
        fail("processing_failed", tr("invalidTranscript"))
    kept, suppressed = [], 0
    for entry in entries:
        if not isinstance(entry, dict):
            fail("processing_failed", tr("invalidTranscript"))
        offsets = entry.get("offsets", {})
        if not isinstance(offsets, dict) or not isinstance(entry.get("text", ""), str):
            fail("processing_failed", tr("invalidTranscript"))
        start, end = offsets.get("from"), offsets.get("to")
        text = entry.get("text", "").strip()
        if not text:
            continue
        if (
            not finite(start)
            or not finite(end)
            or start < 0
            or end < start
            or start > (duration + 1) * 1000
        ):
            fail("processing_failed", tr("invalidTranscript"))
        start, end = start / 1000, min(end / 1000, duration)
        active_seconds = sum(max(0, min(end, b) - max(start, a)) for a, b in active)
        if active_seconds < min(0.15, max(0.05, (end - start) * 0.05)):
            suppressed += 1
            continue
        kept.append(
            {
                "id": f"T-{len(kept) + 1:03d}",
                "text": text,
                "startSeconds": start,
                "endSeconds": end,
                "startTime": audio_start + start * 1000,
                "endTime": audio_start + end * 1000,
                "audioActivitySeconds": round(active_seconds, 3),
            }
        )
    return kept, suppressed


def match_marks(marks, segments):
    matched = []
    for mark in marks:
        nearby = [
            segment
            for segment in segments
            if segment["endTime"] >= mark["commentStartTime"] - 750
            and segment["startTime"] <= mark["commentEndTime"] + 750
        ]
        matched.append(
            {
                **mark,
                "nearbyTranscriptIds": [s["id"] for s in nearby],
                "comment": " ".join(s["text"] for s in nearby),
                "transcriptionStatus": "available" if nearby else "unavailable",
                "evidenceWarning": tr("match"),
            }
        )
    return matched


def transcript_time_label(segment):
    return (
        f"{segment['recordingSegmentId']} · {tr('track')} "
        f"{segment['startSeconds']:.2f}–{segment['endSeconds']:.2f} {tr('seconds')} · "
        f"{tr('elapsed')} {segment['sessionStartSeconds']:.2f}–{segment['sessionEndSeconds']:.2f} {tr('seconds')}"
    )


def md_text(value):
    """Keep captured text inert in Markdown viewers as well as in HTML."""
    return (
        escape(value, quote=False)
        .replace("\\", "\\\\")
        .replace("[", "\\[")
        .replace("]", "\\]")
        .replace("`", "\\`")
    )


def md_url(relative):
    return "./" + quote(relative, safe="/").replace("(", "%28").replace(")", "%29")


def markdown(value, segments, marks, warnings, recordings):
    start = value["startTime"]

    def interval(item, first="startTime", last="endTime"):
        return f"{(item[first] - start) / 1000:.2f}–{(item[last] - start) / 1000:.2f} {tr('seconds')}"

    def quotation(segment):
        return ["> " + md_text(line) for line in segment["text"].splitlines()] + [""]

    lines = [
        "# " + tr("title"),
        "",
        tr("intro"),
        "",
        f"{tr('session')} · {md_text(value['sessionId'])}",
        "",
        tr("usage"),
        "",
    ]
    if len(recordings) > 1:
        lines += [tr("parts", len(recordings)), ""]
    if warnings:
        lines += ["## " + tr("warnings"), "", *["- " + md_text(w) for w in warnings], ""]
    lines += ["## " + tr("marks"), ""]
    if not marks:
        lines += [tr("noMarks"), ""]
    by_id = {s["id"]: s for s in segments}
    for mark in marks:
        label = f"MX-{mark['ordinal']:03d}"
        lines += [
            f"### {label} · {(mark['recordedAt'] - start) / 1000:.2f} {tr('seconds')}",
            "",
            f"![{label} {tr('image')}]({md_url(mark['screenshotPath'])})",
            "",
            f"{tr('drawing')} · {interval(mark, 'commentStartTime', 'commentEndTime')}",
            "",
        ]
        for identifier in mark["nearbyTranscriptIds"]:
            segment = by_id[identifier]
            lines += [
                f"{tr('nearby')} {identifier} · {transcript_time_label(segment)}",
                "",
                *quotation(segment),
            ]
        if not mark["nearbyTranscriptIds"]:
            lines += [tr("noNearby"), ""]
    lines += ["## " + tr("transcript"), ""]
    for segment in segments:
        lines += [f"### {segment['id']} · {transcript_time_label(segment)}", "", *quotation(segment)]
    if not segments:
        lines += [tr("noSpeech"), ""]
    lines += ["## " + tr("originals"), ""]
    for recording in recordings:
        links = f"[{tr('recording')}]({md_url(recording['path'])})"
        if recording.get("audioPath"):
            links += f" · [{tr('track')}]({md_url(recording['audioPath'])})"
        lines.append(f"- {recording['id']} · {links} · {tr('elapsed')} {interval(recording)}")
    return "\n".join(lines) + "\n"


PREVIEW_STYLE = """
body{margin:0;background:#f3f5f8;color:#19212d;font:16px/1.65 -apple-system,BlinkMacSystemFont,sans-serif}
main{max-width:1040px;margin:auto;padding:32px 24px;overflow-wrap:anywhere}
section{background:white;border:1px solid #dce2e9;border-radius:14px;padding:24px;margin:22px 0}
h1{font-size:30px}h2{margin-top:0}h3{font-size:18px}
img{display:block;max-width:100%;height:auto;border:1px solid #dce2e9;border-radius:8px}
blockquote{white-space:pre-wrap;margin:10px 0;padding:14px 18px;background:#f0f5ff;border-inline-start:4px solid #4677d2}
.time,.muted{font-size:14px;color:#596579}a{color:#245cbc}li{margin:6px 0}
"""


def html_preview(value, segments, marks, warnings, recordings):
    """An offline, script-free companion; every recorded string is escaped."""

    def label(key):
        return escape(tr(key))

    def href(path):
        return escape(md_url(path), quote=True)

    def speech(segment):
        return (
            f'<p class="time">{escape(segment["id"])} · {escape(transcript_time_label(segment))}</p>'
            f'<blockquote dir="auto">{escape(segment["text"])}</blockquote>'
        )

    html = [
        f'<!doctype html><html lang="{escape(LOCALE)}"><head><meta charset="utf-8">',
        '<meta name="viewport" content="width=device-width,initial-scale=1">',
        "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; img-src 'self' file:; style-src 'unsafe-inline'\">",
        f"<title>{label('title')}</title><style>{PREVIEW_STYLE}</style></head><body><main>",
        f"<h1>{label('title')}</h1><p>{label('intro')}</p><p>{label('usage')}</p>",
        f'<p class="muted">{label("session")} · {escape(value["sessionId"])}</p>',
    ]
    if len(recordings) > 1:
        html.append(f"<p>{escape(tr('parts', len(recordings)))}</p>")
    if warnings:
        html.append(f"<section><h2>{label('warnings')}</h2><ul>")
        html.extend(f"<li>{escape(w)}</li>" for w in warnings)
        html.append("</ul></section>")
    by_id = {s["id"]: s for s in segments}
    for mark in marks:
        key = f"MX-{mark['ordinal']:03d}"
        nearby = "".join(speech(by_id[i]) for i in mark["nearbyTranscriptIds"])
        if not nearby:
            nearby = f'<p class="muted">{label("noNearby")}</p>'
        path = href(mark["screenshotPath"])
        html += [
            f"<section><h2>{key}</h2><h3>{label('image')}</h3>",
            f'<a href="{path}"><img src="{path}" alt="{key} {label("image")}"></a>',
            f"<h3>{label('nearby')}</h3>{nearby}</section>",
        ]
    if not marks:
        html.append(f"<section><p>{label('noMarks')}</p></section>")
    html.append(f"<section><h2>{label('transcript')}</h2>")
    html.extend(speech(segment) for segment in segments)
    if not segments:
        html.append(f"<p>{label('noSpeech')}</p>")
    html.append(f"</section><section><h2>{label('originals')}</h2><ul>")
    for recording in recordings:
        html.append(
            f'<li>{escape(recording["id"])} · <a href="{href(recording["path"])}">{label("recording")}</a>'
        )
        if recording.get("audioPath"):
            html.append(f' · <a href="{href(recording["audioPath"])}">{label("track")}</a>')
        html.append("</li>")
    html.append(
        f'</ul><p><a href="./feedback-report.md">{label("openReport")}</a></p></section></main></body></html>'
    )
    return "\n".join(html)


def render_existing_preview(session_directory):
    """Add only a missing HTML sibling to a completed pre-preview session."""
    folder = Path(session_directory).expanduser().resolve()
    value, original_files, recordings = validate_input(folder)
    required = [
        folder / name
        for name in ("feedback-report.md", "metadata.json", "transcript.json", "processing-trace.json")
    ]
    if not all(path.is_file() for path in required):
        fail("incomplete", tr("incomplete"))
    snapshots = stable_files(original_files + required)
    original_hashes = {str(path): sha(path) for path in required}
    metadata = read_json(folder / "metadata.json")
    transcript = read_json(folder / "transcript.json")
    trace = read_json(folder / "processing-trace.json")
    if metadata.get("sessionId") != value["sessionId"]:
        fail("incomplete", tr("noSession"))
    completed_report_root(trace, folder / "feedback-report.md")
    completed = dt.datetime.fromisoformat(trace["completedAt"].replace("Z", "+00:00"))
    if completed.tzinfo is None or completed.timestamp() * 1000 < value["endTime"]:
        fail("incomplete", tr("invalidTime"))
    expected_hashes = trace.get("generatedOutputSHA256", {})
    for name, digest in expected_hashes.items():
        path = local_file(folder, name)
        if sha(path) != digest:
            fail("output_changed", tr("changed"))
    preview = folder / "feedback-preview.html"
    if preview.exists():
        if preview.is_symlink():
            fail("invalid_input", tr("invalidPath"))
        return {
            "ok": True,
            "status": "already_ready",
            "message": tr("previewKept"),
            "report_path": str(folder / "feedback-report.md"),
            "preview_path": str(preview),
        }
    segments = transcript.get("segments", [])
    if not isinstance(segments, list):
        fail("invalid_input", tr("invalidTranscript"))
    by_recording = {recording["id"]: recording for recording in recordings}
    normalized = []
    for entry in segments:
        if (
            not isinstance(entry, dict)
            or not isinstance(entry.get("id"), str)
            or not isinstance(entry.get("text"), str)
            or not finite(entry.get("startTime"))
            or not finite(entry.get("endTime"))
        ):
            fail("invalid_input", tr("invalidTranscript"))
        identifier = entry.get("recordingSegmentId", recordings[0]["id"])
        if identifier not in by_recording:
            fail("invalid_input", tr("invalidTranscript"))
        recording = by_recording[identifier]
        normalized.append(
            {
                **entry,
                "recordingSegmentId": identifier,
                "startSeconds": (entry["startTime"] - recording["audioStartTime"]) / 1000,
                "endSeconds": (entry["endTime"] - recording["audioStartTime"]) / 1000,
                "sessionStartSeconds": (entry["startTime"] - value["startTime"]) / 1000,
                "sessionEndSeconds": (entry["endTime"] - value["startTime"]) / 1000,
            }
        )
    marks = metadata.get("markedIssues", [])
    ids = {entry["id"] for entry in normalized}
    for mark in marks:
        local_file(folder, mark["screenshotPath"])
        if not set(mark.get("nearbyTranscriptIds", [])).issubset(ids):
            fail("invalid_input", tr("invalidTranscript"))
    backups = [{key: item for key, item in recording.items() if key != "media"} for recording in recordings]
    rendered = html_preview(value, normalized, marks, metadata.get("warnings", []), backups)
    if snapshots != {str(path): identity(path) for path in original_files + required}:
        fail("incomplete", tr("incomplete"))
    # This opt-in legacy render is deliberately not added to the old trace.
    # The original report, metadata, transcript, and completion record stay intact.
    atomic(preview, rendered)
    if any(sha(Path(path)) != digest for path, digest in original_hashes.items()):
        fail("incomplete", tr("incomplete"))
    return {
        "ok": True,
        "status": "preview_created",
        "message": tr("previewCreated"),
        "report_path": str(folder / "feedback-report.md"),
        "preview_path": str(preview),
        "mark_count": len(marks),
    }


def completion_message(count, segment_count, replacements, notices):
    if notices:
        return " ".join(tr(key) for key in notices)
    if not segment_count:
        return tr("readyNoSpeech", count)
    return tr("partial") if replacements else tr("ready")


def process_session(args):
    use_locale(args.locale)
    folder = Path(args.session_directory).expanduser().resolve()
    if not folder.is_dir():
        fail("invalid_input", tr("noDirectory"))
    lock_path = folder / ".unified-processing.lock"
    if lock_path.is_symlink():
        fail("invalid_input", tr("invalidPath"))
    with lock_path.open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            fail("busy", tr("busy"))
        value, files, recordings = validate_input(folder)
        snapshots = stable_files(files)
        # Re-read once stability is established; do not bind old mark data to new files.
        fresh, fresh_files, fresh_recordings = validate_input(folder)
        if (
            value != fresh
            or recordings != fresh_recordings
            or snapshots != {str(p): identity(p) for p in fresh_files}
        ):
            fail("incomplete", tr("incomplete"))
        fingerprint = input_fingerprint(folder, files, snapshots)
        report_path, trace_path = folder / "feedback-report.md", folder / "processing-trace.json"
        if trace_path.exists():
            old = read_json(trace_path)
            original_root = completed_report_root(old, report_path)
            version = old.get("unifiedInputFingerprintVersion", 1)
            expected_fingerprint = (
                input_fingerprint(folder, files, snapshots, legacy_root=original_root)
                if version == 1
                else fingerprint
                if version == 2
                else None
            )
            if (
                expected_fingerprint is not None
                and old.get("unifiedInputFingerprint") == expected_fingerprint
            ):
                hashes = old.get("generatedOutputSHA256", {})
                if hashes and all(
                    (folder / name).is_file() and sha(folder / name) == digest
                    for name, digest in hashes.items()
                ):
                    saved = read_json(folder / "metadata.json")
                    count = len(saved.get("markedIssues", []))
                    segment_count = old.get("providedTranscriptSegments", 0)
                    notices = saved.get("processingNotices", [])
                    repaired = saved.get("transcriptionEncodingReplacements", 0) > 0
                    message = completion_message(count, segment_count, repaired, notices)
                    return {
                        "ok": True,
                        "status": "already_ready"
                        if segment_count and not repaired and not notices
                        else "ready_with_warnings",
                        "report_path": str(report_path),
                        "message": message,
                        "mark_count": count,
                        "preview_path": str(folder / "feedback-preview.html")
                        if (folder / "feedback-preview.html").is_file()
                        else None,
                        "recording_segments": len(saved.get("recordingSegments", [{}])),
                        "transcript_segments": segment_count,
                        "warnings": saved.get("warnings", []),
                    }
                fail("output_changed", tr("changed"))
            fail("input_changed", tr("changed"))
        started = time.monotonic()
        progress(folder, "processing", tr("preparing"))
        if (folder / "processing").is_symlink():
            fail("invalid_input", tr("invalidPath"))
        work = folder / "processing" / uuid.uuid4().hex
        work.mkdir(parents=True, mode=0o700)
        ffmpeg = executable("ffmpeg", args.ffmpeg)
        whisper = executable("whisper-cli", args.whisper_binary)
        model = Path(args.model).expanduser() if args.model else None
        can_transcribe = whisper and model and model.is_file() and model.stat().st_size >= 1024
        warnings = [*value.get("recordingWarnings", [])]
        notices = []
        if not can_transcribe:
            notices.append("setup")
        if value.get("timingBasis"):
            warnings.append(tr("timing", value["timingBasis"]))
        segments, processed_recordings, suppressed, audio_bytes, outside_segments = [], [], 0, 0, 0
        encoding_replacements, corrupt_segments = 0, 0
        transcriber_used = False
        for index, recording in enumerate(recordings, 1):
            segment_work = work if len(recordings) == 1 else work / f"part-{index:03d}"
            segment_work.mkdir(exist_ok=True, mode=0o700)
            wav_path, log = segment_work / "microphone.wav", segment_work / "processing.log"
            progress(folder, "processing", tr("processing", index, len(recordings)))
            record = {key: item for key, item in recording.items() if key != "media"}
            record["transcriptSegmentIds"] = []
            processed_recordings.append(record)
            # Without FFmpeg or a microphone track, preserve the original media
            # and annotations. Never invent an empty audio file or a timeline.
            try:
                if not ffmpeg:
                    fail("dependency_missing", tr("noAudio"))
                normalize_audio(ffmpeg, recording["media"], wav_path, log)
                duration, active = waveform_activity(wav_path)
            except (BridgeError, wave.Error, EOFError) as exc:
                if isinstance(exc, BridgeError) and exc.status not in (
                    "processing_failed",
                    "dependency_missing",
                ):
                    raise
                if "noAudio" not in notices:
                    notices.append("noAudio")
                continue
            record["audioPath"] = str(wav_path.relative_to(folder))
            record["audioDurationSeconds"] = duration
            audio_bytes += wav_path.stat().st_size
            local_segments = []
            if active and can_transcribe:
                progress(folder, "transcribing", tr("transcribing", index, len(recordings)))
                output = segment_work / "whisper-raw"
                command = [
                    whisper,
                    "-m",
                    str(model),
                    "-f",
                    str(wav_path),
                    "-l",
                    args.speech_language,
                    "-t",
                    "4",
                    "-mc",
                    "0",
                    "-nf",
                    "-oj",
                    "-of",
                    str(output),
                ]
                transcriber_used = True
                try:
                    transcribe(command, log, segment_work, args.cpu_only)
                except BridgeError as exc:
                    if exc.status != "processing_failed":
                        raise
                    if "transcriptionFailed" not in notices:
                        notices.append("transcriptionFailed")
                    continue
                raw, replacements, discarded = read_whisper_json(output.with_suffix(".json"))
                encoding_replacements += replacements
                corrupt_segments += discarded
                if replacements:
                    warnings.append(tr("encoding", index, discarded))
                local_segments, local_suppressed = parse_transcript(
                    raw, duration, active, recording["audioStartTime"]
                )
                suppressed += local_suppressed
                detected = raw.get("result", {})
                if isinstance(detected, dict) and isinstance(detected.get("language"), str):
                    record["language"] = detected["language"]
            elif not active:
                warnings.append(tr("quiet", recording["id"]))
            recording_transcript_ids = record["transcriptSegmentIds"]

            for segment in local_segments:
                if "recordingSegments" in value:
                    # Never let decoder rounding or a late final packet place
                    # text into the wall-clock gap while capture was paused.
                    if (
                        segment["endTime"] <= recording["startTime"]
                        or segment["startTime"] >= recording["endTime"]
                    ):
                        outside_segments += 1
                        continue
                    segment["startTime"] = max(segment["startTime"], recording["startTime"])
                    segment["endTime"] = min(segment["endTime"], recording["endTime"])
                    segment["startSeconds"] = (segment["startTime"] - recording["audioStartTime"]) / 1000
                    segment["endSeconds"] = (segment["endTime"] - recording["audioStartTime"]) / 1000
                segment.update(
                    {
                        "id": f"T-{len(segments) + 1:03d}",
                        "recordingSegmentId": recording["id"],
                        "sessionStartSeconds": (segment["startTime"] - value["startTime"]) / 1000,
                        "sessionEndSeconds": (segment["endTime"] - value["startTime"]) / 1000,
                    }
                )
                segments.append(segment)
                recording_transcript_ids.append(segment["id"])
            audio_end = recording["audioStartTime"] + duration * 1000
            difference = (recording["endTime"] - audio_end) / 1000
            if abs(difference) > 2:
                warnings.append(tr("mismatch", recording["id"], f"{difference:.2f}"))
        if suppressed:
            warnings.append(tr("suppressed", suppressed))
        if outside_segments:
            warnings.append(tr("outside", outside_segments))
        warnings.extend(tr(key) for key in notices)
        if segments:
            warnings.append(tr("caution"))

        marked = match_marks(value["marks"], segments)
        text = markdown(value, segments, marked, warnings, processed_recordings)
        metadata = {
            "sessionId": value["sessionId"],
            "startTime": value["startTime"],
            "endTime": value["endTime"],
            "duration": value["endTime"] - value["startTime"],
            "itemCount": len(marked),
            "screenshotCount": len(marked),
            "locale": LOCALE,
            "speechLanguage": args.speech_language,
            "processingNotices": notices,
            "source": value.get("source", {}),
            "environment": {"os": "darwin", "version": "unified-1"},
            "markedIssues": marked,
            "captureContexts": [],
            "audioStartTime": value["audioStartTime"],
            "captureMethod": "native-direct-mark-images",
            "unifiedSchema": SCHEMA,
            "recordingSegments": processed_recordings,
            "activeRecordingDuration": sum(r["endTime"] - r["startTime"] for r in recordings),
            "transcriptPath": "transcript.json",
            "warnings": warnings,
            "transcriptionEncodingReplacements": encoding_replacements,
            "discardedCorruptTranscriptSegments": corrupt_segments,
        }
        progress(folder, "saving", tr("saving"))
        if snapshots != {str(p): identity(p) for p in files}:
            fail("incomplete", tr("incomplete"))
        atomic(report_path, text)
        atomic(
            folder / "feedback-preview.html",
            html_preview(value, segments, marked, warnings, processed_recordings),
        )
        json_write(folder / "metadata.json", metadata)
        json_write(
            folder / "transcript.json",
            {
                "schema": SCHEMA,
                "audioStartTime": value["audioStartTime"],
                "recordingSegments": processed_recordings,
                "segments": segments,
                "suppressedSilentSegments": suppressed,
                "discardedOutsideRecordingSegments": outside_segments,
                "transcriptionEncodingReplacements": encoding_replacements,
                "discardedCorruptTranscriptSegments": corrupt_segments,
                "warnings": warnings,
            },
        )
        generated = {
            name: sha(folder / name)
            for name in ("feedback-report.md", "feedback-preview.html", "metadata.json", "transcript.json")
        }
        trace = {
            "reportPath": str(report_path),
            "totalMs": int((time.monotonic() - started) * 1000),
            "completedAt": dt.datetime.now(dt.timezone.utc).isoformat(),
            "actualProvider": "unified-local-whisper" if transcriber_used else "none",
            "requestedProvider": "unified-local-whisper",
            "aiEnhanced": False,
            "providedTranscriptSegments": len(segments),
            "postProcessSegments": len(segments),
            "audioBytes": audio_bytes,
            "recordingSegmentCount": len(recordings),
            "extractedFrames": len(marked),
            "transcriptionEncodingReplacements": encoding_replacements,
            "discardedCorruptTranscriptSegments": corrupt_segments,
            "unifiedInputFingerprint": fingerprint,
            "unifiedInputFingerprintVersion": 2,
            "generatedOutputSHA256": generated,
        }
        if not segments:
            trace["transcriptionFailure"] = {"message": tr("noSpeech")}
        json_write(trace_path, trace)
        status = (
            "ready" if segments and not encoding_replacements and not notices else "ready_with_warnings"
        )
        message = completion_message(len(marked), len(segments), encoding_replacements, notices)
        progress(
            folder,
            "complete",
            message,
            report_path=str(report_path),
            status=status,
            mark_count=len(marked),
            transcript_segments=len(segments),
        )
        return {
            "ok": True,
            "status": status,
            "report_path": str(report_path),
            "message": message,
            "preview_path": str(folder / "feedback-preview.html"),
            "mark_count": len(marked),
            "transcript_segments": len(segments),
            "recording_segments": len(recordings),
            "warnings": warnings,
        }


def parse_args(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("session_directory")
    parser.add_argument(
        "--render-existing-preview",
        action="store_true",
        help="Only add HTML beside an already completed legacy report; never retranscribe",
    )
    parser.add_argument("--config", help="Runtime paths JSON; relative paths resolve beside this file")
    parser.add_argument("--ffmpeg")
    parser.add_argument("--whisper-binary")
    parser.add_argument("--model")
    parser.add_argument("--cpu-only", action="store_true", help="Disable GPU acceleration in whisper-cli")
    parser.add_argument("--locale", default="en", help="Report and status language, e.g. fr or zh-Hans")
    parser.add_argument(
        "--speech-language",
        default="auto",
        choices=SPEECH_LANGUAGES,
        help="Spoken language for whisper-cli, independent of the report language",
    )
    args = parser.parse_args(argv)
    use_locale(args.locale)
    config_path = Path(args.config).expanduser().resolve() if args.config else HERE / "runtime-config.json"
    config = {}
    if config_path.exists():
        config = read_json(config_path)
    elif args.config:
        fail("dependency_missing", tr("config"))
    for attribute, key in (
        ("ffmpeg", "ffmpeg"),
        ("whisper_binary", "whisperBinary"),
        ("model", "whisperModel"),
    ):
        if getattr(args, attribute):
            continue
        chosen = config.get(key)
        if chosen is not None and chosen != "":
            if not isinstance(chosen, str) or not chosen:
                fail("invalid_input", tr("config"))
            path = Path(chosen).expanduser()
            if not path.is_absolute():
                path = config_path.parent / path
            setattr(args, attribute, str(path.resolve()))
    return args


def main():
    args = None
    try:
        args = parse_args()
        result, code = (
            (
                render_existing_preview(args.session_directory)
                if args.render_existing_preview
                else process_session(args)
            ),
            0,
        )
    except BridgeError as exc:
        result, code = {"ok": False, "status": exc.status, "message": exc.message}, 2
    except (OSError, ValueError, KeyError, TypeError, wave.Error) as exc:
        result, code = (
            {
                "ok": False,
                "status": "processing_failed",
                "message": tr("failed"),
                "detail": type(exc).__name__,
            },
            2,
        )
    if (
        not result["ok"]
        and args is not None
        and result["status"] != "busy"
        and not args.render_existing_preview
    ):
        folder = Path(args.session_directory).expanduser()
        if folder.is_dir():
            try:
                progress(folder, "error", result["message"], status=result["status"])
            except (OSError, BridgeError):
                pass
    print(json.dumps(result, ensure_ascii=False))
    return code


if __name__ == "__main__":
    sys.exit(main())
