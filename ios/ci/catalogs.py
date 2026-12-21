"""Validate the two products independently. This check does not choose XCTest suites."""
import json
import os
from pathlib import Path
import re
import subprocess

IOS = Path(__file__).resolve().parents[1]
FORMAT = re.compile(r"%(?:(\d+)\$)?[-+#0 ']*\d*(?:\.\d+)?((?:hh|ll|[hlzjtL])?[diuoxXfFeEgGaAcCsSp@]|%)")
# Interpolations and dynamically selected keys require a real language-bundle test.
LITERAL = re.compile(
    r'\b(?:(?:Text|NSLocalizedString|TutorError)\s*\(|String\s*\(\s*localized:)'
    r'\s*"([^"\\\n]+)"(?:\s*,\s*table(?:Name)?:\s*"(\w+)")?(?=\s*[,\)])'
)
TABLE = re.compile(r'[(,]\s*table(?:Name)?:\s*"(\w+)"')


def require(condition, message):
    if not condition:
        raise ValueError(message)


def distinct(pairs):
    values = {}
    for key, value in pairs:
        require(key not in values, f"Duplicate catalog field: {key}")
        values[key] = value
    return values


def arguments(text):
    result = []
    for match in FORMAT.finditer(text):
        if match[2] == "%":
            continue
        index = int(match[1]) if match[1] else len(result) + 1
        result.append((index, match[2]))
    return sorted(result)


def units(node):
    if "stringUnit" in node:
        yield node["stringUnit"]
    for variations in node.get("variations", {}).values():
        for branch in variations.values():
            yield from units(branch)


def parse(text, path):
    catalog = json.loads(text, object_pairs_hook=distinct)
    require(catalog["sourceLanguage"] == "zh-Hans" and catalog["version"] == "1.0", path)
    for key, entry in catalog["strings"].items():
        translations = entry["localizations"]
        require(key and {"en", "zh-Hant"} <= translations.keys(), f"{path}: missing language for {key}")
        for locale, variant in translations.items():
            values = list(units(variant))
            require(values, f"{path}: missing translation for {locale}/{key}")
            for unit in values:
                require(unit["state"] == "translated" and unit["value"].strip(),
                        f"{path}: incomplete translation for {locale}/{key}")
                require(arguments(key) == arguments(unit["value"]),
                        f"{path}: format mismatch for {locale}/{key}")
    return catalog["strings"]


def references(tables, sources):
    used = set()
    for path, text in sources:
        for table in TABLE.findall(text):
            require(table in tables, f"{path}: no catalog for {table}")
        for match in LITERAL.finditer(text):
            key, table = match.groups()
            if table is None and not re.search(r"[\u3400-\u9fff]", key):
                continue  # proper names, punctuation, numbers and symbols
            table = table or "Localizable"
            require(key in tables[table], f"{path}: missing {table}/{key}")
            used.add((table, key))
    return used


def check_moves(before, tables, used):
    """A changed location and a changed translation should be reviewed separately."""
    for key in before.keys() - tables["Localizable"].keys():
        destinations = [table for table, strings in tables.items() if key in strings]
        if not destinations:
            continue  # deleting unused copy is a separate, legitimate edit
        require(len(destinations) == 1, f"Ambiguous destination for {key}")
        table = destinations[0]
        require(tables[table][key] == before[key], f"Changed translations while moving {key}")
        require((table, key) in used, f"No explicit lookup for moved key {key}")


def check_target(folder, base=None):
    tables = {p.stem: parse(p.read_text(), p) for p in sorted(folder.glob("*.xcstrings"))}
    require("Localizable" in tables, f"{folder}: missing default table")
    used = references(tables, ((p, p.read_text()) for p in folder.rglob("*.swift")))
    if base:
        require(re.fullmatch(r"[a-f0-9]{40}", base), "Invalid PR base")
        previous = subprocess.check_output(["git", "show", f"{base}:ios/{folder.name}/Localizable.xcstrings"])
        check_moves(json.loads(previous, object_pairs_hook=distinct)["strings"], tables, used)
    print(f"{folder.name}: {len(tables)} catalogs, {sum(map(len, tables.values()))} keys, "
          f"{len(used)} static lookups")


if __name__ == "__main__":
    for target in ("MilesWrite", "StudyWidget"):
        check_target(IOS / target, os.environ.get("PR_BASE_SHA"))
