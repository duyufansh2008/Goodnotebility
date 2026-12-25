import json
from pathlib import Path
import tempfile
import unittest

import shelf_previews


class ShelfPreviews(unittest.TestCase):
    def test_only_named_synthetic_png_from_expected_case(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            src = root / "attachments"
            src.mkdir()
            file = src / "fixture.png"
            file.write_bytes(b"\x89PNG\r\n\x1a\nfixture")
            shots = [{"suggestedHumanReadableName": "SyntheticShelf-" + size + "_1.png",
                      "exportedFileName": file.name} for size in ("compact", "accessible")]
            other = {"testIdentifier": "OtherTests/testOther()", "attachments": shots}

            def run(entries):
                case = {"testIdentifier": shelf_previews.METHOD + "()", "attachments": entries}
                (src / "manifest.json").write_text(json.dumps([other, case]))
                shelf_previews.select(root)

            link = src / "link"
            link.symlink_to(file)
            for entries in [shots[:1], shots + shots, [shots[0], dict(shots[1], exportedFileName="../fixture.png")],
                            [shots[0], dict(shots[1], exportedFileName="link")]]:
                with self.assertRaises(ValueError):
                    run(entries)
            run(shots + [{"suggestedHumanReadableName": "Unrelated.png"}])
            self.assertEqual(sorted(p.name for p in (root / "shelf").iterdir()), ["accessible.png", "compact.png"])
