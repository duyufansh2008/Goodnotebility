"""Map XCTest declarations and same-suite extensions to stable selectors."""
from collections import Counter
from pathlib import PurePosixPath
import re

CASE = re.compile(r"(?m)^\s*(?:final\s+)?class\s+(\w+)\s*:\s*XCTestCase\b")
EXTENSION = re.compile(r"(?m)^\s*(?:@\w+\s+)*(?:\w+\s+)?extension\s+(\w+)")
METHOD = re.compile(r"(?m)^\s*(?:@\w+\s+)*func\s+(test\w+)\s*\(\s*\)")
DECLARATION = re.compile(r"(?m)^[ \t]*(?:@\w+(?:\([^\n]*\))?[ \t]+|\w+[ \t]+)*func\s+(test\w+)\s*\(")
FILE = re.compile(r"[A-Za-z_]\w*\.swift", re.ASCII)


def suite_name(relative):
    """Path relative to a test bundle. Support has no single suite owner."""
    path = PurePosixPath(relative)
    if not FILE.fullmatch(path.name):
        return None
    if len(path.parts) == 1:
        return path.stem
    if len(path.parts) == 2 and re.fullmatch(r"[A-Za-z_]\w*Tests", path.parent.name, re.ASCII):
        return path.parent.name
    return None


def suite_files(root, suite):
    return [root / f"{suite}.swift", *sorted((root / suite).glob("*.swift"))]


def is_extension(suite, text):
    if CASE.search(text) or set(EXTENSION.findall(text)) != {suite}:
        return False
    # Test extensions use top-level closing braces. A conditional method
    # accidentally moved past one is a free function, invisible to XCTest.
    owner = False
    for line in text.splitlines():
        if EXTENSION.match(line):
            owner = not line.rstrip().endswith("}")
        elif line.startswith("}"):
            owner = False
        elif DECLARATION.match(line) and not owner:
            return False
    return True


def source_map(root):
    """Index methods once across files. An invalid mapping blocks plan creation."""
    paths = {}
    declared, extended, names = set(), set(), set()
    for source in sorted(root.rglob("*.swift")):
        if source.name.casefold() in names:
            raise ValueError(f"Duplicate Swift file name in target: {source}")
        names.add(source.name.casefold())
        text = source.read_text()
        tests = METHOD.findall(text)
        if tests != DECLARATION.findall(text):
            raise ValueError(f"Unsupported XCTest method declaration: {source}")
        cases = CASE.findall(text)
        suite = suite_name(source.relative_to(root))
        if not suite:
            if tests or cases or source.parent != root / "Support":
                raise ValueError(f"Expected a suite or a test-free Support file: {source}")
            continue
        if source.parent == root:
            if cases != [suite] or set(EXTENSION.findall(text)) - {suite}:
                raise ValueError(f"Expected a single matching XCTestCase: {source}")
            declared.add(suite)
        else:
            if not is_extension(suite, text):
                raise ValueError(f"Expected extension of {suite}: {source}")
            extended.add(suite)
        for method in tests:
            selector = f"{suite}/{method}()"
            if selector in paths:
                raise ValueError(f"Duplicate {selector}: {source} and {paths[selector]}")
            paths[selector] = source
    if extended - declared:
        raise ValueError(f"Missing XCTestCase for {sorted(extended - declared)}")
    if not paths:
        raise ValueError(f"No tests found in {root}")
    return paths


def first_splits(root, previous, read):
    """Compare a single-file suite to its first split, never freeze routine edits."""
    existing = {path.parent for path in previous}
    entries = sorted(path for path in root.glob("*Tests.swift") if path in previous
                     and path.with_suffix("").is_dir() and path.with_suffix("") not in existing)
    if not entries:
        return []
    paths = source_map(root)
    checks = re.compile(r"\bXCT(?:Assert|Fail|Skip|Unwrap)")

    def assertions(text):
        return Counter(line.strip() for line in text.splitlines() if checks.search(line))

    result = []
    for entry in entries:
        suite = entry.stem
        old = read(entry)
        selectors = {f"{suite}/{method}()" for method in METHOD.findall(old)}
        missing = selectors - paths.keys()
        if missing:
            raise ValueError(f"Lost XCTest selectors during split of {entry}: {sorted(missing)}")
        baseline = assertions(old)
        current = assertions("\n".join(path.read_text() for path in suite_files(root, suite)))
        if baseline - current:
            raise ValueError(f"Missing assertion lines during split of {entry}: {sum((baseline - current).values())}")
        result.append((suite, len(selectors), sum(paths[s] != entry for s in selectors), sum(baseline.values())))
    return result
