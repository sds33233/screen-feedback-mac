"""Check public app UI, storage and processing catalogs together."""
from pathlib import Path
from collections import Counter
import json
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
CODES = {"en", "zh-Hans", "zh-Hant", "ja", "ko", "de", "es", "fr", "it", "ru", "pt-BR"}


def unique(items):
    if len(items) != len(dict(items)):
        raise ValueError("Duplicate catalog entry")
    return dict(items)


class CatalogTests(unittest.TestCase):
    def test_parity(self):
        for table in ("ui", "storage", "reports"):
            folder = ROOT / "Resources" / "i18n" / table
            self.assertEqual({p.stem for p in folder.glob("*.json")}, CODES)
            base = json.loads((folder / "en.json").read_text(encoding="utf-8"))
            for code in CODES:
                with self.subTest(code=code, table=table):
                    values = json.loads((folder / (code + ".json")).read_text(encoding="utf-8"), object_pairs_hook=unique)
                    self.assertEqual(values.keys(), base.keys())
                    for key, value in values.items():
                        self.assertTrue(value.strip(), key)
                        self.assertEqual(Counter(re.findall(r"\{\d+\}", value)), Counter(re.findall(r"\{\d+\}", base[key])), key)
                        self.assertEqual(value.count("\n"), base[key].count("\n"), key)
                        self.assertNotRegex(value.lower(), r"codex|\.codex|chatgpt")
                        value.format("A", "B", "C")

    def test_swift_keys(self):
        strings = {}
        for table in ("ui", "storage"):
            strings.update(json.loads((ROOT / "Resources/i18n" / table / "en.json").read_text(encoding="utf-8")))
        source = "\n".join(p.read_text(encoding="utf-8") for p in (ROOT / "Sources").glob("*.swift"))
        for key in re.findall(r'\bL\("([^"]+)"', source):
            self.assertIn(key, strings)
        self.assertNotIn("codex://", source)
        self.assertNotIn(".codex/skills", source)
