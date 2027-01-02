from contextlib import redirect_stdout
import io
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

import mac_slots
import offline_gate as gate
import parallel_gate as parallel

A, B, C, D, TREE = (letter * 40 for letter in "abcde")
UNIT = "MilesWriteTests/BoardTests/testFirstOpenThenSaveAndReopen"
UI = "MilesWriteUITests/HomeTests/testOpen"
UI_START = b"Test Case '-[MilesWriteUITests.HomeTests testOpen]' started.\r\n"
MISSED = b"    t =    84.58s App animations complete notification not received, will attempt to continue.\r\n"
LIVE_SKIP = "-skip-testing:" + gate.LIVE
REFLOW = ("2026-12-22 00:47:19.323361+0800 MilesWrite[44273:13700683] [TextTransform] "
          "Invalid reflowable tokens count: result tokens:1 reflowable tokens:0")


def line(case, state="passed"):
    target, suite, method = case.split("/")
    return f"Test Case '-[{target}.{suite} {method}]' {state} (1.0 seconds)."


def summary(count, skipped=0):
    return dict(result="Passed", totalTestCount=count, passedTests=count - skipped,
                skippedTests=skipped, failedTests=0, expectedFailures=0)


def result_tree(*cases):
    bundles = {}
    for case in cases:
        target, suite, method = case.split("/")
        bundle = bundles.setdefault(target, dict(nodeType="UI test bundle" if target == "MilesWriteUITests"
                                                 else "Unit test bundle", name=target, result="Passed", children=[]))
        record = dict(nodeType="Test Case", name=method + "()", nodeIdentifier=f"{suite}/{method}()",
                      nodeIdentifierURL="test://com.apple.xcode/MilesWrite/" + case,
                      result="Skipped" if case == gate.WIDGET else "Passed")
        if case == gate.WIDGET:
            record["children"] = [dict(nodeType="Skip Message",
                                       name="Independent volume probe lacks complete file protection")]
        if case == UI:
            record["children"] = [dict(nodeType="Runtime Warning", name="UIKit diagnostic")]
        bundle["children"].append(dict(nodeType="Test Suite", name=suite, result="Passed", children=[record]))
    return dict(testNodes=[dict(nodeType="Test Plan", name="MilesWrite", result="Passed",
                                children=list(bundles.values()))])


class InterleavedEvidence(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.log = Path(tmp.name) / "lane-0.log"
        self.bundle = Path(tmp.name) / "Test.xcresult"
        self.raw = self.log.with_suffix(".raw.log")
        self.mixed = line(UNIT).replace("Reopen", "Reop" + REFLOW + "\nen") + "\n"

    def stage(self, cases, report):
        return parallel.stage(self.log.parent, self.bundle, [], self.log, parallel.only(cases),
                              cases, None, report)

    def test_both_interleavings_yield_the_same_evidence_for_peer_and_final_readers(self):
        # Real failure shapes: a diagnostic inside a method name, then a whole
        # case inside the text system's "reflowable" diagnostic.
        reverse = REFLOW.replace("reflowable", "reflow" + line(UI) + "\r\nable", 1) + "\n"
        probe = line(gate.WIDGET, "skipped") + "\n"
        original = "iPad 日志\n" + self.mixed + reverse + probe
        self.log.write_bytes(original.encode())
        reports, output = [], io.StringIO()
        cases = {UNIT, UI, gate.WIDGET}
        totals = summary(3, 1)
        with patch.object(parallel, "execute", return_value=0), redirect_stdout(output), \
                patch("subprocess.check_output", side_effect=[json.dumps(totals), json.dumps(result_tree(*cases))]) as get:
            self.assertEqual(self.stage(cases, reports.append), (0, totals))
        for command, kind in zip(get.call_args_list, ("summary", "tests"), strict=True):
            self.assertEqual(command.args[0], ["xcrun", "xcresulttool", "get", "test-results", kind,
                                               "--path", str(self.bundle)])
        self.assertIn(self.raw.name, reports[0])
        self.assertEqual(self.raw.read_bytes(), original.encode())
        expected = f"iPad 日志\n{REFLOW}\n{line(UNIT)}\n{line(UI)}\r\n{REFLOW}\n{probe}"
        self.assertEqual(self.log.read_bytes(), expected.encode())
        self.assertEqual(output.getvalue(), self.log.read_text())
        self.assertEqual(gate.validate(totals, output.getvalue().splitlines(), cases), [gate.WIDGET])

    def test_pass_inside_pencilkit_stroke_identifier_requires_complete_diagnostic(self):
        notice = ("2027-01-02 12:41:17.409557+0800 MilesWrite[123:456] [General] retrieving stroke identifier "
                  "gave nil or invalid result. Encoded stroke identifier: {length = 587, bytes = "
                  "0x62706c69 73743030 d4010203 04050607 ... 00000000 000001d1 }")
        start, end = notice.split("length")
        first = (start + "le" + line(UNIT) + "\n").encode()
        second = ("ngth" + end + "\n").encode()
        self.assertEqual(parallel.separate(first, second), (line(UNIT) + "\n" + notice + "\n").encode())
        self.assertIsNone(parallel.separate(first, second.replace(b" }", b"")))
        self.assertIsNone(parallel.separate(first.replace(b"passed", b"failed"), second))

    def test_single_recognizer_and_shape_diagnostics_preserve_method_and_raw_log(self):
        notice = ("2026-12-25 06:03:38.253818+0800 MilesWrite[123:456] "
                  "[RemoteRecognizer] Remote connection to handwritingd was invalidated")
        shape = ("2026-12-25 05:14:51.255876+0800 MilesWrite[987:654] "
                 "[TextTransform] Error: Unable to build an alphashape for point set with 6 points, alpha = 4.00")
        first = line(UNIT).replace("BoardTests", "BoardTe" + notice + "\nsts") + "\r\n"
        second = shape.replace("[TextTransform]", "[Text" + line(UI) + "\r\nTransform]") + "\n"
        mixed = first + second
        expected = notice + "\n" + line(UNIT) + "\r\n" + line(UI) + "\r\n" + shape + "\n"
        for raw in (mixed.replace("handwritingd", "other"), mixed.replace("alpha = 4.00", "alpha = 4"),
                    mixed.replace(" passed ", " failed "), mixed.replace(" passed ", " skipped "),
                    mixed.replace("1.0 seconds", "... seconds"), mixed + first, mixed.rstrip()):
            self.log.write_bytes(raw.encode())
            with self.subTest(raw=raw), patch("subprocess.check_output") as get, self.assertRaises(ValueError):
                parallel.validate_log(self.log, summary(2), {UNIT, UI}, print, self.bundle)
            get.assert_not_called()
            self.assertEqual(self.log.read_bytes(), raw.encode())
            self.assertFalse(self.raw.exists())
        self.log.write_bytes(mixed.encode())
        with patch("subprocess.check_output", return_value=json.dumps(result_tree(UNIT))), self.assertRaises(ValueError):
            parallel.validate_log(self.log, summary(2), {UNIT, UI}, print, self.bundle)
        self.assertFalse(self.raw.exists())
        self.assertEqual(self.log.read_bytes(), mixed.encode())
        with patch("subprocess.check_output", return_value=json.dumps(result_tree(UNIT, UI))) as get:
            parallel.validate_log(self.log, summary(2), {UNIT, UI}, lambda _: None, self.bundle)
        get.assert_called_once()
        self.assertEqual(self.raw.read_bytes(), mixed.encode())
        self.assertEqual(self.log.read_bytes(), expected.encode())

    def test_second_handwriting_notice_inside_a_pass_needs_exact_method_evidence(self):
        case = "MilesWriteTests/PencilTests/testOfflineGraphManualFallbackAndAmbiguity"
        notice = ("2026-12-22 00:47:19.354211+0800 MilesWrite[44273:13700999] "
                  "[RemoteRecognizer] Remote connection to handwritingd was invalidated\n")
        result = line(case).replace("1.0", "0.006") + "\r\n"
        mixed = result.replace("passed", "passed" + REFLOW + "\r\n" + notice)
        for text in (mixed.replace("44273:13700999", "54321:13700999"), mixed.replace("handwritingd", "other"),
                     mixed.replace("passed", "failed"), mixed.replace("passed", "skipped"),
                     mixed.replace(notice, notice * 2), mixed.replace(notice, notice + line(UI) + "\n"),
                     result.replace("passed", "pas" + REFLOW + "\n" + notice + "sed"),
                     result.replace("Ambiguity", "Ambi" + REFLOW + "\n" + notice + "guity"),
                     mixed.replace("0.006", ".."), mixed.replace("0.006", "1" * 1024),
                     mixed.replace(" (0.006", " missing (0.006"), mixed.rstrip(), mixed + result):
            self.log.write_bytes(text.encode())
            with self.subTest(text=text), patch("subprocess.check_output") as get, self.assertRaises(ValueError):
                parallel.validate_log(self.log, summary(1), {case}, print, self.bundle)
            get.assert_not_called()
            self.assertEqual(self.log.read_bytes(), text.encode())
            self.assertFalse(self.raw.exists())

        self.log.write_bytes(mixed.encode())
        with self.assertRaises(ValueError):
            parallel.validate_log(self.log, summary(1), {case}, print)
        with patch("subprocess.check_output", return_value=json.dumps(result_tree(UI))), self.assertRaises(ValueError):
            parallel.validate_log(self.log, summary(1), {case}, print, self.bundle)
        self.assertFalse(self.raw.exists())
        self.assertEqual(self.log.read_bytes(), mixed.encode())
        before, after = line(UNIT) + "\n", line(UI) + "\r\n"
        self.log.write_bytes((before + mixed + after).encode())
        with patch("subprocess.check_output", return_value=json.dumps(result_tree(UNIT, case, UI))) as get:
            parallel.validate_log(self.log, summary(3), {UNIT, case, UI}, lambda _: None, self.bundle)
        get.assert_called_once()
        self.assertEqual(self.raw.read_bytes(), (before + mixed + after).encode())
        self.assertEqual(self.log.read_bytes(), (before + REFLOW + "\r\n" + notice + result + after).encode())

    def test_recognizer_burst_inside_method_name_still_requires_exact_bundle_and_inventory(self):
        case = "MilesWriteTests/PencilTests/testQuickActionsPressureAndRealCanvasBinding"
        result = line(case).replace("1.0 seconds", "0.011 seconds") + "\r\n"
        notices = [f"2026-12-25 12:50:13.878{stamp}+0800 MilesWrite[123:{i}] "
                   "[RemoteRecognizer] Remote connection to handwritingd was invalidated\n"
                   for i, stamp in enumerate((358, 470, 481))]
        burst = "".join(notices)
        mixed = result.replace("Pressure", "Press" + burst + "ure")
        for text in (mixed.replace("[123:0]", "[456:0]"), mixed.replace("[123:2]", "[456:2]"),
                     mixed.replace(notices[1], "other\n"), mixed.replace(notices[2], line(UI) + "\n"),
                     mixed.replace(burst, burst * 11), mixed.replace(" passed ", " failed "),
                     mixed.replace(" passed ", " skipped "), mixed.replace("0.011", "..."),
                     mixed.replace("Binding", "Other"), mixed.rstrip(), mixed + result):
            self.log.write_bytes(text.encode())
            with self.subTest(text=text[:128]), patch("subprocess.check_output") as get, self.assertRaises(ValueError):
                parallel.validate_log(self.log, summary(1), {case}, print, self.bundle)
            get.assert_not_called()
            self.assertFalse(self.raw.exists())
            self.assertEqual(self.log.read_bytes(), text.encode())

        self.log.write_bytes(mixed.encode())
        with self.assertRaises(ValueError):
            parallel.validate_log(self.log, summary(1), {case}, print)
        with patch("subprocess.check_output", return_value=json.dumps(result_tree(UI))), self.assertRaises(ValueError):
            parallel.validate_log(self.log, summary(1), {case}, print, self.bundle)
        self.assertFalse(self.raw.exists())
        self.assertEqual(self.log.read_bytes(), mixed.encode())
        with patch("subprocess.check_output", return_value=json.dumps(result_tree(case))) as get:
            parallel.validate_log(self.log, summary(1), {case}, lambda _: None, self.bundle)
        get.assert_called_once()
        self.assertEqual(self.raw.read_bytes(), mixed.encode())
        self.assertEqual(self.log.read_bytes(), (burst + result).encode())

    def test_pass_inside_reflow_timestamp_with_a_burst_of_recognizer_notices(self):
        case = "MilesWriteTests/PencilTests/testPlacedGraphUsesFullBackingThroughEveryZoomFrame"
        result = line(case).replace("1.0", "0.046") + "\n"
        notices = [f"2026-12-22 00:47:19.36{i:04}+0800 MilesWrite[44273:{13701000+i}] "
                   "[RemoteRecognizer] Remote connection to handwritingd was invalidated\r\n" for i in range(14)]
        burst = "".join(notices)
        mixed = REFLOW[:18] + result + burst + REFLOW[18:] + "\n"
        for text in (mixed.replace(notices[7], "other\n"), mixed.replace("44273:13701007", "54321:13701007"),
                     REFLOW[:70] + result + burst + REFLOW[70:] + "\n",
                     mixed.replace(burst, burst * 3), mixed.replace("9.323361", "9.32336"),
                     mixed.replace(" passed ", " failed "), mixed.replace(" passed ", " skipped "),
                     mixed.replace(notices[-1], line(UI) + "\n"), mixed.rstrip()):
            self.log.write_bytes(text.encode())
            with self.subTest(text=text[:128]), patch("subprocess.check_output") as get, self.assertRaises(ValueError):
                parallel.validate_log(self.log, summary(1), {case}, print, self.bundle)
            get.assert_not_called()
            self.assertEqual(self.log.read_bytes(), text.encode())
        self.log.write_bytes(mixed.encode())
        with patch("subprocess.check_output", return_value=json.dumps(result_tree(case))) as get:
            parallel.validate_log(self.log, summary(1), {case}, lambda _: None, self.bundle)
        get.assert_called_once()
        self.assertEqual(self.raw.read_bytes(), mixed.encode())
        self.assertEqual(self.log.read_bytes(), (result + burst + REFLOW + "\n").encode())

    def test_timestamp_interrupted_by_a_buffer_of_complete_tests(self):
        # An observed main log had four additional tests before the rest of the timestamp.
        cases = [UNIT] + [UNIT + str(i) for i in range(4)]
        block = line(UNIT) + "\n" + "".join(
            line(case).split(" passed")[0] + " started.\r\n" + line(case) + "\n" for case in cases[1:])
        mixed = "前置\n" + REFLOW[:4] + block + REFLOW[4:] + "\r\n"
        self.log.write_bytes(mixed.encode())
        with patch("subprocess.check_output", return_value=json.dumps(result_tree(*cases))) as get:
            parallel.validate_log(self.log, summary(5), set(cases), lambda _: None, self.bundle)
        get.assert_called_once()
        self.assertEqual(self.raw.read_bytes(), mixed.encode())
        self.assertEqual(self.log.read_bytes(), ("前置\n" + block + REFLOW + "\r\n").encode())

    def test_runtime_warning_can_reference_source_but_not_contain_an_outcome(self):
        location = dict(filePath="/tmp/RecordingNavigation.swift", lineNumber=274)
        node = dict(nodeType="Runtime Warning", name="Audio session", sourceLocation=location)
        self.assertTrue(parallel.valid_notice(node, "Runtime Warning"))
        for invalid in (dict(node, result="Failed"), dict(node, nodeType="Repetition"),
                        dict(node, sourceLocation=None), dict(node, sourceLocation=dict(location, lineNumber=True)),
                        dict(node, sourceLocation=dict(location, result="Failed"))):
            self.assertFalse(parallel.valid_notice(invalid, "Runtime Warning"))
        self.assertFalse(parallel.valid_notice(dict(node, nodeType="Skip Message"), "Skip Message"))

    def test_multiline_diagnostic_needs_intact_pairs_and_complete_method_evidence(self):
        middle = "Test Case '-[MilesWriteUITests.HomeTests testOpen]' started.\n" + line(UI) + "\n"
        mixed = REFLOW[:4] + line(UNIT) + "\n" + middle + REFLOW[4:] + "\n"
        for raw in (mixed.replace("TextTransform", "Noise"), mixed.replace("testOpen", "testOther", 1),
                    mixed.replace("started.", "failed."), mixed.replace(" started.", " started.\nother"),
                    mixed.replace(middle, middle * 33), mixed.rstrip("\n"), mixed.replace("2026", "junk")):
            self.log.write_bytes(raw.encode())
            with self.subTest(raw=raw[:120]), patch("subprocess.check_output") as get, self.assertRaises(ValueError):
                parallel.validate_log(self.log, summary(2), {UNIT, UI}, print, self.bundle)
            get.assert_not_called()
            self.assertEqual(self.log.read_bytes(), raw.encode())
        self.log.write_bytes(mixed.encode())
        with patch("subprocess.check_output", return_value=json.dumps(result_tree(UNIT))), self.assertRaises(ValueError):
            parallel.validate_log(self.log, summary(2), {UNIT, UI}, print, self.bundle)
        self.assertEqual(self.log.read_bytes(), mixed.encode())
        self.assertFalse(self.raw.exists())

    def test_corruption_extra_records_and_new_skips_still_fail_before_querying_methods(self):
        for raw in (self.mixed.replace("TextTransform", "OtherWarning"), self.mixed.replace("tokens:0", ""),
                    self.mixed.replace("Reop", "Re"), self.mixed.replace("passed", "skipped"),
                    self.mixed.rstrip("\n"), self.mixed + self.mixed, self.mixed + line(UNIT),
                    self.mixed + line(UI), self.mixed.replace("\n", "\n--- xcodebuild stderr ---\n")):
            self.log.write_bytes(raw.encode())
            with self.subTest(raw=raw), patch("subprocess.check_output") as get:
                with self.assertRaises(ValueError):
                    parallel.validate_log(self.log, summary(1), {UNIT}, print, self.bundle)
                get.assert_not_called()
                self.assertEqual(self.log.read_bytes(), raw.encode())
                self.assertFalse(self.raw.exists())

    def test_unrelated_method_mismatch_or_retry_rejects_the_entire_stage_and_prints_raw(self):
        raw = self.mixed + line(UI) + "\n"
        self.log.write_text(raw)
        tree = result_tree(UNIT, UI)
        leaf = tree["testNodes"][0]["children"][1]["children"][0]["children"][0]
        for wrong in (dict(result="Failed"), dict(result="Skipped"), dict(nodeIdentifier="Other/testOpen()"),
                      dict(nodeIdentifierURL=leaf["nodeIdentifierURL"] + "Wrong"),
                      dict(children=[dict(nodeType="Repetition", name="1")])):
            output = io.StringIO()
            with self.subTest(wrong=wrong), patch.dict(leaf, wrong), redirect_stdout(output), \
                    patch.object(parallel, "execute", return_value=0), \
                    patch("subprocess.check_output", side_effect=[json.dumps(summary(2)), json.dumps(tree)]):
                with self.assertRaises(ValueError):
                    self.stage({UNIT, UI}, print)
            self.assertEqual(output.getvalue(), raw)
            self.assertEqual(self.log.read_text(), raw)
            self.assertFalse(self.raw.exists())
        for invalid in (result_tree(UNIT), result_tree(UNIT, UI, UI), result_tree(UNIT, UI, gate.WIDGET), {}):
            with patch("subprocess.check_output", return_value=json.dumps(invalid)), self.assertRaises(ValueError):
                parallel.validate_log(self.log, summary(2), {UNIT, UI}, print, self.bundle)

    def test_allowed_widget_skip_still_needs_its_exact_outcome_and_one_skip_notice(self):
        self.log.write_text(self.mixed + line(gate.WIDGET, "skipped") + "\n")
        tree = result_tree(UNIT, gate.WIDGET)
        probe = tree["testNodes"][0]["children"][0]["children"][1]["children"][0]
        for wrong in (dict(result="Passed", children=[]), dict(children=[]),
                      dict(children=probe["children"] * 2), dict(children=[dict(nodeType="Repetition", name="1")])):
            with patch.dict(probe, wrong), patch("subprocess.check_output", return_value=json.dumps(tree)), \
                    self.assertRaises(ValueError):
                parallel.validate_log(self.log, summary(2, 1), {UNIT, gate.WIDGET}, print, self.bundle)

    def test_nonzero_exit_untouched_and_clean_log_needs_no_extra_query(self):
        for status, raw in [(65, self.mixed), (0, line(UNIT) + "\n" + REFLOW + "\n")]:
            self.log.write_text(raw)
            output = io.StringIO()
            with patch.object(parallel, "execute", return_value=status), redirect_stdout(output), \
                    patch("subprocess.check_output", return_value=json.dumps(summary(1))) as get:
                self.assertEqual(self.stage({UNIT}, lambda _: None)[0], status)
                self.assertEqual(get.call_count, 0 if status else 1)
            self.assertEqual(output.getvalue(), raw)
            self.assertFalse(self.raw.exists())


class Gates(unittest.TestCase):
    def test_progress_reports_observed_results_and_silence_without_replaying_test_lines(self):
        progress = parallel.TestProgress({UNIT, UI, gate.WIDGET}, 10)
        with patch("builtins.print") as output:
            progress.update(b"", 29)
            output.assert_not_called()
            progress.update(b"", 30)
            self.assertIn("尚未收到测试输出", output.call_args.args[0])
            partial = line(UI).encode()
            lines = [line(UNIT), line(UNIT), line(gate.WIDGET, "skipped"),
                     line("MilesWriteTests/OtherTests/testUnselected"), "private fixture"]
            progress.update(("\r\n".join(lines) + "\r\n").encode() + partial[:19], 47)
            progress.update(b"", 50)
            message = output.call_args.args[0]
            self.assertIn("单元通过 1/2 · 界面通过 0/1 · 跳过 1 项", message)
            self.assertIn("距上次测试输出 3 秒", message)
            progress.update(partial[19:] + b"\n", 51)
            progress.update(b"", 70)
            self.assertEqual(output.call_count, 3)
            message = output.call_args.args[0]
            self.assertIn("1 分 00 秒", message)
            self.assertIn("界面通过 1/1", message)
            self.assertIn("距上次测试输出 19 秒", message)
            for call in output.call_args_list:
                self.assertTrue(call.kwargs["flush"])
                self.assertNotIn("private fixture", call.args[0])
                self.assertNotIn("Test Case", call.args[0])

    def test_progress_reports_only_selected_ui_activity_at_existing_intervals(self):
        progress = parallel.TestProgress({UNIT, UI}, 0)
        with patch("builtins.print") as output:
            progress.update(UI_START[:25], 1, "out")
            progress.update(UI_START[25:] + MISSED, 2, "err")
            progress.update(b"", 20)
            self.assertNotIn("当前界面用例", output.call_args.args[0])
            progress.update(UI_START[25:], 22, "out")
            progress.update(MISSED[:40], 23, "err")
            progress.update(MISSED[40:] + b"private " + MISSED, 24, "out")
            progress.update(MISSED[40:] + MISSED[:-2] + b" private\n", 25, "err")
            progress.update(UI_START, 30, "out")
            progress.update(b"", 40)
            self.assertIn(f"当前界面用例 {UI} · 已观察 18 秒 · 未收到动画完成通知 1 次", output.call_args.args[0])
            progress.update(MISSED + line(UI).encode() + b"\r", 52, "out")
            progress.update(b"", 60)
            self.assertIn("已观察 38 秒 · 未收到动画完成通知 2 次", output.call_args.args[0])
            self.assertFalse(progress.results)
            progress.update(b"\n", 61, "out")
            progress.update(b"", 80)
            self.assertEqual(output.call_count, 4)
            self.assertIn("界面通过 1/1", output.call_args.args[0])
            self.assertNotIn("当前界面用例", output.call_args.args[0])
            for call in output.call_args_list:
                message = call.args[0]
                for text in ("private", "Test Case", "App animations", "84.58s"):
                    self.assertNotIn(text, message)
                self.assertIsNone(gate.CASE.fullmatch(message))

    def test_progress_resets_after_failure_and_never_emits_unselected_or_malformed_events(self):
        progress = parallel.TestProgress({UNIT, UI}, 0)
        with patch("builtins.print") as output:
            progress.update(UI_START + MISSED + line(UI, "failed").encode() + b"\n", 2)
            progress.update(b"", 20)
            self.assertNotIn("当前界面用例", output.call_args.args[0])
            self.assertFalse(progress.results)
            progress.update(UI_START, 21)
            progress.update(b"", 40)
            self.assertIn("已观察 19 秒 · 未收到动画完成通知 0 次", output.call_args.args[0])
            progress.update(UI_START.replace(b"testOpen", b"testPrivate") + MISSED, 41)
            progress.update(b"prefix" + UI_START + UI_START[:-2] + b"suffix\n", 42)
            progress.update(b"x" * 2048, 43)
            progress.update(UI_START[:15], 44)
            progress.update(UI_START[15:] + MISSED, 45)
            progress.update(b"", 60)
            message = output.call_args.args[0]
            self.assertNotIn("当前界面用例", message)
            self.assertNotIn("testPrivate", message)
            self.assertNotIn("未收到动画完成通知", message)
            progress.update(UI_START + MISSED.replace(b"84.58s", b"private"), 61)
            progress.update(b"", 80)
            self.assertIn(f"当前界面用例 {UI} · 已观察 19 秒 · 未收到动画完成通知 0 次", output.call_args.args[0])

    def test_progress_does_not_hide_split_errors_or_change_the_exit_code(self):
        with tempfile.TemporaryDirectory() as directory, patch("subprocess.Popen") as spawn, \
                patch.object(parallel, "time") as clock, patch("builtins.print") as output:
            log = Path(directory) / "lane-0.log"
            child = spawn.return_value
            child.pid, child.returncode = 123, 65
            child.poll.side_effect = [None, None, None, 65, 65]
            chunks = iter([b"fixture: err", b"or: failed\n", b""])

            def append(_):
                clock.monotonic.return_value += 20
                with log.open("ab") as stream:
                    stream.write(next(chunks))

            clock.monotonic.return_value = 0
            clock.sleep.side_effect = append
            status = parallel.execute([("iPad", ["fixture"], log, None)], directory,
                                      lambda _: (30, 100), lambda _: None, cases={UNIT})
            self.assertEqual(status, 65)
            messages = [call.args[0] for call in output.call_args_list]
            self.assertEqual(sum("报错" in m for m in messages), 1)
            updates = [m for m in messages if "iPad 测试已运行" in m]
            self.assertEqual(len(updates), 3)
            self.assertIn("距上次测试输出 20 秒", updates[-1])
            self.assertEqual(log.read_bytes(), b"fixture: error: failed\n")

    def test_split_diagnostic_cannot_swallow_a_result_or_hide_a_duplicate(self):
        code = ("import os, sys; os.write(2, b'Invalid reflow'); os.write(1, sys.argv[1].encode()); "
                "os.write(2, b'able tokens count\\n'); os.write(2, sys.argv[2].encode())")
        result = line(UNIT) + "\n"
        with tempfile.TemporaryDirectory() as folder, patch("builtins.print"):
            for index, extra in enumerate(("", result)):
                log = Path(folder) / f"lane-{index}.log"
                command = [sys.executable, "-I", "-c", code, result, extra]
                status = parallel.execute([("iPad", command, log, None)], folder,
                                          lambda _: (30, 100), lambda _: None, cases={UNIT})
                self.assertEqual(status, 0)
                self.assertIn("Invalid reflowable tokens count", log.read_text())
                if extra:
                    with self.assertRaises(ValueError):
                        parallel.validate_log(log, summary(1), {UNIT}, print)
                else:
                    parallel.validate_log(log, summary(1), {UNIT}, print)
        with self.assertRaises(ValueError):
            gate.validate(summary(1), ["garbled" + result], {UNIT})

    def test_progress_never_joins_fragments_from_different_streams(self):
        progress = parallel.TestProgress({UNIT}, 0)
        record = (line(UNIT) + "\n").encode()
        progress.update(record[:12], 1, "out")
        progress.update(record[12:], 2, "err")
        self.assertFalse(progress.results)
        progress.update(record[12:], 3, "out")
        self.assertEqual(progress.results, {UNIT: "passed"})

    def test_one_device_runs_the_exact_selection(self):
        cases = gate.inventory()
        self.assertTrue(gate.sample() <= cases)
        self.assertNotIn(gate.LIVE, cases)
        for only in [[], ["MilesWriteUITests/WritingTests", UNIT], [UNIT]]:
            filters = ["-only-testing:" + c for c in only] + [LIVE_SKIP]
            expected = {c for c in cases if not only or any(c == v or c.startswith(v + "/") for v in only)}
            self.assertEqual(parallel.selected_cases(filters, cases), expected)
        for invalid in ([], ["-only-testing:unknown", LIVE_SKIP], [LIVE_SKIP, LIVE_SKIP]):
            with self.assertRaises(ValueError):
                parallel.selected_cases(invalid, cases)

    def test_exact_outcomes_no_duplicate_or_new_skip(self):
        passed = [line(UNIT), line(UI)]
        cases = {UNIT, UI}
        self.assertEqual(gate.validate(summary(2), passed, cases), [])
        self.assertEqual(gate.validate(summary(3, 1), passed + [line(gate.WIDGET, "skipped")],
                                       cases | {gate.WIDGET}), [gate.WIDGET])
        for info, lines in [(summary(2), passed[:1]), (summary(2), passed + passed),
                            (summary(2), [line(UNIT), line(gate.WIDGET)]),
                            (summary(3), passed + [line(gate.WIDGET)]),
                            (summary(2, 1), [line(UI, "skipped"), line(UNIT)]),
                            (summary(1), passed), (dict(summary(2), failedTests=1), passed),
                            (dict(summary(2), expectedFailures=1), passed)]:
            with self.assertRaises(ValueError):
                gate.validate(info, lines, cases)

    def test_no_extra_device_compiler_when_two_runners_enabled(self):
        with patch.dict(os.environ, MILES_SIM_POOL="true"):
            self.assertFalse(parallel.device_capacity((36, 100)))

    def test_branch_paths_are_bounded_and_stable(self):
        self.assertTrue(all(0 <= mac_slots.slot(str(i)) < 4 for i in range(100)))
        with tempfile.TemporaryDirectory() as d:
            root = Path(d) / "review/Xcode-27C47"
            root.mkdir(parents=True)
            with patch("mac_slots.shutil.disk_usage") as usage:
                usage.return_value.free = 100 * parallel.GIB
                p = mac_slots.select(root, dict(GITHUB_HEAD_REF="topic/test"))
                self.assertEqual(p.parent, root)
                self.assertEqual(p, mac_slots.select(root, dict(GITHUB_REF="refs/heads/topic/test")))
                usage.return_value.free = 89 * parallel.GIB
                self.assertEqual(mac_slots.select(root, dict(GITHUB_HEAD_REF="topic/test")), root)
                (p / "simulator/DerivedData/Build").mkdir(parents=True)
                usage.return_value.free = 80 * parallel.GIB
                self.assertEqual(mac_slots.select(root, dict(GITHUB_HEAD_REF="topic/test")), p)
                usage.return_value.free = 79 * parallel.GIB
                self.assertEqual(mac_slots.select(root, dict(GITHUB_HEAD_REF="topic/test")), root)

    def test_receipt_non_transitive_and_bound_to_pr_merge(self):
        repo = dict(id=gate.REPO_ID, full_name=gate.REPO, private=False)
        user = dict(login=gate.OWNER)
        pr = dict(number=9, merged_at="now", merge_commit_sha=D, head=dict(repo=repo, sha=B),
                  base=dict(repo=repo, ref="main"))
        run = dict(id=30, run_attempt=2, event="pull_request", path=".github/workflows/ios.yml",
                   status="completed", conclusion="success", head_sha=B, repository=repo,
                   head_repository=repo, actor=user, triggering_actor=user)
        job = dict(name="simulator", run_id=30, head_sha=B, status="completed", conclusion="success",
                   steps=[dict(name=k, conclusion="success") for k in ("Test on iPad simulator", "Upload full PR receipt")])
        proof = dict(version=1, run=30, attempt=2, pr=9, base=A, head=B, merge=C, inputs=dict(tree=TREE), skipped=[])
        def get(path, binary=False):
            if binary:
                out = io.BytesIO()
                with zipfile.ZipFile(out, "w") as archive:
                    archive.writestr("offline-receipt.json", json.dumps(proof))
                return out.getvalue()
            if path.startswith("commits/"):
                return [pr]
            if path.startswith("actions/workflows/"):
                return dict(workflow_runs=[run])
            if "/jobs?" in path:
                return dict(jobs=[job])
            if "/artifacts?" in path:
                return dict(artifacts=[dict(name="offline-pr-2", expired=False, size_in_bytes=512, id=1)])
            return dict(sha=C, tree=dict(sha=TREE), parents=[dict(sha=A), dict(sha=B)])
        self.assertEqual(gate.candidate(D, A, TREE, get), proof)
        for item, field, val in [(run, "event", "push"), (job, "steps", []), (run, "conclusion", "cancelled"),
                                 (run, "head_repository", dict(repo, id=123)), (run, "triggering_actor", None),
                                 (proof, "base", C), (proof, "attempt", 1), (proof, "skipped", [UNIT]),
                                 (proof, "merge", A), (pr, "merge_commit_sha", C), (proof, "pr", 11)]:
            with patch.dict(item, {field: val}), self.assertRaises(ValueError):
                gate.candidate(D, A, TREE, get)
        with self.assertRaises(ValueError):
            gate.candidate(D, A, B, get)

        # The old successful job and receipt are still readable if a new
        # attempt or another PR run on the same head starts during the lookup.
        for latest in [[], [dict(run, run_attempt=3)], [dict(run, id=31)],
                       [dict(run, status="in_progress", conclusion=None)],
                       [dict(run, conclusion="failure")], [dict(run, triggering_actor=None)],
                       [dict(run, head_sha=A)], [dict(run, path=".github/workflows/other.yml")]]:
            merge_checked = False

            def changed_after_merge(path, binary=False):
                nonlocal merge_checked
                if merge_checked and path.startswith("actions/workflows/"):
                    self.assertEqual(path, f"actions/workflows/ios.yml/runs?event=pull_request&head_sha={B}&per_page=1")
                    return dict(workflow_runs=latest)
                if path == f"git/commits/{C}":
                    merge_checked = True
                return get(path, binary)

            with self.subTest(latest=latest):
                with self.assertRaises(ValueError):
                    gate.candidate(D, A, TREE, changed_after_merge)
                self.assertTrue(merge_checked, "the original receipt must reach the merge lookup")

    def test_main_only_and_changed_dependencies_fail_closed(self):
        with tempfile.TemporaryDirectory() as d:
            receipt = Path(d) / "proof"
            receipt.write_text(json.dumps(dict(run=30, inputs=dict(packages="original"))))
            with patch.dict(os.environ, GITHUB_EVENT_NAME="push", GITHUB_REF="refs/heads/main",
                            GITHUB_REPOSITORY=gate.REPO, MILES_PRIOR_RECEIPT=str(receipt)), patch.object(
                            gate, "inputs", return_value=dict(packages="original")) as stamp:
                self.assertEqual(gate.promotion(), 30)
                with patch.dict(os.environ, GITHUB_REF="refs/tags/ios-v1"):
                    self.assertIsNone(gate.promotion())
                stamp.return_value = dict(packages="changed")
                self.assertIsNone(gate.promotion())
