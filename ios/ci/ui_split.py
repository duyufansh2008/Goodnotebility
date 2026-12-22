"""Same-attempt handoff between the two Mac listeners. Products stay on this host."""
from contextlib import contextmanager
from datetime import datetime
import json
import os
from pathlib import Path
import re
import shutil
from statistics import median
import signal
import subprocess
import sys
import tempfile
import time

from cached_xcodebuild import free_space, report, watched
from native_slot import ROOT, admission_busy
from offline_gate import CASE, REPO, REPO_ID, inventory, number, oid, require, validate
from recheck_pair import interval
from recheck_products import product_digest
from sim_products import fingerprint, validate_products
from test_shards import digest, read_json
from ui_priority import PAPER_TEXT

SETTINGS = "MilesWriteUITests/SettingsNavigationTests/"


def peer_cases(cases):
    # Coordinate-based paper and shelf interactions stay on the build runner.
    return {c for c in cases if c.startswith(SETTINGS) and c != PAPER_TEXT}


# These timings affect only distribution. Never use them to skip a method.
UI = "MilesWriteUITests/"
DURATION = re.compile(r"\(([0-9]+(?:\.[0-9]+)?) seconds?\)\.$")
STARTUP = 60  # peer checkout, temporary iPad boot and test runner startup


def history_path():
    # Each runner owns its package root, shared across its four review slots.
    packages = os.environ.get("MILES_PACKAGE_CACHE_PATH")
    if not packages:
        return None
    root = Path(packages).parent
    if (root.parent.name != "review" or root.name != "Xcode-27C47"
            or root.resolve() != root or not root.is_dir()):
        return None
    return root / "ui-seconds.json"


def read_times(path, cases):
    if not path or path.is_symlink() or not path.is_file() or path.stat().st_size > 65536:
        return {}
    data = read_json(path)
    if not isinstance(data, dict):
        return {}
    return {case: values for case, values in data.items() if case in cases and case.startswith(UI)
            and isinstance(values, list) and 0 < len(values) <= 5
            and all(type(v) in (float, int) and 0 < v <= 600 for v in values)}


def record_times(logs, peer_lines, cases, report):
    try:
        path = history_path()
        if not path:
            return
        times = read_times(path, cases)
        lines = list(peer_lines)
        for log in logs:
            with log.open(errors="replace") as stream:
                lines.extend(line.rstrip() for line in stream if line.startswith("Test Case '-[MilesWriteUITests."))
        for line in lines:
            result = CASE.fullmatch(line)
            duration = DURATION.search(line)
            if result and result[4] == "passed" and duration:
                case = "/".join(result.group(1, 2, 3))
                seconds = float(duration[1])
                if case in cases and case.startswith(UI) and 0 < seconds <= 600:
                    times[case] = (times.get(case, []) + [seconds])[-5:]
        if times:
            with tempfile.NamedTemporaryFile(dir=path.parent, mode="w", delete=False) as tmp:
                json.dump(times, tmp)
            os.replace(tmp.name, path)
    except (OSError, ValueError, RuntimeError, RecursionError):
        report("无法保存界面耗时，不影响本轮核验。")


def schedule(cases, report):
    if os.environ.get("MILES_UI_LISTENER_ENDED") == "true":
        report("本次监听已结束，一号未接单。二号在同一组执行剩余用例。")
        return set(), None
    allowed = peer_cases(cases)
    ui = {case for case in cases if case.startswith(UI)}
    if not allowed or not ui - allowed:
        return set(), None
    try:
        history = read_times(history_path(), ui)
    except (OSError, ValueError, RuntimeError, RecursionError):
        history = {}
    if len(history) < 0.8 * len(ui):
        report("界面耗时样本不足，沿用固定设置分片。")
        return allowed, None
    costs = {case: median(history.get(case, [30])) for case in ui}
    # Only move eligible settings tests. Minimize the slower lane, counting
    # the second iPad startup once. Keep paper, shelf and writing on the primary.
    local, other = sum(costs[c] for c in sorted(ui)), STARTUP
    selected = set()
    for case in sorted(allowed, key=lambda c: (-costs[c], c)):
        seconds = costs[case]
        if max(local - seconds, other + seconds) < max(local, other):
            selected.add(case)
            local -= seconds
            other += seconds
    report(f"按近期界面耗时分配，二号约 {local:.0f} 秒，一号含启动约 {other:.0f} 秒。")
    return selected, max(0, local - STARTUP)


def listener_ended():
    """A scheduling hint only, read before the producer can publish any offer."""
    try:
        run, attempt = (number(int(os.environ[key])) for key in ("GITHUB_RUN_ID", "GITHUB_RUN_ATTEMPT"))
        head = oid(os.environ["PR_HEAD_SHA"])
        page = json.loads(subprocess.check_output([
            "gh", "api", f"repos/{REPO}/actions/runs/{run}/attempts/{attempt}/jobs?per_page=100"
        ], timeout=8))
        jobs = page["jobs"]
        if not isinstance(jobs, list) or page["total_count"] != len(jobs):
            return False
        for name, conclusion in (("ui-ready", "success"), ("ui-peer", "skipped")):
            job, = [item for item in jobs if item["name"] == name]
            if (number(job["run_id"]) != run or number(job["run_attempt"]) != attempt or job["head_sha"] != head
                    or job["status"] != "completed" or job["conclusion"] != conclusion):
                return False
        return True
    except (OSError, KeyError, TypeError, ValueError, RecursionError, subprocess.SubprocessError):
        report("无法确认监听已结束，保留本次分片调度。")
        return False


def exchange():
    env = os.environ
    require(env["GITHUB_REPOSITORY"] == REPO and env["GITHUB_REPOSITORY_ID"] == str(REPO_ID)
            and env["GITHUB_EVENT_NAME"] == "pull_request" and env["MILES_UI_SPLIT"] == "true"
            and env["MILES_SIM_POOL"] == "true" and env["GITHUB_WORKFLOW_REF"].startswith(
                REPO + "/.github/workflows/ios.yml@refs/pull/"), "not an enabled local PR")
    run, attempt = (number(int(env[key])) for key in ("GITHUB_RUN_ID", "GITHUB_RUN_ATTEMPT"))
    return ROOT / f"ui-{run}-{attempt}-{oid(env['GITHUB_SHA'])}"


def atomic(path, value):
    tmp = path.with_suffix(".new")
    with tmp.open("x") as out:
        json.dump(value, out)
    tmp.replace(path)


def identity():
    return dict(run=exchange().name, build=fingerprint(os.environ["GITHUB_SHA"]),
                cases=digest(sorted(inventory())))


def clone(source, dest):
    require(source.resolve(strict=True) == source and not dest.exists(), "indirect product path")
    subprocess.run(["/bin/cp", "-cR", str(source), str(dest)], check=True, timeout=90)
    plan, = dest.glob("*.xctestrun")
    require(plan.is_file() and not plan.is_symlink(), "missing simulator test plan")
    validate_products(dest, plan)
    return plan


@contextmanager
def offer(derived, selected, report, claim_window=None):
    # Only the producer creates this attempt's directory.
    if not selected:
        yield None
        return
    owned = None
    try:
        try:
            path = exchange()
            path.mkdir(mode=0o700)
            owned = path
            products = path / "Products"
            clone(derived / "Build/Products", products)
            manifest = dict(identity=identity(), methods=sorted(selected), products=product_digest(products))
            if claim_window is not None:
                manifest["claim_until"] = time.monotonic() + claim_window
            atomic(path / "offer.json", manifest)
            report(f"同次编译已就绪，一号可接手 {len(selected)} 项界面测试。")
        except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
            report(f"未能准备分片（{type(error).__name__}），单机执行原范围。")
            yield None
            return
        yield path, manifest
    finally:
        if owned is not None:
            # Withdraw atomically before checking ownership. A claimed peer may
            # still be cloning products or writing its result after a local failure.
            take(owned, "local")
            if (owned / "peer.json").is_file():
                leave_exchange(owned)
            else:
                shutil.rmtree(owned)


def leave_exchange(path):
    # Exactly two owners after a claim. The last one out removes the exchange.
    try:
        (path / "one-finished").mkdir()
    except FileExistsError:
        shutil.rmtree(path)


def take(path, owner):
    # Single atomic choice. An absent offer can never authorize a second execution.
    try:
        (path / "offer.json").rename(path / (owner + ".json"))
        return True
    except FileNotFoundError:
        return False


def check_peer(ticket):
    """Notice a failed peer without waiting for unrelated local suites to finish."""
    path, manifest = ticket
    if (path / "done.json").is_file():
        result = read_json(path / "done.json")
        require(result["source"] == digest(manifest) and result["status"] == 0, "peer failed or changed")


def collect(ticket, selected, local_log, report, peer_lines=None):
    path, manifest = ticket
    if take(path, "local"):
        report("一号未接单，二号在原 iPad 上执行剩余用例。")
        return None
    require(read_json(path / "peer.json") == manifest, "missing peer claim")
    finish = time.monotonic() + 900
    while not (path / "done.json").is_file():
        require(time.monotonic() < finish, "claimed shard timed out")
        time.sleep(2)
    result = read_json(path / "done.json")
    require(result["source"] == digest(manifest) and result["status"] == 0, "peer failed or changed")
    lines = result["cases"]
    require(isinstance(lines, list) and all(CASE.fullmatch(line) for line in lines), "invalid peer lines")
    validate(result["summary"], lines, selected)
    a, b = interval(local_log)
    c, d = map(datetime.fromisoformat, result["interval"])
    require(a < b and c < d, "invalid XCTest timestamps")
    overlap = max(0, (min(b, d) - max(a, c)).total_seconds())
    report(f"两台 iPad 的界面 XCTest 实际重叠 {overlap:.2f} 秒，一号通过 {len(selected)} 项。")
    if peer_lines is not None:
        peer_lines.extend(lines)
    # Feed only the original verified case records to the full-suite gate.
    for line in lines:
        print(line)
    return result["summary"]


def expired(path):
    try:
        until = read_json(path / "offer.json").get("claim_until")
        return type(until) in (float, int) and time.monotonic() >= until
    except (OSError, ValueError, AttributeError):
        return True  # Leave an unreadable or withdrawn offer with the producer.


def wait_for_offer():
    path = exchange()
    # Do not boot an iPad while the primary is still building or testing priority cases.
    deadline = time.monotonic() + 25 * 60
    poll = 0
    queued_since = None
    waiting_for_slot = False
    started = False
    while (now := time.monotonic()) < deadline:
        if path.resolve() == path and (path / "offer.json").is_file():
            if expired(path):
                report("剩余时间不足以启动分片，由二号补齐。")
                return
            if admission_busy(ROOT):
                if not waiting_for_slot:
                    report("原生启动锁正忙，等待可用时段，暂不排入分片作业。")
                    waiting_for_slot = True
                time.sleep(2)
                continue
            if not (path / "offer.json").is_file() or expired(path):
                report("交接已结束，由二号负责原范围。")
                return
            with open(os.environ["GITHUB_OUTPUT"], "a") as output:
                print("available=true", file=output)
            return
        if waiting_for_slot:
            report("二号已收回分片，无需排入接手作业。")
            return
        if now >= poll:
            poll = now + 20
            try:
                job = subprocess.check_output([
                    "gh", "api", f"repos/{REPO}/actions/runs/{os.environ['GITHUB_RUN_ID']}/attempts/"
                    f"{os.environ['GITHUB_RUN_ATTEMPT']}/jobs", "--jq",
                    '.jobs[]|select(.name=="simulator")|.status'], text=True, timeout=8).strip()
            except (OSError, subprocess.SubprocessError):
                job = None
                report("无法查询模拟器作业，仍以本次分片文件为准。")
            if job == "completed":
                break
            # Release the only listener after a minute of confirmed queueing.
            # A missing response breaks the streak. Never give up on a running build.
            if job == "in_progress":
                started = True
            if started or job not in ("queued", "pending", "waiting"):
                queued_since = None
            elif queued_since is None:
                queued_since = now
            elif now - queued_since >= 60:
                if path.resolve() == path and (path / "offer.json").is_file():
                    continue  # The offer arrived during the API request.
                report("本轮模拟器已连续排队一分钟，释放监听名额。二号将执行全部选定用例。")
                return
        time.sleep(2)
    report("没有可接手的分片，测试范围由模拟器作业负责。")


def scratch_products(directory):
    # The runner exposes an alias under its home. Resolve the trusted scratch
    # parent first so the product validator still rejects all escaping links.
    root = Path(directory).resolve(strict=True)
    require(root.is_relative_to(Path(os.environ["RUNNER_TEMP"]).resolve(strict=True))
            and root.is_relative_to(ROOT.parent), "outside this job's CI scratch directory")
    return root / "Products"


def peer_expired():
    # Never claim here. Only peer() can take ownership after resource admission.
    path = exchange()
    require(path.parent.is_dir() and path.resolve() == path and not (path / "offer.json").is_symlink(),
            "invalid exchange path")
    if not expired(path):
        return False
    report("一号排队期间分片已过期或被收回，无需启动临时 iPad。")
    return True


def peer(device, out):
    import parallel_gate
    import ui_priority
    path = exchange()
    require(os.environ["MILES_GATE_HELD"] == "1" and path.resolve() == path, "outside slot")
    if expired(path) or not take(path, "peer"):
        report("分片已过接手时间或已由二号收回，不重复执行。")
        return 0
    record = dict(source=None, status=1)
    try:
        manifest = read_json(path / "peer.json")
        record["source"] = digest(manifest)
        require(identity() == manifest["identity"], "peer checkout mismatch")
        cases = set(manifest["methods"])
        require(cases and cases <= inventory() and peer_cases(cases) == cases
                and sorted(cases) == manifest["methods"], "unexpected peer selection")
        with tempfile.TemporaryDirectory(dir=os.environ["RUNNER_TEMP"]) as tmp:
            products = scratch_products(tmp)
            plan = clone(path / "Products", products)
            require(product_digest(products) == manifest["products"], "different simulator products")
            for action in ("boot", "bootstatus"):
                if watched(["xcrun", "simctl", action, device], products, action, timeout=180):
                    return 1
            args = ["-xctestrun", str(plan), "-destination", "platform=iOS Simulator,id=" + device]
            log = out / "peer.log"
            status, summary = parallel_gate.stage(products, out / "Peer.xcresult", args, log,
                                                   parallel_gate.only(cases), cases, free_space, report)
            if status:
                ui_priority.remember(ui_priority.indexes(), [log])
                return status
            with log.open(errors="replace") as stream:
                lines = [line.rstrip("\r\n") for line in stream if CASE.fullmatch(line.rstrip("\r\n"))]
            record.update(summary=summary, cases=lines, interval=[t.isoformat() for t in interval(log)])
            record["status"] = 0
            return 0
    finally:
        try:
            atomic(path / "done.json", record)
        finally:
            leave_exchange(path)


if __name__ == "__main__":
    def stop(*_):
        raise KeyboardInterrupt
    signal.signal(signal.SIGTERM, stop)
    if sys.argv[1:] == ["wait"]:
        wait_for_offer()
    elif sys.argv[1:] == ["listener"]:
        if listener_ended():
            with open(os.environ["GITHUB_OUTPUT"], "a") as output:
                print("ended=true", file=output)
    elif sys.argv[1:] == ["preflight"]:
        if peer_expired():
            with open(os.environ["GITHUB_OUTPUT"], "a") as output:
                print("expired=true", file=output)
    else:
        sys.exit(peer(sys.argv[1], Path(sys.argv[2])))
