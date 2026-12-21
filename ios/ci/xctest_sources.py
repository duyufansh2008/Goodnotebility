"""Map XCTest declarations and same-suite extensions to stable selectors."""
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
    return not CASE.search(text) and set(EXTENSION.findall(text)) == {suite}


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
