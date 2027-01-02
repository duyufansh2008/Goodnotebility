"""Validate every selected test on the sole device owned by this job."""
from contextlib import nullcontext
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time

from offline_gate import CASE, LIVE, inventory, promotion, require, sample, validate

GIB = 1024**3
UI = "MilesWriteUITests/"
APP_LOG = (
    rb"[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{6}[+-][0-9]{4} "
    rb"MilesWrite\[(?P<pid>[0-9]+):[0-9]+\] ")
RECOGNIZER_MESSAGE = rb"\[RemoteRecognizer\] Remote connection to handwritingd was invalidated"
RECOGNIZER = re.compile(APP_LOG + RECOGNIZER_MESSAGE + rb"\r?\n")
SINGLE_NOTICE = re.compile(APP_LOG + rb"(?:" + RECOGNIZER_MESSAGE +
    rb"|\[General\] retrieving stroke identifier gave nil or invalid result\. Encoded stroke identifier: "
    rb"\{length = [0-9]+, bytes = 0x(?:[0-9a-f]{8} ){4}\.\.\. [0-9a-f]{8} [0-9a-f]{8} \}"
    rb"|\[TextTransform\] Error: Unable to build an alphashape for point set with [0-9]+ points, alpha = [0-9]+\.[0-9]{2})\Z")
PASS_END = re.compile(rb"\]' passed \([0-9]+(?:\.[0-9]+)? seconds?\)\.\Z")
REFLOW = re.compile(APP_LOG +
    rb"\[TextTransform\] Invalid reflowable tokens count: "
    rb"result tokens:[0-9]+ reflowable tokens:[0-9]+\Z")


def device_capacity(free):
    if os.environ.get("MILES_SERIAL") == "true" or os.environ.get("MILES_SIM_POOL") == "true":
        return False
    try:
        values = subprocess.check_output(["/usr/sbin/sysctl", "-n", "hw.physicalcpu", "hw.memsize",
                                          "kern.memorystatus_vm_pressure_level"], text=True, timeout=5)
        cores, memory, pressure = map(int, values.split())
        return (cores >= 6 and memory >= 16 * GIB and pressure == 1 and os.getloadavg()[0] <= cores * .85
                and free[0] >= 28 and free[1] >= 48)
    except (OSError, ValueError, subprocess.SubprocessError):
        return False


def selected_cases(selectors, available):
    only = [s.removeprefix("-only-testing:") for s in selectors if s.startswith("-only-testing:")]
    require([s for s in selectors if not s.startswith("-only-testing:")] == ["-skip-testing:" + LIVE],
            "unexpected offline exclusions")
    expected = set()
    for key in only:
        group = {c for c in available if c == key or c.startswith(key + "/")}
        require(group and not (group & expected), "empty or overlapping selection")
        expected |= group
    if not only:
        expected = available
    return expected


def separate(first, second):
    """Undo exactly one write nested in another. Preserve both records and their terminators."""
    if (len(first) + len(second) > 1024 or b"Test Case " not in first
            or not first.endswith(b"\n") or not second.endswith(b"\n")):
        return None
    a, b = first[:-1].removesuffix(b"\r"), second[:-1].removesuffix(b"\r")
    if not b:
        return None
    if (match := SINGLE_NOTICE.search(a)) and match.start():
        # A recognizer message split the suite name (#484).
        case = a[:match.start()] + b
        if not PASS_END.search(case):
            return None
        left, right = match.group(), case
    elif (start := a.find(b"Test Case ")) > 0 and SINGLE_NOTICE.fullmatch(a[:start] + b):
        # A complete pass split the TextTransform component name (#504).
        case = a[start:]
        if not PASS_END.search(case):
            return None
        left, right = case, a[:start] + b
    elif (match := REFLOW.search(a)) and match.start():
        # A complete diagnostic interrupted a test record, even inside its method name.
        case = a[:match.start()] + b
        left, right = match.group(), case
    elif (start := a.find(b"Test Case ")) > 0 and REFLOW.fullmatch(a[:start] + b):
        # A complete test record interrupted the diagnostic.
        case = a[start:]
        left, right = case, a[:start] + b
    else:
        return None
    if not case.isascii() or not CASE.fullmatch(case.decode("ascii")):
        return None
    return left + first[len(a):] + right + second[len(b):]


def recognizer_interruption(first, second, stream):
    """Disentangle a pass and a bounded run of same-process recognizer messages."""
    split = first.find(b"Test Case ")
    if len(first) + len(second) > 1024 or not 0 <= split < len(b"YYYY-MM-DD HH:MM:SS.ffffff+zzzz"):
        return None
    notice = RECOGNIZER.fullmatch(second)
    if not notice:
        return None
    # A burst can begin inside the method name itself (main after #496).
    # The first notice then lives on the first line, not the second.
    embedded = RECOGNIZER.search(first) if not split else None
    if embedded and (embedded["pid"] != notice["pid"]
                     or not re.search(rb" test[A-Za-z0-9_]+\Z", first[:embedded.start()])):
        return None
    start = stream.tell()
    notices = [second]
    tail = stream.readline(1025)
    if split or embedded:
        limit = 31 if embedded else 32
        while (len(notices) < limit and len(tail) <= 1024 and (extra := RECOGNIZER.fullmatch(tail))
               and extra["pid"] == notice["pid"]):
            notices.append(tail)
            tail = stream.readline(1025)
    pair = separate(first, tail)
    if embedded:
        # separate() requires a complete, timed pass for this exact notice.
        if not pair or not re.match(rb"[A-Za-z0-9_]", tail):
            stream.seek(start)
            return None
    elif split:
        # A complete passing case split the reflow timestamp, followed by
        # recognizer notices and the rest of that timestamp.
        reflow = REFLOW.fullmatch(first[:split] + tail.removesuffix(b"\n").removesuffix(b"\r"))
        passed = first[split:]
    else:
        # A complete reflow diagnostic and one recognizer notice split the
        # passing case immediately before its duration.
        reflow = REFLOW.search(first.removesuffix(b"\n").removesuffix(b"\r"))
        if (not reflow or not first[:reflow.start()].endswith(b"]' passed")
                or len(first) + len(second) + len(tail) > 1024):
            stream.seek(start)
            return None
        passed = first[:reflow.start()] + tail
    if not embedded and (not pair or not reflow or notice["pid"] != reflow["pid"]
                         or not re.search(rb"\]' passed \([0-9]+(?:\.[0-9]+)? seconds?\)\.\r?\n\Z", passed)):
        stream.seek(start)
        return None
    end = pair.index(b"\n") + 1
    return pair[:end] + b"".join(notices) + pair[end:]


def nested_records(first, stream):
    """Handle a buffered sequence of complete records inside one diagnostic timestamp."""
    # Only the observed split after the year, followed by a complete result.
    if (not first.startswith(b"Test Case ", 4) or not first[:4].isdigit()
            or not first.endswith(b"\n") or len(first) > 1024 or not first.isascii()
            or not CASE.fullmatch(first[4:].removesuffix(b"\n").removesuffix(b"\r").decode("ascii"))):
        return None
    start = stream.tell()
    records = [first[4:]]
    # The diagnostic must resume after complete started/passed pairs. No
    # searching past other output, failed tests, incomplete cases or retries.
    for _ in range(32):
        line = stream.readline(1025)
        if len(line) > 1024 or not line.endswith(b"\n"):
            break
        raw = line.removesuffix(b"\n").removesuffix(b"\r")
        if len(records) > 1 and REFLOW.fullmatch(first[:4] + raw):
            return b"".join(records) + first[:4] + line
        if not raw.startswith(b"Test Case ") or not raw.endswith(b" started."):
            break
        result = stream.readline(1025)
        if len(result) > 1024 or not result.isascii() or not result.endswith(b"\n"):
            break
        body = result.removesuffix(b"\n").removesuffix(b"\r")
        if not body.startswith(raw.removesuffix(b"started.") + b"passed ") or not CASE.fullmatch(body.decode("ascii")):
            break
        records.extend((line, result))
    stream.seek(start)
    return None


def interruptions(log):
    previous = b""
    with log.open("rb") as stream:
        for line in stream:
            pair = separate(previous, line)
            if not pair and b"[RemoteRecognizer]" in line and b"Test Case " in previous:
                pair = recognizer_interruption(previous, line, stream)
            if not pair and line.startswith(b"Test Case ", 4):
                pair = nested_records(line, stream)
            if pair:
                yield stream.tell() - len(pair), pair
                previous = b""
            else:
                previous = line


def valid_notice(notice, kind):
    """A runtime warning may carry a source reference, never a test result."""
    if (not isinstance(notice, dict) or notice.get("nodeType") != kind
            or not isinstance(notice.get("name"), str) or not notice["name"]):
        return False
    if set(notice) == {"nodeType", "name"}:
        return True
    location = notice.get("sourceLocation")
    return (kind == "Runtime Warning" and set(notice) == {"nodeType", "name", "sourceLocation"}
            and isinstance(location, dict) and set(location) == {"filePath", "lineNumber"}
            and isinstance(location["filePath"], str) and location["filePath"].endswith(".swift")
            and type(location["lineNumber"]) is int and location["lineNumber"] > 0)


def verify_methods(result, cases, skipped):
    """Cross-check the entire mixed UI/unit stage, including the allowed probe, in the same bundle."""
    from test_shards import SELECTOR, unique
    tree = json.loads(subprocess.check_output(
        ["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", str(result)]),
        object_pairs_hook=unique)
    observed = set()

    def children(node, kind):
        require(isinstance(node, dict) and node.get("nodeType") == kind and node.get("result") == "Passed",
                f"missing or non-passing xcresult {kind}")
        nodes = node.get("children")
        require(isinstance(nodes, list) and nodes and all(isinstance(child, dict) for child in nodes),
                f"invalid xcresult {kind} children")
        return nodes

    def visit(suite, target):
        for node in children(suite, "Test Suite"):
            if node.get("nodeType") == "Test Suite":
                visit(node, target)
                continue
            identifier = node.get("nodeIdentifier")
            method = SELECTOR.fullmatch(identifier) if isinstance(identifier, str) else None
            require(node.get("nodeType") == "Test Case" and method and method[1] == suite.get("name")
                    and method[2] + "()" == node.get("name"), "invalid xcresult case")
            case = f"{target}/{method[1]}/{method[2]}"
            status = "Skipped" if case in skipped else "Passed"
            require(node.get("nodeIdentifierURL") == "test://com.apple.xcode/MilesWrite/" + case
                    and case in cases and case not in observed and node.get("result") == status,
                    "xcresult method, status or repetition differs from XCTest log")
            notices = node.get("children", [])
            kind = "Skip Message" if status == "Skipped" else "Runtime Warning"
            require(isinstance(notices, list) and all(valid_notice(n, kind) for n in notices)
                    and (status != "Skipped" or len(notices) == 1), "unexpected xcresult case children")
            observed.add(case)

    plans = tree.get("testNodes") if isinstance(tree, dict) else None
    require(isinstance(plans, list) and len(plans) == 1, "expected one xcresult plan")
    targets = {case.split("/", 1)[0] for case in cases}
    for bundle in children(plans[0], "Test Plan"):
        target = bundle.get("name")
        require(target in targets, "unexpected or duplicate xcresult bundle")
        targets.remove(target)
        for suite in children(bundle, "UI test bundle" if target == "MilesWriteUITests" else "Unit test bundle"):
            visit(suite, target)
    require(observed == cases and not targets, "missing xcresult methods")


def validate_log(log, summary, cases, report, result=None):
    edits = list(interruptions(log)) if result else []
    if edits:
        # Only permute bytes within the matched records. Publish the derived log
        # for the peer, timing and final receipt readers after BOTH gates pass.
        original = log.with_suffix(".raw.log")
        with tempfile.TemporaryDirectory(dir=log.parent) as scratch:
            candidate = Path(scratch) / log.name
            shutil.copyfile(log, candidate)
            with candidate.open("r+b") as out:
                for offset, pair in edits:
                    out.seek(offset)
                    out.write(pair)
            with candidate.open(errors="replace") as lines:
                skipped = validate(summary, lines, cases)
            verify_methods(result, cases, skipped)
            os.link(log, original)
            candidate.replace(log)
        report(f"已对照 {Path(result).name} 逐项核对，从 {original.name} 分离了 {len(edits)} 条穿插的 "
               f"手写系统诊断。{log.name} 和下方输出使用分离后的记录。")
    else:
        with log.open(errors="replace") as lines:
            skipped = validate(summary, lines, cases)
    report(f"iPad 核对 {len(cases)} 项，通过 {summary['passedTests']} 项，跳过 {len(skipped)} 项")
    for case in skipped:
        report(f"独立文件保护探测未通过，未运行 {case}")


def device_env():
    env = dict(os.environ)
    root = Path(env["MILES_DEVICE_CACHE"])
    for key, path in (("MILES_PACKAGE_CACHE_PATH", root / "packages"),
                      ("CLANG_MODULE_CACHE_PATH", root / "modules")):
        path.mkdir(parents=True, exist_ok=True)
        env[key] = str(path)
    env["MILES_LOW_PRIORITY_DEVICE"] = "1"
    env.pop("MILES_SIMULATOR_CACHE", None)
    return env


class TestProgress:
    """Display observed XCTest activity. The original log and xcresult remain authoritative."""
    EVENT = re.compile(r"Test Case '-\[(MilesWrite(?:UI)?Tests)\.([A-Za-z_]\w*) (test\w+)\]' "
                       r"(started|failed \([0-9]+(?:\.[0-9]+)? seconds?\))\.", re.ASCII)
    MISSED_ANIMATION = re.compile(
        rb"    t = +[0-9]+\.[0-9]{2}s App animations complete notification not received, will attempt to continue\.")

    def __init__(self, cases, start):
        self.cases = cases
        self.ui = {case for case in cases if case.startswith(UI)}
        self.results = {}
        self.partial = {}
        self.start = self.last_print = self.observed_at = start
        self.last_output = None
        self.current = None
        self.missed = 0

    def complete_lines(self, data, channel):
        # Never join streams or stitch a truncated line to a later suffix.
        prefix = self.partial.get(channel, b"")
        if prefix is None:
            _, newline, data = data.partition(b"\n")
            if not newline:
                return
            prefix = b""
        *lines, tail = (prefix + data).split(b"\n")
        self.partial[channel] = tail if len(tail) <= 1024 else None
        for raw in lines:
            if len(raw) <= 1024:
                yield raw.removesuffix(b"\r")

    def observe(self, raw, now):
        if not raw.startswith(b"Test Case "):
            if self.current and self.MISSED_ANIMATION.fullmatch(raw):
                self.missed += 1
            return
        line = raw.decode(errors="replace")
        match = CASE.fullmatch(line) or self.EVENT.fullmatch(line)
        if not match:
            return
        case = "/".join(match.group(1, 2, 3))
        state = match[4]
        if state == "started":
            # XCTest runs serially. A repeated start must not reset the observed wait.
            if case != self.current:
                self.current = case if case in self.ui and case not in self.results else None
                self.observed_at, self.missed = now, 0
            return
        if case == self.current:
            self.current = None
        if state in ("passed", "skipped") and case in self.cases:
            self.results[case] = state

    def update(self, data, now, channel=None):
        if data:
            self.last_output = now
            for raw in self.complete_lines(data, channel):
                self.observe(raw, now)
        if now - self.last_print < 20:
            return
        self.last_print = now
        minutes, seconds = divmod(int(now - self.start), 60)
        passed = {case for case, state in self.results.items() if state == "passed"}
        skipped = len(self.results) - len(passed)
        activity = ("尚未收到测试输出" if self.last_output is None else
                    f"距上次测试输出 {int(now - self.last_output)} 秒")
        if self.current:
            activity += (f" · 当前界面用例 {self.current} · 已观察 {int(now - self.observed_at)} 秒"
                         f" · 未收到动画完成通知 {self.missed} 次")
        print(f"iPad 测试已运行 {minutes} 分 {seconds:02d} 秒 · "
              f"单元通过 {len(passed - self.ui)}/{len(self.cases) - len(self.ui)} · "
              f"界面通过 {len(passed & self.ui)}/{len(self.ui)} · 跳过 {skipped} 项 · {activity}",
              flush=True)


def execute(commands, derived, free, report, *, cases, monitor=None):
    children = []
    start = time.monotonic()
    try:
        for label, command, log, env in commands:
            # A diagnostic can span writes. Sharing one file descriptor lets
            # such a write swallow a whole XCTest record in the other stream.
            errors = None if children else log.with_suffix(".stderr.log")
            with log.open("xb") as out, (errors.open("xb") if errors else nullcontext(subprocess.STDOUT)) as err:
                child = subprocess.Popen(command, stdout=out, stderr=err,
                                         env=env, start_new_session=True)
            children.append((label, child, [log, errors] if errors else [log]))
        pending = {p.pid for _, p, _ in children}
        # The first command runs XCTest. A concurrent device build has its own log.
        test_pid = children[0][1].pid
        progress = TestProgress(cases, start)
        offsets, alerted = {}, set()
        while pending:
            if monitor:
                monitor()
            for label, child, logs in children:
                if child.pid not in pending:
                    continue
                for log in logs:
                    if child.pid != test_pid and child.pid in alerted:
                        break
                    offset = offsets.get(log, 0)
                    # Retain the error detector's overlap, feed only new bytes to progress.
                    resume = max(0, offset - 256)
                    with log.open("rb") as messages:
                        messages.seek(resume)
                        data = messages.read()
                        offsets[log] = messages.tell()
                    if child.pid == test_pid:
                        progress.update(data[offset - resume:], time.monotonic(), log)
                    if child.pid not in alerted and (b": error:" in data or b"** TEST FAILED **" in data):
                        alerted.add(child.pid)
                        print(f"::error::{label} 报错，其他测试继续收集证据", flush=True)
                if child.poll() is not None:
                    pending.remove(child.pid)
                    report(f"{label} 耗时 {time.monotonic()-start:.1f} 秒，退出码 {child.returncode}")
                    if child.returncode:
                        print(f"::error::{label} 失败，保留本次日志与测试包")
            system, storage = free(derived)
            require(system >= 10 and storage >= 8, "磁盘余量不足，停止本次任务")
            if pending:
                time.sleep(2)
        return next((p.returncode for _, p, _ in children if p.returncode), 0)
    finally:
        for _, child, _ in children:
            if child.poll() is None:
                try:
                    os.killpg(child.pid, signal.SIGTERM)
                    child.wait(timeout=8)
                except subprocess.TimeoutExpired:
                    os.killpg(child.pid, signal.SIGKILL)
                    child.wait()
                except ProcessLookupError:
                    pass
        for label, _, logs in children:
            path = logs[0]
            # Preserve both streams in the original evidence file and in the
            # console. Validate the entire file, including duplicates in stderr.
            for diagnostic in logs[1:]:
                if diagnostic.stat().st_size:
                    with path.open("ab") as out, diagnostic.open("rb") as err:
                        out.write(b"\n--- xcodebuild stderr ---\n")
                        shutil.copyfileobj(err, out)
                diagnostic.unlink()
            if label == "设备编译":
                with path.open(errors="replace") as log:
                    for line in log:
                        if "error:" in line or "Verified unsigned" in line:
                            print(line, end="")


def only(cases):
    return ["-only-testing:" + c for c in sorted(cases)] + ["-skip-testing:" + LIVE]


def stage(derived, result, common, log, selectors, cases, free, report, extra=(), monitor=None):
    require(cases, "empty XCTest stage")
    cmd = ["xcodebuild", "test-without-building", *common, "-parallel-testing-enabled", "NO",
           "-resultBundlePath", str(result), *selectors]
    commands = [(f"iPad（{len(cases)} 项）", cmd, log, None), *extra]
    try:
        status = execute(commands, derived, free, report, cases=cases, monitor=monitor)
        if status:
            return status, None
        summary = json.loads(subprocess.check_output(
            ["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(result)]))
        validate_log(log, summary, cases, report, result)
        return 0, summary
    finally:
        # test.sh tees this into xcodebuild.log. Emit each line exactly once,
        # including the untouched evidence if the command or either gate fails.
        if log.is_file():
            with log.open(errors="replace") as lines:
                for line in lines:
                    print(line, end="")


def combine(records, cases):
    seen = set()
    total = dict(result="Passed", passedTests=0, failedTests=0, skippedTests=0, totalTestCount=0,
                 expectedFailures=0)
    for group, summary in records:
        require(group and not seen.intersection(group) and summary["result"] == "Passed"
                and summary["totalTestCount"] == len(group) and summary["failedTests"] == 0
                and summary["expectedFailures"] == 0, "overlapping or incomplete stages")
        seen.update(group)
        for key in total.keys() - {"result"}:
            total[key] += summary[key]
    require(seen == cases and total["passedTests"] + total["skippedTests"] == len(cases),
            "incomplete XCTest coverage")
    return total


def run(derived, result, selectors, common, free, report, *, focused=False):
    import ui_priority
    import ui_split
    out = Path(result).parent
    if focused:
        require(selectors and all(s.startswith("-only-testing:" + UI) for s in selectors),
                "expected a fixed UI diagnostic")
        selectors = [*selectors, "-skip-testing:" + LIVE]
    full = not any(s.startswith("-only-testing:") for s in selectors)
    prior = promotion() if full else None
    if prior:
        report(f"核对通过，引用同树完整验证 {prior}，本次重跑核心及组件测试")
        selectors = only(sample())
    cases = selected_cases(selectors, inventory())
    paths = [] if focused or prior else ui_priority.indexes()
    first = ui_priority.select(cases, paths, report) if paths else set()
    split = full and not prior and os.environ.get("MILES_UI_SPLIT") == "true"
    peer, window = ui_split.schedule(cases - first, report) if split else (set(), None)
    local_logs, peer_lines = [], []
    overlap = (not focused and not prior and os.environ.get("MILES_DEVICE_CACHE")
               and os.environ.get("MILES_OVERLAP") == "true" and device_capacity(free(derived))
               and os.environ.get("GITHUB_EVENT_NAME") in ("pull_request", "push")
               and not os.environ.get("GITHUB_REF", "").startswith("refs/tags/"))
    extra = []
    if overlap:
        extra.append(("设备编译", ["/usr/bin/nice", "-n", "8", "bash", "ci/package.sh", "verify"],
                      out / "device.log", device_env()))
    records = []

    def local(group, bundle, log, flags, additional=(), monitor=None):
        status, summary = stage(derived, bundle, common, log, flags, group, free, report, additional, monitor)
        if status:
            ui_priority.remember(paths, [log])
        else:
            records.append((group, summary))
            local_logs.append(log)
        return status

    if first and first != cases:
        report(f"优先执行 {len(first)} 项界面测试，失败即保留结果并停止后续分组。")
        status = local(first, out / "Priority.xcresult", out / "priority.log", only(first))
        if status:
            return status
    else:
        first.clear()
    log = out / "lane-0.log"
    with ui_split.offer(derived, peer, report, window) as ticket:
        if ticket is None:
            peer.clear()
        remaining = cases - first - peer
        flags = [*selectors, *("-skip-testing:" + c for c in sorted(first | peer))]
        report(f"本次作业使用一台 iPad，设备编译{'并行' if overlap else '独立调度'}")
        monitor = (lambda: ui_split.check_peer(ticket)) if ticket else None
        status = local(remaining, result, log, flags, extra, monitor)
        if status:
            return status
        if ticket:
            remote = ui_split.collect(ticket, peer, log, report, peer_lines)
            if remote is None:
                status = local(peer, out / "Settings.xcresult", out / "settings.log", only(peer))
                if status:
                    return status
            else:
                records.append((peer, remote))
    summary = combine(records, cases)
    if full and not prior and paths:
        ui_split.record_times(local_logs, peer_lines, cases, report)
    if len(records) > 1:
        report(f"合计核对 {len(cases)} 项，实际通过 {summary['passedTests']} 项，跳过 {summary['skippedTests']} 项。")
    (out / "lane-0.json").write_text(json.dumps(summary))
    (out / "summary.json").write_text(json.dumps(summary))
    for path in paths:
        try:
            path.unlink(missing_ok=True)
        except OSError:
            report("未能清除上次失败提示。")
    if prior:
        (out / "reused-run").write_text(str(prior))
    if overlap:
        with open(os.environ["GITHUB_OUTPUT"], "a") as outputs:
            print("device_verified=" + os.environ["GITHUB_SHA"], file=outputs)
    return 0


if __name__ == "__main__":
    # Legacy serial jobs and direct CLI runs do not enter run(). Apply the
    # identical inventory gate to their xcresult before writing any evidence.
    out = Path(sys.argv[1])
    expected = selected_cases(sys.argv[2:], inventory())
    validate_log(out / "xcodebuild.log", json.loads((out / "summary.json").read_text()),
                 expected, print, out / "Test.xcresult")
