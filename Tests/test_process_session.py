"""Offline recording, localization, timeline and report tests using synthetic inputs."""

import json
import math
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import time
import unittest
import wave
import zlib
from html import escape
from html.parser import HTMLParser
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Sources"))
import process_session as bridge

FFMPEG = shutil.which("ffmpeg")
requires_ffmpeg = unittest.skipUnless(FFMPEG, "Install FFmpeg to test the media pipeline")


def single_pixel_png():
    """An original, correctly checksummed 1×1 RGB screenshot fixture."""

    def chunk(kind, content):
        return (
            struct.pack(">I", len(content)) + kind + content + struct.pack(">I", zlib.crc32(kind + content))
        )

    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", struct.pack(">IIBBBBB", 1, 1, 8, 2, 0, 0, 0))
        + chunk(b"IDAT", zlib.compress(b"\0\x2b\x66\xc9"))
        + chunk(b"IEND", b"")
    )


PNG = single_pixel_png()


class UnifiedBridgeTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="unified-bridge-test-")
        self.folder = Path(self.temp.name).resolve()
        self.model = self.folder / "fixture-model.bin"
        self.model.write_bytes(b"x" * 2048)
        bridge.use_locale("en")
        self.now = int(time.time() * 1000) - 60000
        self.value = {
            "schema": bridge.SCHEMA,
            "state": "stopped",
            "sessionId": "synthetic",
            "startTime": self.now,
            "endTime": self.now + 2000,
            "audioStartTime": self.now,
            "source": {"id": "synthetic-screen", "name": "合成测试屏幕"},
            "audioPath": "microphone.wav",
            "timingBasis": "recordingOutputDidStartRecording",
            "marks": [
                {
                    "id": "m1",
                    "recordedAt": self.now + 1000,
                    "commentStartTime": self.now,
                    "commentEndTime": self.now + 2000,
                    "screenshotPath": "marks/mark-001.png",
                }
            ],
        }
        (self.folder / "marks").mkdir()
        (self.folder / "marks/mark-001.png").write_bytes(PNG)
        with wave.open(str(self.folder / "microphone.wav"), "wb") as wav:
            wav.setnchannels(1)
            wav.setsampwidth(2)
            wav.setframerate(16000)
            wav.writeframes(b"\0\0" * 32000)
        self.save()

    def tearDown(self):
        self.temp.cleanup()

    def save(self):
        (self.folder / "session-input.json").write_text(json.dumps(self.value))
        for file in self.folder.rglob("*"):
            os.utime(file, (time.time() - 10, time.time() - 10))

    def execute(self, *options):
        return bridge.process_session(
            bridge.parse_args(
                [str(self.folder), "--locale", "zh-Hans", "--model", str(self.model), *options]
            )
        )

    def assert_failure(self, status, *options):
        with self.assertRaises(bridge.BridgeError) as caught:
            self.execute(*options)
        self.assertEqual(caught.exception.status, status)
        self.assertFalse((self.folder / "processing-trace.json").exists())

    @requires_ffmpeg
    def test_silence_is_reported_without_invented_text(self):
        result = self.execute("--whisper-binary", "/usr/bin/false")
        self.assertEqual(result["status"], "ready_with_warnings")
        self.assertIn("未识别到口述", result["message"])
        self.assertEqual(result["transcript_segments"], 0)
        raw = json.loads((self.folder / "transcript.json").read_text())
        self.assertEqual(raw["segments"], [])
        trace = json.loads((self.folder / "processing-trace.json").read_text())
        self.assertIn("transcriptionFailure", trace)
        self.assertTrue((self.folder / "marks/mark-001.png").exists())

    def test_still_recording_does_not_publish_report(self):
        self.value["state"] = "recording"
        self.save()
        self.assert_failure("incomplete")

    def test_paused_session_cannot_publish_or_read_old_complete_output(self):
        self.execute()
        self.value["state"] = "paused"
        self.save()
        with self.assertRaises(bridge.BridgeError) as caught:
            self.execute()
        self.assertEqual(caught.exception.status, "incomplete")

    def test_missing_mark_does_not_silently_drop_evidence(self):
        (self.folder / "marks/mark-001.png").unlink()
        self.assert_failure("incomplete")

    def test_outside_mark_path_is_rejected(self):
        self.value["marks"][0]["screenshotPath"] = "../outside.png"
        self.save()
        self.assert_failure("invalid_input")

    def test_invalid_mark_time_is_rejected(self):
        self.value["marks"][0]["recordedAt"] = self.now + 100000
        self.save()
        self.assert_failure("invalid_input")

    def test_duplicate_mark_ids_are_rejected(self):
        self.value["marks"].append(dict(self.value["marks"][0]))
        self.save()
        self.assert_failure("invalid_input")

    def test_completed_report_is_idempotent(self):
        self.execute()
        path = self.folder / "processing-trace.json"
        before = (path.stat().st_mtime_ns, bridge.sha(path))
        self.assertEqual(self.execute()["status"], "ready_with_warnings")
        self.assertEqual(before, (path.stat().st_mtime_ns, bridge.sha(path)))

    def test_recording_warnings_reach_reports_and_escape_html(self):
        warnings = [
            "录制从系统菜单结束；已保存先前资料。",
            '最后一处 <script>alert("test")</script> & 圈画未另存截图。',
        ]
        self.value["recordingWarnings"] = warnings
        self.save()
        originals = {str(p): bridge.sha(p) for p in self.folder.rglob("*") if p.is_file()}
        result = self.execute("--whisper-binary", "/missing/not-needed-on-silence")
        self.assertEqual(result["warnings"][: len(warnings)], warnings)
        report = (self.folder / "feedback-report.md").read_text()
        for warning in warnings:
            self.assertIn(bridge.md_text(warning), report)
        for name in ("metadata.json", "transcript.json"):
            self.assertEqual(
                json.loads((self.folder / name).read_text())["warnings"][: len(warnings)], warnings
            )

        class Parser(HTMLParser):
            def __init__(self):
                super().__init__()
                self.tags = []
                self.data = []

            def handle_starttag(self, tag, attrs):
                self.tags.append(tag)

            def handle_data(self, data):
                self.data.append(data)

        parsed = Parser()
        parsed.feed((self.folder / "feedback-preview.html").read_text())
        self.assertNotIn("script", parsed.tags)
        for warning in warnings:
            self.assertIn(warning, "".join(parsed.data))
        self.assertEqual(originals, {p: bridge.sha(p) for p in originals})

    def test_recording_warnings_validate_type_count_and_length(self):
        invalid = [None, "not a list", {}, [1], [None], [[]], [""], ["  "], ["x" * 1001], ["x"] * 21]
        for supplied in invalid:
            with self.subTest(value=repr(supplied)[:80]):
                self.value["recordingWarnings"] = supplied
                self.save()
                with self.assertRaises(bridge.BridgeError) as caught:
                    bridge.validate_input(self.folder)
                self.assertEqual(caught.exception.status, "invalid_input")
        for supplied in ([], ["x" * 1000] * 20):
            self.value["recordingWarnings"] = supplied
            self.save()
            self.assertEqual(bridge.validate_input(self.folder)[0]["recordingWarnings"], supplied)
        self.assertFalse((self.folder / "feedback-report.md").exists())

    def test_completed_recording_warning_report_is_not_rewritten(self):
        self.value["recordingWarnings"] = ["系统菜单结束了这次录制。"]
        self.save()
        self.execute()
        names = (
            "feedback-report.md",
            "feedback-preview.html",
            "metadata.json",
            "transcript.json",
            "processing-trace.json",
        )
        before = {
            name: (bridge.sha(self.folder / name), (self.folder / name).stat().st_mtime_ns)
            for name in names
        }
        result = self.execute()
        self.assertIn(self.value["recordingWarnings"][0], result["warnings"])
        self.assertEqual(
            before,
            {
                name: (bridge.sha(self.folder / name), (self.folder / name).stat().st_mtime_ns)
                for name in names
            },
        )
        self.value["recordingWarnings"].append("后来添加的提示不能覆盖已完成的报告。")
        self.save()
        with self.assertRaises(bridge.BridgeError) as caught:
            self.execute()
        self.assertEqual(caught.exception.status, "input_changed")
        self.assertEqual(
            {name: digest for name, (digest, _) in before.items()},
            {name: bridge.sha(self.folder / name) for name in names},
        )

    def migrated_session(self, root, legacy):
        original = root / "original"
        moved = root / "external"
        shutil.copytree(self.folder, original)
        bridge.process_session(bridge.parse_args([str(original)]))
        trace_path = original / "processing-trace.json"
        if legacy:
            trace = json.loads(trace_path.read_text())
            _, files, _ = bridge.validate_input(original)
            trace["unifiedInputFingerprint"] = bridge.input_fingerprint(
                original, files, {str(p): bridge.identity(p) for p in files}, legacy_root=original
            )
            trace.pop("unifiedInputFingerprintVersion")
            trace_path.write_text(json.dumps(trace))
        before = {str(p.relative_to(original)): bridge.sha(p) for p in original.rglob("*") if p.is_file()}
        original.rename(moved)
        original.symlink_to(moved, target_is_directory=True)
        return original, moved, before

    def test_legacy_report_retry_survives_verified_move_with_old_path_alias(self):
        with tempfile.TemporaryDirectory(prefix="migrated-feedback-", dir=self.folder.parent) as temp:
            original, moved, before = self.migrated_session(Path(temp), legacy=True)
            result = bridge.process_session(bridge.parse_args([str(moved)]))
            self.assertEqual(result["status"], "ready_with_warnings")
            self.assertEqual(result["report_path"], str(moved / "feedback-report.md"))
            self.assertEqual(
                before, {str(p.relative_to(moved)): bridge.sha(p) for p in moved.rglob("*") if p.is_file()}
            )
            self.assertEqual(bridge.render_existing_preview(original)["status"], "already_ready")
            (moved / "microphone.wav").write_bytes((moved / "microphone.wav").read_bytes() + b"changed")
            with self.assertRaises(bridge.BridgeError) as caught:
                bridge.process_session(bridge.parse_args([str(moved)]))
            self.assertEqual(caught.exception.status, "input_changed")

    def test_new_report_relative_fingerprint_survives_old_path_alias(self):
        with tempfile.TemporaryDirectory(prefix="migrated-feedback-", dir=self.folder.parent) as temp:
            original, moved, before = self.migrated_session(Path(temp), legacy=False)
            trace = json.loads((moved / "processing-trace.json").read_text())
            self.assertEqual(trace["unifiedInputFingerprintVersion"], 2)
            self.assertEqual(
                bridge.process_session(bridge.parse_args([str(original)]))["status"], "ready_with_warnings"
            )
            self.assertEqual(
                before, {str(p.relative_to(moved)): bridge.sha(p) for p in moved.rglob("*") if p.is_file()}
            )
            original.unlink()
            with self.assertRaises(bridge.BridgeError) as caught:
                bridge.process_session(bridge.parse_args([str(moved)]))
            self.assertEqual(caught.exception.status, "incomplete")

    def test_subprocess_temporary_output_stays_inside_session(self):
        log = self.folder / "temporary-test.log"
        bridge.run([sys.executable, "-c", "import tempfile; print(tempfile.mkstemp()[1])"], log)
        temporary = Path(log.read_text().strip())
        self.assertTrue(temporary.is_file())
        self.assertEqual(temporary.parent, self.folder / "temporary")

    def test_user_edited_report_is_not_overwritten(self):
        self.execute()
        path = self.folder / "feedback-report.md"
        path.write_text("user-edited report")
        with self.assertRaises(bridge.BridgeError) as caught:
            self.execute()
        self.assertEqual(caught.exception.status, "output_changed")
        self.assertEqual(path.read_text(), "user-edited report")

    def test_preview_is_committed_and_protected_with_report(self):
        result = self.execute()
        preview = Path(result["preview_path"])
        self.assertTrue(preview.is_file())
        trace = json.loads((self.folder / "processing-trace.json").read_text())
        self.assertEqual(trace["generatedOutputSHA256"]["feedback-preview.html"], bridge.sha(preview))
        preview.write_text("locally edited preview")
        with self.assertRaises(bridge.BridgeError) as caught:
            self.execute()
        self.assertEqual(caught.exception.status, "output_changed")
        self.assertEqual(preview.read_text(), "locally edited preview")

    def test_existing_legacy_preview_adds_only_html_without_reprocessing(self):
        self.execute()
        (self.folder / "feedback-preview.html").unlink()
        transcript_path = self.folder / "transcript.json"
        transcript = json.loads(transcript_path.read_text())
        transcript.pop("recordingSegments", None)
        transcript["segments"] = [
            {
                "id": "T-001",
                "text": "把这行文字放大。",
                "startTime": self.now,
                "endTime": self.now + 1000,
                "startSeconds": 0,
                "endSeconds": 1,
            }
        ]
        transcript_path.write_text(json.dumps(transcript))
        metadata_path = self.folder / "metadata.json"
        metadata = json.loads(metadata_path.read_text())
        metadata.pop("recordingSegments", None)
        metadata["markedIssues"][0]["nearbyTranscriptIds"] = ["T-001"]
        metadata_path.write_text(json.dumps(metadata))
        trace_path = self.folder / "processing-trace.json"
        trace = json.loads(trace_path.read_text())
        trace["generatedOutputSHA256"] = {
            name: bridge.sha(self.folder / name)
            for name in ("feedback-report.md", "metadata.json", "transcript.json")
        }
        trace_path.write_text(json.dumps(trace))
        for p in self.folder.rglob("*"):
            os.utime(p, (time.time() - 10, time.time() - 10))
        originals = {str(p): bridge.sha(p) for p in self.folder.rglob("*") if p.is_file()}
        result = bridge.render_existing_preview(self.folder)
        self.assertEqual(result["status"], "preview_created")
        self.assertIn("把这行文字放大", Path(result["preview_path"]).read_text())
        self.assertEqual(originals, {p: bridge.sha(p) for p in originals})
        after = {str(p) for p in self.folder.rglob("*") if p.is_file()}
        self.assertEqual(after - set(originals), {str(self.folder / "feedback-preview.html")})
        preview_hash = bridge.sha(result["preview_path"])
        self.assertEqual(bridge.render_existing_preview(self.folder)["status"], "already_ready")
        self.assertEqual(preview_hash, bridge.sha(result["preview_path"]))

    def test_preview_does_not_execute_transcript_or_attribute_markup(self):
        hostile = '<script>alert(1)</script><img src=x onerror=alert(2)> & "quoted"'
        segment = {
            "id": "T-001",
            "text": hostile,
            "recordingSegmentId": "R-001",
            "startSeconds": 0,
            "endSeconds": 1,
            "sessionStartSeconds": 0,
            "sessionEndSeconds": 1,
        }
        mark = {**self.value["marks"][0], "ordinal": 1, "nearbyTranscriptIds": ["T-001"]}
        recording = {"id": "R-001", "path": 'recordings/clip "a".mp4', "audioPath": "processing/audio.wav"}
        rendered = bridge.html_preview(self.value, [segment], [mark], [hostile], [recording])

        class Parser(HTMLParser):
            def __init__(self):
                super().__init__()
                self.tags = []
                self.data = []

            def handle_starttag(self, tag, attrs):
                self.tags.append((tag, dict(attrs)))

            def handle_data(self, data):
                self.data.append(data)

        parsed = Parser()
        parsed.feed(rendered)
        self.assertNotIn("script", [tag for tag, _ in parsed.tags])
        self.assertEqual(sum(tag == "img" for tag, _ in parsed.tags), 1)
        self.assertFalse(any(key.startswith("on") for _, attrs in parsed.tags for key in attrs))
        self.assertIn(hostile, "".join(parsed.data))
        self.assertTrue(
            all(
                not attrs.get("href", "").startswith(("http:", "https:", "javascript:"))
                for _, attrs in parsed.tags
            )
        )

    def test_temporal_candidates_preserve_ids_and_do_not_invent_tasks(self):
        entries = [
            {
                "id": "T-001",
                "startTime": self.now + 500,
                "endTime": self.now + 1000,
                "text": "只是测试没有修改要求",
            },
            {"id": "T-002", "startTime": self.now + 20000, "endTime": self.now + 21000, "text": "other"},
        ]
        marked = bridge.match_marks(self.value["marks"], entries)
        self.assertEqual(marked[0]["nearbyTranscriptIds"], ["T-001"])
        self.assertEqual(marked[0]["comment"], "只是测试没有修改要求")
        self.assertNotIn("action", marked[0])

    def test_silent_hallucination_is_suppressed_with_original_offsets_preserved(self):
        raw = {
            "transcription": [
                {"offsets": {"from": 0, "to": 1000}, "text": "字幕由某某提供"},
                {"offsets": {"from": 1000, "to": 2000}, "text": "请把按钮改成蓝色"},
            ]
        }
        segments, count = bridge.parse_transcript(raw, 2, [(1.1, 1.8)], self.now)
        self.assertEqual(count, 1)
        self.assertEqual(len(segments), 1)
        self.assertEqual(segments[0]["startTime"], self.now + 1000)
        self.assertEqual(segments[0]["text"], "请把按钮改成蓝色")

    @requires_ffmpeg
    def test_mp4_microphone_audio_is_extracted(self):
        media = self.folder / "screen-recording.mp4"
        subprocess.run(
            [
                FFMPEG,
                "-v",
                "error",
                "-f",
                "lavfi",
                "-i",
                "color=c=blue:s=64x64:d=2",
                "-i",
                str(self.folder / "microphone.wav"),
                "-c:v",
                "mpeg4",
                "-pix_fmt",
                "yuv420p",
                "-c:a",
                "aac",
                "-shortest",
                str(media),
            ],
            check=True,
        )
        (self.folder / "microphone.wav").unlink()
        self.value.pop("audioPath")
        self.save()
        self.assertEqual(self.execute()["status"], "ready_with_warnings")
        self.assertTrue(list(self.folder.glob("processing/*/microphone.wav")))

    @requires_ffmpeg
    def test_delayed_mp4_audio_keeps_recording_timeline(self):
        media = self.folder / "delayed.mp4"
        subprocess.run(
            [
                FFMPEG,
                "-v",
                "error",
                "-f",
                "lavfi",
                "-i",
                "color=c=blue:s=64x64:r=10:d=6",
                "-itsoffset",
                "3",
                "-f",
                "lavfi",
                "-i",
                "sine=frequency=440:sample_rate=16000:duration=3",
                "-c:v",
                "mpeg4",
                "-pix_fmt",
                "yuv420p",
                "-c:a",
                "aac",
                str(media),
            ],
            check=True,
        )
        wav = self.folder / "delayed.wav"
        bridge.normalize_audio(FFMPEG, media, wav, self.folder / "delayed.log")
        duration, active = bridge.waveform_activity(wav)
        self.assertGreater(duration, 5.9)
        self.assertLess(duration, 6.2)
        self.assertGreaterEqual(active[0][0], 2.9)
        self.assertLessEqual(active[0][0], 3.1)

    @requires_ffmpeg
    def test_transcriber_exit_zero_without_output_is_not_success(self):
        with wave.open(str(self.folder / "microphone.wav"), "wb") as wav:
            wav.setnchannels(1)
            wav.setsampwidth(2)
            wav.setframerate(16000)
            wav.writeframes(
                b"".join(
                    struct.pack("<h", int(6000 * math.sin(i * 2 * math.pi * 440 / 16000)))
                    for i in range(32000)
                )
            )
        self.save()
        result = subprocess.run(
            [
                sys.executable,
                str(Path(bridge.__file__)),
                str(self.folder),
                "--whisper-binary",
                "/usr/bin/true",
                "--model",
                str(self.model),
            ],
            check=False,
            capture_output=True,
            text=True,
        )
        payload = json.loads(result.stdout)
        self.assertEqual(result.returncode, 2)
        self.assertFalse(payload["ok"])
        self.assertFalse((self.folder / "processing-trace.json").exists())
        self.assertTrue((self.folder / "microphone.wav").exists())

    def whisper_bytes_fixture(self, payload):
        # Exercise the real ffmpeg/waveform/output pipeline without depending
        # on a probabilistic decoder repeating this corrupt-token failure.
        with wave.open(str(self.folder / "microphone.wav"), "wb") as wav:
            wav.setnchannels(1)
            wav.setsampwidth(2)
            wav.setframerate(16000)
            wav.writeframes(
                b"".join(
                    struct.pack("<h", int(6000 * math.sin(i * 2 * math.pi * 440 / 16000)))
                    for i in range(32000)
                )
            )
        binary = self.folder / "fixture-whisper"
        binary.write_text(
            "#!"
            + sys.executable
            + "\nimport pathlib,sys\n"
            + 'pathlib.Path("language.txt").write_text(sys.argv[sys.argv.index("-l")+1])\n'
            + 'out=pathlib.Path(sys.argv[sys.argv.index("-of")+1]+".json")\n'
            + "payload="
            + repr(payload)
            + "\n"
            + "out.write_bytes(payload[out.parent.name] if isinstance(payload,dict) else payload)\n"
        )
        binary.chmod(0o700)
        self.save()
        return str(binary)

    @requires_ffmpeg
    def test_whisper_truncated_utf8_keeps_valid_speech_and_warns(self):
        # A repeated UTF-8 token can end partway through a codepoint.
        payload = (
            b'{"transcription":[{"offsets":{"from":0,"to":900},"text":"'
            + "请把按钮改成蓝色".encode()
            + b'"},{"offsets":{"from":1000,"to":2000},"text":"'
            + "装".encode() * 8
            + b'\xe8\xa3"}]}'
        )
        binary = self.whisper_bytes_fixture(payload)
        originals = {
            str(p): bridge.sha(p)
            for p in [
                self.folder / "microphone.wav",
                self.folder / "session-input.json",
                self.folder / "marks/mark-001.png",
            ]
        }
        result = self.execute("--whisper-binary", binary)
        self.assertEqual(result["status"], "ready_with_warnings")
        self.assertIn("部分口述未能正常转写", result["message"])
        self.assertTrue(any("略过 1 段" in warning for warning in result["warnings"]))
        transcript = json.loads((self.folder / "transcript.json").read_text())
        self.assertEqual([s["text"] for s in transcript["segments"]], ["请把按钮改成蓝色"])
        self.assertEqual(transcript["segments"][0]["startTime"], self.now)
        self.assertEqual(transcript["transcriptionEncodingReplacements"], 1)
        self.assertEqual(transcript["discardedCorruptTranscriptSegments"], 1)
        self.assertEqual(next(self.folder.glob("processing/*/whisper-raw.json")).read_bytes(), payload)
        self.assertEqual(originals, {p: bridge.sha(p) for p in originals})
        repeated = self.execute("--whisper-binary", binary)
        self.assertEqual(repeated["status"], "ready_with_warnings")
        self.assertIn("部分口述未能正常转写", repeated["message"])
        self.assertEqual(repeated["warnings"], result["warnings"])

    @requires_ffmpeg
    def test_corrupt_only_whisper_text_does_not_become_an_instruction(self):
        payload = b'{"transcription":[{"offsets":{"from":0,"to":2000},"text":"\xe8\xa3"}]}'
        result = self.execute("--whisper-binary", self.whisper_bytes_fixture(payload))
        self.assertEqual(result["status"], "ready_with_warnings")
        self.assertEqual(result["transcript_segments"], 0)
        self.assertIn("未识别到口述", result["message"])
        metadata = json.loads((self.folder / "metadata.json").read_text())
        self.assertEqual(metadata["markedIssues"][0]["comment"], "")
        self.assertEqual(metadata["markedIssues"][0]["transcriptionStatus"], "unavailable")

    @requires_ffmpeg
    def test_malformed_whisper_json_remains_failure_after_encoding_repair(self):
        binary = self.whisper_bytes_fixture(b'{"transcription":[{"text":"\xe8\xa3"}')
        with self.assertRaises(bridge.BridgeError) as caught:
            self.execute("--whisper-binary", binary)
        self.assertEqual(caught.exception.status, "processing_failed")
        self.assertIn(bridge.tr("invalidTranscript"), caught.exception.message)
        self.assertFalse((self.folder / "processing-trace.json").exists())
        self.assertFalse((self.folder / "feedback-report.md").exists())

    def test_session_json_invalid_utf8_is_never_repaired(self):
        source = self.folder / "session-input.json"
        source.write_bytes(json.dumps(self.value).encode()[:-1] + b',"note":"\xe8\xa3"}')
        with self.assertRaises(UnicodeDecodeError):
            self.execute()
        self.assertFalse((self.folder / "processing-trace.json").exists())

    def test_runtime_config_paths_are_relative_to_config_location(self):
        config = self.folder / "runtime-config.json"
        config.write_text(
            json.dumps(
                {
                    "whisperBinary": "binaries/main",
                    "whisperModel": "models/ggml.bin",
                    "ffmpeg": "binaries/ffmpeg",
                }
            )
        )
        args = bridge.parse_args([str(self.folder), "--config", str(config)])
        self.assertEqual(args.whisper_binary, str(self.folder / "binaries/main"))
        self.assertEqual(args.model, str(self.folder / "models/ggml.bin"))
        overridden = bridge.parse_args(
            [str(self.folder), "--config", str(config), "--model", "/explicit/model.bin"]
        )
        self.assertEqual(overridden.model, "/explicit/model.bin")

    def test_locale_catalogs_and_generated_reports(self):
        import string

        def variables(text):
            return sorted(k for _, k, _, _ in string.Formatter().parse(text) if k is not None)

        for catalog in bridge.CATALOG_DIR.glob("*.json"):
            with self.subTest(locale=catalog.stem):
                entries = json.loads(catalog.read_text(encoding="utf-8"))
                self.assertEqual(set(entries), set(bridge.BASE_STRINGS))
                for key, en in bridge.BASE_STRINGS.items():
                    self.assertTrue(entries[key].strip())
                    self.assertEqual(variables(en), variables(entries[key]), key)
                bridge.use_locale(catalog.stem)
                self.assertEqual(bridge.LOCALE, catalog.stem)
                marks = bridge.match_marks([{**self.value["marks"][0], "ordinal": 1}], [])
                report = bridge.markdown(self.value, [], marks, [], [])
                html = bridge.html_preview(self.value, [], marks, [], [])
                self.assertIn(entries["title"], report)
                self.assertIn(entries["noNearby"], report)
                self.assertIn(escape(entries["noNearby"]), html)
                self.assertIn('lang="' + catalog.stem + '"', html)
        bridge.use_locale("../../unknown")
        self.assertEqual(bridge.LOCALE, "en")
        bridge.use_locale("zh_CN")
        self.assertEqual(bridge.LOCALE, "zh-Hans")

    def test_missing_dependencies_still_return_media_and_localized_report(self):
        media = self.folder / "microphone.wav"
        before = bridge.sha(media)
        result = self.execute(
            "--ffmpeg",
            "/missing/ffmpeg",
            "--whisper-binary",
            "/missing/whisper-cli",
            "--locale",
            "en",
            "--speech-language",
            "ko",
        )
        self.assertEqual(result["status"], "ready_with_warnings")
        self.assertIn("whisper-cli", result["message"])
        self.assertIn("FFmpeg", result["message"])
        self.assertEqual(bridge.sha(media), before)
        report = Path(result["report_path"]).read_text()
        self.assertIn("microphone.wav", report)
        self.assertNotIn("./processing/", report)
        metadata = json.loads((self.folder / "metadata.json").read_text())
        self.assertEqual(metadata["locale"], "en")
        self.assertEqual(metadata["speechLanguage"], "ko")
        self.assertEqual(metadata["markedIssues"][0]["comment"], "")
        self.assertNotIn("audioPath", metadata["recordingSegments"][0])
        trace = json.loads((self.folder / "processing-trace.json").read_text())
        self.assertEqual(trace["audioBytes"], 0)
        self.assertEqual(trace["actualProvider"], "none")

    @requires_ffmpeg
    def test_spoken_language_independent_of_ui_locale(self):
        binary = self.whisper_bytes_fixture(
            json.dumps(
                {
                    "result": {"language": "ja"},
                    "transcription": [
                        {"offsets": {"from": 0, "to": 1500}, "text": "文字を大きくしてください。"}
                    ],
                }
            ).encode()
        )
        result = self.execute("--locale", "en", "--speech-language", "ja", "--whisper-binary", binary)
        self.assertEqual(result["status"], "ready")
        self.assertEqual(next(self.folder.glob("processing/*/language.txt")).read_text(), "ja")
        self.assertIn("Nearby speech", Path(result["report_path"]).read_text())
        self.assertIn("文字を大きくしてください。", Path(result["preview_path"]).read_text())
        metadata = json.loads((self.folder / "metadata.json").read_text())
        self.assertEqual(metadata["recordingSegments"][0]["language"], "ja")
        self.assertEqual(metadata["markedIssues"][0]["nearbyTranscriptIds"], ["T-001"])

    @requires_ffmpeg
    def test_no_marks_still_transcribes_and_uses_default_auto(self):
        self.value["marks"] = []
        binary = self.whisper_bytes_fixture(
            json.dumps(
                {
                    "transcription": [
                        {"offsets": {"from": 0, "to": 1800}, "text": "Please make the label larger."}
                    ]
                }
            ).encode()
        )
        result = self.execute("--whisper-binary", binary)
        self.assertEqual(result["status"], "ready")
        self.assertEqual(result["mark_count"], 0)
        self.assertIn("Please make the label larger.", Path(result["report_path"]).read_text())
        self.assertEqual(next(self.folder.glob("processing/*/language.txt")).read_text(), "auto")

    @requires_ffmpeg
    def test_missing_model_keeps_audio_without_inventing_text(self):
        binary = self.whisper_bytes_fixture(b"{}")
        result = self.execute("--whisper-binary", binary, "--model", "/missing/model")
        self.assertEqual(result["status"], "ready_with_warnings")
        self.assertIn("whisper-cli", result["message"])
        self.assertEqual(result["transcript_segments"], 0)
        self.assertEqual(len(list(self.folder.glob("processing/*/microphone.wav"))), 1)
        self.assertFalse(list(self.folder.glob("processing/*/language.txt")))

    @requires_ffmpeg
    def test_failed_transcriber_still_keeps_the_report(self):
        self.whisper_bytes_fixture(b"{}")
        result = self.execute("--whisper-binary", "/usr/bin/false")
        self.assertEqual(result["status"], "ready_with_warnings")
        self.assertIn(bridge.tr("transcriptionFailed"), result["warnings"])
        self.assertEqual(result["transcript_segments"], 0)
        self.assertIn("marks/mark-001.png", Path(result["report_path"]).read_text())

    def two_silent_segments(self):
        clips = self.folder / "recordings"
        clips.mkdir()
        shutil.copy2(self.folder / "microphone.wav", clips / "part-001.wav")
        shutil.copy2(self.folder / "microphone.wav", clips / "part-002.wav")
        self.value["recordingSegments"] = [
            {"path": "recordings/part-001.wav", "startTime": self.now, "endTime": self.now + 2000},
            {"path": "recordings/part-002.wav", "startTime": self.now + 32000, "endTime": self.now + 34000},
        ]
        self.value["endTime"] = self.now + 34000
        self.save()

    def test_missing_later_segment_never_uses_legacy_audio_fallback(self):
        self.two_silent_segments()
        (self.folder / "recordings/part-002.wav").unlink()
        self.assert_failure("incomplete")
        self.assertTrue((self.folder / "microphone.wav").exists())

    def test_overlap_or_duplicate_segment_cannot_publish_ambiguous_timeline(self):
        self.two_silent_segments()
        self.value["recordingSegments"][1]["startTime"] = self.now + 1000
        self.save()
        self.assert_failure("invalid_input")
        self.value["recordingSegments"][1]["startTime"] = self.now + 32000
        self.value["recordingSegments"][1]["path"] = "recordings/part-001.wav"
        self.save()
        self.assert_failure("invalid_input")

    def test_cpu_retry_on_metal_failure_only(self):
        work = self.folder
        log = work / "metal.log"
        command = [
            sys.executable,
            "-c",
            "import sys;print('ggml_metal_buffer_init: error');sys.exit(0 if '-ng' in sys.argv else 1)",
        ]
        bridge.transcribe(command, log, work, False)
        self.assertEqual(log.read_text().count("ggml_metal_buffer_init"), 2)
        direct = work / "cpu.log"
        bridge.transcribe(command, direct, work, True)
        self.assertEqual(direct.read_text().count("ggml_metal_buffer_init"), 1)
        unrelated = work / "unrelated.log"
        with self.assertRaises(bridge.BridgeError):
            bridge.transcribe(
                [sys.executable, "-c", "print('other failure');raise SystemExit(1)"], unrelated, work, False
            )
        self.assertEqual(unrelated.read_text().count("other failure"), 1)

    def test_packaged_processor_without_config_or_dependencies(self):
        resources = self.folder / "Sample.app/Contents/Resources"
        resources.mkdir(parents=True)
        script = resources / "process_session.py"
        shutil.copyfile(bridge.__file__, script)
        shutil.copytree(bridge.CATALOG_DIR, resources / "i18n/reports")
        run = subprocess.run(
            [
                sys.executable,
                "-I",
                "-B",
                str(script),
                str(self.folder),
                "--locale",
                "zh-Hant",
                "--speech-language",
                "zh",
                "--model",
                "/missing/model",
                "--whisper-binary",
                "/missing/cli",
                "--ffmpeg",
                "/missing/ffmpeg",
            ],
            check=True,
            capture_output=True,
            text=True,
            cwd=self.folder,
            env={"PATH": "/usr/bin:/bin"},
        )
        result = json.loads(run.stdout)
        self.assertEqual(result["status"], "ready_with_warnings")
        self.assertIn('lang="zh-Hant"', Path(result["preview_path"]).read_text())
        self.assertIn("FFmpeg", result["message"])
        self.assertEqual(
            json.loads((self.folder / "processing-status.json").read_text())["state"], "complete"
        )

    def test_single_segment_keeps_original_media_link(self):
        self.value["recordingSegments"] = [
            {"path": "microphone.wav", "startTime": self.now, "endTime": self.now + 2000}
        ]
        self.save()
        result = self.execute()
        self.assertEqual(result["recording_segments"], 1)
        self.assertIn("(./microphone.wav)", Path(result["report_path"]).read_text())

    @requires_ffmpeg
    def test_synthetic_phrases_across_thirty_second_pause_match_correct_marks(self):
        binary = self.whisper_bytes_fixture(
            {
                "part-001": json.dumps(
                    {"transcription": [{"text": "开始录制", "offsets": {"from": 100, "to": 2000}}]}
                ).encode(),
                "part-002": json.dumps(
                    {"transcription": [{"text": "蓝色", "offsets": {"from": 200, "to": 1800}}]}
                ).encode(),
            }
        )
        clips = self.folder / "recordings"
        clips.mkdir()
        for index, duration in enumerate([5.36, 4.0], 1):
            subprocess.run(
                [
                    FFMPEG,
                    "-v",
                    "error",
                    "-f",
                    "lavfi",
                    "-i",
                    f"color=c=blue:s=64x64:r=10:d={duration}",
                    "-f",
                    "lavfi",
                    "-i",
                    f"sine=frequency=440:sample_rate=16000:duration={duration}",
                    "-map",
                    "0:v:0",
                    "-map",
                    "1:a:0",
                    "-c:v",
                    "mpeg4",
                    "-pix_fmt",
                    "yuv420p",
                    "-c:a",
                    "aac",
                    "-shortest",
                    str(clips / f"part-{index:03d}.mp4"),
                ],
                check=True,
            )
        first_end = self.now + 5360
        second_start = first_end + 30000
        second_end = second_start + 4000
        self.value["recordingSegments"] = [
            {"path": "recordings/part-001.mp4", "startTime": self.now, "endTime": first_end},
            {"path": "recordings/part-002.mp4", "startTime": second_start, "endTime": second_end},
        ]
        self.value["endTime"] = second_end
        self.value["marks"][0]["commentEndTime"] = first_end
        (self.folder / "marks/mark-002.png").write_bytes(PNG)
        self.value["marks"].append(
            {
                "id": "m2",
                "recordedAt": second_start + 2000,
                "commentStartTime": second_start,
                "commentEndTime": second_end,
                "screenshotPath": "marks/mark-002.png",
            }
        )
        self.save()
        original_paths = [
            self.folder / "session-input.json",
            *clips.iterdir(),
            *list((self.folder / "marks").iterdir()),
        ]
        hashes = {str(p): bridge.sha(p) for p in original_paths}
        result = self.execute("--whisper-binary", binary)
        self.assertEqual(result["status"], "ready")
        self.assertEqual(result["recording_segments"], 2)
        transcript = json.loads((self.folder / "transcript.json").read_text())
        segments = transcript["segments"]
        self.assertEqual(len({s["id"] for s in segments}), len(segments))
        self.assertEqual({s["recordingSegmentId"] for s in segments}, {"R-001", "R-002"})
        self.assertTrue(all(s["endTime"] <= first_end or s["startTime"] >= second_start for s in segments))
        second = [s for s in segments if s["recordingSegmentId"] == "R-002"]
        self.assertGreaterEqual(second[0]["sessionStartSeconds"], 35.36)
        self.assertLess(sum(r["audioDurationSeconds"] for r in transcript["recordingSegments"]), 11)
        meta = json.loads((self.folder / "metadata.json").read_text())
        first_mark, second_mark = meta["markedIssues"]
        self.assertIn("开始录制", first_mark["comment"])
        self.assertNotIn("蓝色", first_mark["comment"])
        self.assertIn("蓝色", second_mark["comment"])
        self.assertNotIn("开始录制", second_mark["comment"])
        self.assertTrue(
            set(first_mark["nearbyTranscriptIds"]).isdisjoint(second_mark["nearbyTranscriptIds"])
        )
        self.assertEqual(hashes, {str(p): bridge.sha(p) for p in original_paths})
        self.assertTrue(Path(result["preview_path"]).is_file())


if __name__ == "__main__":
    unittest.main(verbosity=2)
