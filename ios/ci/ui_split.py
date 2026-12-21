"""Same-attempt handoff between the two Mac listeners. Products stay on this host."""
from contextlib import contextmanager
from datetime import datetime
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time

from cached_xcodebuild import free_space, report, watched
from native_slot import ROOT
from offline_gate import CASE, REPO, REPO_ID, inventory, number, oid, require, validate
from recheck_pair import interval
from recheck_products import product_digest
from sim_products import fingerprint, validate_products
from test_shards import digest, read_json
from ui_priority import PAPER_TEXT, UI

SETTINGS = "MilesWriteUITests/SettingsNavigationTests/"


def peer_cases(cases):
    # Keep paper text on the same iPad as the shelf keyboard interactions.
    # Exchange a similarly timed, independently seeded cancellation case.
    pending = UI + "HomeTests/testCancellingARealPendingNotebookReturnsToShelfAndKeepsTheNextNotebook"
    return {c for c in cases if (c.startswith(SETTINGS) and c != PAPER_TEXT) or c == pending}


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
def offer(derived, selected, report):
    # Only the producer creates and finally removes this attempt's directory.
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
            atomic(path / "offer.json", manifest)
            report(f"同次编译已就绪，一号可接手 {len(selected)} 项界面测试。")
        except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
            report(f"未能准备分片（{type(error).__name__}），单机执行原范围。")
            yield None
            return
        yield path, manifest
    finally:
        if owned is not None:
            shutil.rmtree(owned)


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


def collect(ticket, selected, local_log, report):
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
    # Feed only the original verified case records to the full-suite gate.
    for line in lines:
        print(line)
    return result["summary"]


def wait_for_offer():
    path = exchange()
    # Do not boot an iPad while the primary is still building or testing priority cases.
    deadline = time.monotonic() + 25 * 60
    poll = 0
    while time.monotonic() < deadline:
        if path.resolve() == path and (path / "offer.json").is_file():
            with open(os.environ["GITHUB_OUTPUT"], "a") as output:
                print("available=true", file=output)
            return
        if time.monotonic() >= poll:
            poll = time.monotonic() + 20
            try:
                job = subprocess.check_output([
                    "gh", "api", f"repos/{REPO}/actions/runs/{os.environ['GITHUB_RUN_ID']}/attempts/"
                    f"{os.environ['GITHUB_RUN_ATTEMPT']}/jobs", "--jq",
                    '.jobs[]|select(.name=="simulator")|.status'], text=True, timeout=8).strip()
                if job == "completed":
                    break
            except (OSError, subprocess.SubprocessError):
                report("无法查询模拟器作业，仍以本次分片文件为准。")
        time.sleep(2)
    report("没有可接手的分片，测试范围由模拟器作业负责。")


def scratch_products(directory):
    # The runner exposes an alias under its home. Resolve the trusted scratch
    # parent first so the product validator still rejects all escaping links.
    root = Path(directory).resolve(strict=True)
    require(root.is_relative_to(Path(os.environ["RUNNER_TEMP"]).resolve(strict=True))
            and root.is_relative_to(ROOT.parent), "outside this job's CI scratch directory")
    return root / "Products"


def peer(device, out):
    import parallel_gate
    import ui_priority
    path = exchange()
    require(os.environ["MILES_GATE_HELD"] == "1" and path.resolve() == path, "outside slot")
    if not take(path, "peer"):
        report("二号已收回分片，不重复执行。")
        return 0
    manifest = read_json(path / "peer.json")
    record = dict(source=digest(manifest), status=1)
    try:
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
        atomic(path / "done.json", record)


if __name__ == "__main__":
    def stop(*_):
        raise KeyboardInterrupt
    signal.signal(signal.SIGTERM, stop)
    if sys.argv[1:] == ["wait"]:
        wait_for_offer()
    else:
        sys.exit(peer(sys.argv[1], Path(sys.argv[2])))
