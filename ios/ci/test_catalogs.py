"""No SDK needed. Production bundles are exercised separately by LocalizationTests."""
import json
import unittest
import catalogs


def sample(value="Page %1$lld of %2$lld"):
    unit = {"stringUnit": {"state": "translated", "value": value}}
    return {"sourceLanguage": "zh-Hans", "version": "1.0", "strings": {
        "第 %lld 页，共 %lld 页": {"localizations": {"en": unit, "zh-Hant": unit}}}}


class CatalogChecks(unittest.TestCase):
    def test_duplicate_fields_missing_language_and_format_changes(self):
        with self.assertRaisesRegex(ValueError, "Duplicate"):
            catalogs.parse('{"a":1,"a":2}', "Strings")
        item = sample()
        catalogs.parse(json.dumps(item), "Strings")
        next(iter(item["strings"].values()))["localizations"].pop("en")
        with self.assertRaisesRegex(ValueError, "missing language"):
            catalogs.parse(json.dumps(item), "Strings")
        for text in ("Page %lld", "Page %lld of %@", "Page %2$lld of %2$lld"):
            with self.assertRaisesRegex(ValueError, "format mismatch"):
                catalogs.parse(json.dumps(sample(text)), "Strings")
        self.assertEqual(catalogs.arguments("%1$@ %2$lld%%"), catalogs.arguments("%2$lld%% %1$@"))

    def test_lookup_table_key_and_destination(self):
        entry = {"画布": {"localizations": {}}}
        tables = {"Localizable": {}, "Canvas": entry}
        for code in ('Text("画布", tableName: "Canvas")', 'String(localized: "画布", table: "Canvas")',
                     'NSLocalizedString("画布", tableName: "Canvas", comment: "")',
                     'TutorError("画布", table: "Canvas")'):
            used = catalogs.references(tables, [("Ink.swift", code)])
            self.assertEqual(used, {("Canvas", "画布")})
            catalogs.check_moves(entry, tables, used)
        self.assertFalse(catalogs.references(tables, [("Model.swift", '.table:"表格"')]))
        for code in ('Text("画布")', 'String(localized: "画布", table: "Unknown")',
                     'Text("笔迹", tableName: "Canvas")'):
            with self.assertRaises(ValueError):
                catalogs.references(tables, [("Ink.swift", code)])
        with self.assertRaisesRegex(ValueError, "Ambiguous"):
            catalogs.check_moves(entry, dict(tables, Other=entry), used)
        with self.assertRaisesRegex(ValueError, "Changed translations"):
            catalogs.check_moves({"画布": {}}, tables, used)
        with self.assertRaisesRegex(ValueError, "No explicit"):
            catalogs.check_moves(entry, tables, set())
