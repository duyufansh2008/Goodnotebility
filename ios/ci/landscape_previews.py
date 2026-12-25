"""Diagnostic branch only. Export allowlisted synthetic iPad windows, never the whole xcresult."""
import json
from pathlib import Path
import re
import sys

CASES = {
    "writing": {
        "WritingTests/testLandscapeSwitchesSameTitleCoursesWithoutLosingTheOriginalNotebook":
            ("SyntheticCourse", ["switch"]),
        "WritingTests/testLandscapeLassoResizesAtTheActionBarAndUndoRestoresTheInk":
            ("SyntheticLasso", ["lower", "resized-ink", "smaller", "restored-ink", "restored"]),
        "WritingTests/testLandscapeTableKeepsTheLastRowAboveTheKeyboardAfterReopening":
            ("SyntheticTable", ["opened", "typing"]),
        "WritingTests/testLandscapeHandoutRecoversAnOffscreenPreviewAndReopensBothPages":
            ("SyntheticPlacement", ["before-turn", "landscape", "placed"]),
        "WritingTests/testLandscapeBlankPageRecoversAfterTheFirstWriteFails":
            ("SyntheticRecovery", ["failed", "retried"]),
        "WritingTests/testReaderContinuousSpreadReopensTheAnnotatedPage":
            ("SyntheticContinuous", ["pair", "last", "reopened"]),
        "WritingTests/testReaderCompactWindowKeepsTheReturnAndPageControls":
            ("SyntheticSpread", ["small-start", "small-return"]),
        "WritingTests/testReaderLargeTextKeepsTheReturnAndPageControls":
            ("SyntheticSpread", ["large-type-start", "large-type-return"]),
        "WritingTests/testLandscapeReaderTargetsBothPagesAndTheUnpairedLastPage":
            ("SyntheticSpread", ["pair", "last", "reopened"]),
        "WritingTests/testLandscapeWritingToolsAndPageNavigationKeepTheSameNotebook":
            ("SyntheticDesk", ["paper", "palette", "files", "pages", "left"]),
        "WritingTests/testLandscapePageNumberRejectsAnInvalidPageAndPreservesTheReserveOnReturn":
            ("SyntheticPageJump", ["ready", "invalid"]),
    },
    "settings": {
        "SettingsNavigationTests/testLandscapeTextToolLeavesTheLowerLineVisibleAboveTheKeyboard":
            ("SyntheticDesk", ["typing"]),
        "SettingsNavigationTests/testLandscapeTutorDraftSurvivesFileAndPaletteSwitches":
            ("SyntheticFiles", ["tutor-switch"]),
        "SettingsNavigationTests/testLandscapeSettingsReturnToTheSameNotebook":
            ("SyntheticSettings", ["wide"]),
        "SettingsNavigationTests/testCompactSettingsIndexAndDirectWritingTabReturnToTheSameNotebook":
            ("SyntheticSettings", ["compact", "accessible"]),
    },
    "home": {
        "HomeTests/testLandscapeAnswerRemainsWritableAcrossNarrowReopenAndClearUndo":
            ("SyntheticAnswer", ["wide", "left", "right", "reopen"]),
        "HomeTests/testLandscapeGridOpensTheSavedQuestionAtBothTextSizes":
            ("SyntheticGrid", ["wide", "accessible"]),
        "HomeTests/testLandscapeShelfOpensTheSelectedNotebookAndReturnsToItsCategory":
            ("SyntheticShelf", ["landscape"]),
        "HomeTests/testSearchOpensTheChosenNotebookAndRestoresBothTitleMatches":
            ("SyntheticSearch", ["ready", "results"]),
    },
}


def export(results, suite):
    expected = {(test, prefix + "-" + stage) for test, (prefix, stages) in CASES[suite].items() for stage in stages}
    source = results / "attachments"
    dest = results / "landscape"
    dest.mkdir()
    for case in json.loads((source / "manifest.json").read_text()):
        test = case.get("testIdentifier", "").removesuffix("()").removeprefix("MilesWriteUITests/")
        if test not in CASES[suite]:
            continue
        prefix, stages = CASES[suite][test]
        for entry in case["attachments"]:
            title = entry.get("suggestedHumanReadableName") or entry.get("name") or ""
            for stage in stages:
                key = prefix + "-" + stage
                if not re.fullmatch(re.escape(key) + r"(?:[_. -].*)?", title):
                    continue
                filename = entry["exportedFileName"]
                path = source / filename
                if (not filename or Path(filename).name != filename or path.is_symlink()
                        or not path.is_file() or path.stat().st_size > 5 * 1024 * 1024):
                    raise ValueError("Invalid attachment")
                data = path.read_bytes()
                if not data.startswith(b"\x89PNG\r\n\x1a\n"):
                    raise ValueError("Expected a PNG")
                expected.remove((test, key))
                (dest / (key + ".png")).write_bytes(data)
    if expected:
        raise ValueError(f"Missing synthetic captures: {sorted(expected)}")


if __name__ == "__main__":
    export(Path(sys.argv[1]), sys.argv[2])
