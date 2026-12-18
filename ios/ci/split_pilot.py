"""Adapter for the manual split-XCTest workflow. No credentials or backends."""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import uuid

CI = Path(__file__).resolve().parent
IDS = {"core", "ink", "storage", "assistant", "integration", "ui"}


def die(reason):
    raise ValueError(reason)


def matrix(plan):
    rows = plan["matrix"]["include"]
    if not isinstance(rows, list) or not 1 <= len(rows) <= len(IDS):
        die("empty or oversized shard matrix")
    if any(not isinstance(row, dict) or set(row) != {"id"} or row["id"] not in IDS for row in rows):
        die("unknown shard")
    ids = {row["id"] for row in rows}
    if len(ids) != len(rows) or set(plan["shards"]) != ids or plan["mode"] != "full":
        die("not a complete, unique full-mode shard plan")
    return {"include": rows}


def select_simulator(devices, runtimes, sdk):
    # Use the existing available iPad only as a hardware/runtime template.
    # Never boot, erase, clone, or reuse that device or its user data.
    choices = []
    for runtime in runtimes["runtimes"]:
        key = runtime["identifier"]
        if not key.startswith("com.apple.CoreSimulator.SimRuntime.iOS-") or not runtime["isAvailable"]:
            continue
        if runtime["version"].split(".")[:2] != sdk.split(".")[:2]:
            continue
        for device in devices["devices"].get(key, []):
            kind = device.get("deviceTypeIdentifier", "")
            if device.get("isAvailable") and kind.startswith("com.apple.CoreSimulator.SimDeviceType.iPad"):
                choices.append((key, runtime["buildversion"], kind))
    if not choices:
        die("no available iPad matching the selected simulator SDK major/minor")
    runtime, build, kind = sorted(choices)[-1]
    return {"runtime": runtime, "build": build, "type": kind}


def all_devices():
    return json.loads(subprocess.check_output(["xcrun", "simctl", "list", "devices", "available", "--json"]))


def runtime_inventory():
    return json.loads(subprocess.check_output(["xcrun", "simctl", "list", "runtimes", "--json"]))


def sdk_version():
    return subprocess.check_output(["xcrun", "--sdk", "iphonesimulator", "--show-sdk-version"], text=True).strip()


def prefix():
    return f"split-receipt-{os.environ['GITHUB_RUN_ID']}-{os.environ['GITHUB_RUN_ATTEMPT']}-"


def collect(plan, source, dest):
    ids = [row["id"] for row in matrix(plan)["include"]]
    # Distinct artifact subdirectories: don't flatten unvalidated filenames
    # and let a duplicate overwrite another shard's receipt.
    if {p.name for p in source.iterdir()} != {prefix() + shard for shard in ids}:
        die("missing or extra shard artifact")
    dest.mkdir()
    for shard in ids:
        folder = source / (prefix() + shard)
        file = folder / f"{shard}.json"
        if folder.is_symlink() or not folder.is_dir() or list(folder.iterdir()) != [file]:
            die("unexpected shard artifact layout")
        if file.is_symlink() or not file.is_file() or file.stat().st_size > 1_000_000:
            die("unexpected receipt type or size")
        shutil.copyfile(file, dest / file.name)


def helpers(plan, shard):
    if shard not in {r["id"] for r in matrix(plan)["include"]}:
        die("shard missing from this plan")
    spec = plan["shards"][shard]
    only, skip = spec["only"], spec["skip"]
    if not isinstance(only, list) or not only or not isinstance(skip, list):
        die("empty or invalid test selection")
    if shard == "integration":
        # Xcode gives -only-testing precedence over -skip-testing. Using a
        # whole-target inclusion and nested exclusions together can re-enable
        # the network OCR case. Use the complement only; newly discovered
        # unit tests still execute, and missing/new cases fail the receipt.
        live = "MilesWriteTests/SearchTests/testLivePaddleModelsAndVerifiedCacheReuse"
        if only != ["MilesWriteTests"] or live not in skip or not all(
                isinstance(s, str) and s.startswith("MilesWriteTests/") for s in skip):
            die("unrecognized full integration exclusion plan")
        selectors = [("skip", ["MilesWriteUITests", *skip])]
    elif skip:
        die("mixed XCTest include/exclude semantics require explicit coverage")
    else:
        selectors = [("only", only)]
    args = []
    for name, filters in selectors:
        if not isinstance(filters, list) or (name == "only" and not filters):
            die("empty or invalid test filter")
        for value in filters:
            if not isinstance(value, str) or not re.fullmatch(r"MilesWrite(?:UI)?Tests(?:/[A-Za-z0-9_]+){0,2}", value):
                die("invalid XCTest filter")
            args.extend(("--" + name, value))
    return args


def check_runtime(spec):
    runtimes, devices = runtime_inventory(), all_devices()
    # Other preinstalled models on a runner need not match; the chosen
    # runtime build and hardware type must both exist, however.
    narrowed = {"devices": {spec["runtime"]: [d for d in devices["devices"].get(spec["runtime"], [])
                                              if d.get("deviceTypeIdentifier") == spec["type"]]}}
    if select_simulator(narrowed, runtimes, sdk_version()) != spec:
        die("no compatible iPad/runtime build on this runner")


def owned_name(work):
    # Unique private job directory plus attempt/shard. No preset device name
    # can authorize modifying a simulator belonging to another job.
    token = uuid.uuid5(uuid.NAMESPACE_URL, str(work.resolve())).hex[:16]
    return f"iPad-MW-split-{os.environ['GITHUB_RUN_ID']}-{os.environ['GITHUB_RUN_ATTEMPT']}-{os.environ['SHARD']}-{token}"


def create_owned(work, spec):
    marker = work / "owned-device"
    if marker.exists() or marker.is_symlink():
        die("refusing to replace an existing device lease")
    check_runtime(spec)
    device = subprocess.check_output(["xcrun", "simctl", "create", owned_name(work),
                                      spec["type"], spec["runtime"]], text=True).strip()
    if not re.fullmatch(r"[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}", device):
        die("unexpected simulator UDID")
    with marker.open("x") as out:
        out.write(device)
    return device


def check_prewarm_context():
    repo = "duyufansh2008/Goodnotebility"
    if (os.environ.get("MILES_PREWARM_SIMULATOR") != "true"
            or os.environ.get("GITHUB_REPOSITORY") != repo or os.environ.get("GITHUB_REF") != "refs/heads/main"
            or os.environ.get("GITHUB_EVENT_NAME") != "workflow_dispatch" or os.environ.get("SHARD") not in IDS
            or os.environ.get("GITHUB_WORKFLOW_REF") != f"{repo}/.github/workflows/ios-split-pilot.yml@refs/heads/main"
            or not (os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted" or os.environ.get("MILES_DISPOSABLE_MAC") == "true")):
        die("prewarm requires this manual main pilot and a disposable Mac")


def checked_lease(work, spec=None):
    marker = work / "owned-device"
    if marker.is_symlink() or not marker.is_file():
        die("missing or unsafe prewarm device lease")
    device = str(uuid.UUID(marker.read_text())).upper()
    # Include unavailable devices for cleanup; never delete an unrecognized
    # UUID even if the local marker remains after an interrupted prior run.
    inventory = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "devices", "--json"]))["devices"]
    matches = [(rt, d) for rt, ds in inventory.items() for d in ds if d.get("udid", "").upper() == device]
    if len(matches) != 1 or matches[0][1].get("name") != owned_name(work):
        die("prewarmed device is missing or belongs to another job")
    rt, sim = matches[0]
    if spec and (rt != spec["runtime"] or sim.get("deviceTypeIdentifier") != spec["type"] or not sim.get("isAvailable")):
        die("prewarmed destination no longer matches the producer")
    return device


def prewarm(work):
    check_prewarm_context()
    helpers(json.loads((work / "plan.json").read_text()), os.environ["SHARD"])
    device = create_owned(work, json.loads(os.environ["SIM_SPEC"]))
    # Request boot only. CoreSimulator performs initialization while GitHub
    # downloads products; do not detach a worker or run/install any tests here.
    subprocess.run(["xcrun", "simctl", "boot", device], check=True, timeout=120)


def run(work):
    shard = os.environ["SHARD"]
    plan = json.loads((work / "plan.json").read_text())
    flags = helpers(plan, shard)
    spec = json.loads(os.environ["SIM_SPEC"])
    if os.environ.get("MILES_PREWARM_SIMULATOR") == "true":
        check_prewarm_context()
        check_runtime(spec)
        device = checked_lease(work, spec)
        subprocess.run(["xcrun", "simctl", "bootstatus", device], check=True, timeout=180)
    else:
        device = create_owned(work, spec)
    result = work / "Test.xcresult"
    log = work / "test.log"
    with log.open("w") as out:
        cmd = [sys.executable, str(CI / "sim_products.py"), "test", "--sha", os.environ["GITHUB_SHA"],
               "--artifact", str(work / "products"), "--digest", os.environ["PRODUCT_SHA256"],
               "--device", device, "--result", str(result), *flags]
        status = subprocess.run(cmd, stdout=out, stderr=subprocess.STDOUT).returncode
    if status:
        # Only the bounded tail goes into the job console. The raw log (not products) is kept on failure.
        print(subprocess.check_output(["tail", "-n", "50", str(log)], text=True, errors="replace"), file=sys.stderr)
        die(f"simulator test process failed: {status}")
    summary = work / "summary.json"
    with summary.open("w") as out:
        subprocess.run(["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(result)],
                       stdout=out, check=True)
    evidence = ["--log", str(log)]
    if os.environ.get("MILES_PARALLEL_CORE") == "true":
        if shard != "core":
            die("parallel evidence is only valid for the Core shard")
        # Worker log lines can interleave; attest real XCTest bundle/method
        # records from the same result bundle as the summary instead.
        tree = work / "tests.json"
        with tree.open("w") as out:
            subprocess.run(["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", str(result)],
                           stdout=out, check=True)
        evidence = ["--core-tree", str(tree)]
    receipts = work / "receipts"
    receipts.mkdir()
    with (receipts / (shard + ".json")).open("w") as out:
        subprocess.run([sys.executable, str(CI / "test_shards.py"), "receipt", "--plan", str(work / "plan.json"),
                        "--shard", shard, *evidence, "--summary", str(summary)], stdout=out, check=True)


def cleanup(work):
    owned = work / "owned-device"
    if owned.is_file():
        device = (checked_lease(work) if os.environ.get("MILES_PREWARM_SIMULATOR") == "true"
                  else str(uuid.UUID(owned.read_text())))
        # XCTest may leave this one device booted; already-shut-down is fine.
        subprocess.run(["xcrun", "simctl", "shutdown", device], stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL, check=False)
        subprocess.run(["xcrun", "simctl", "delete", device], check=True)
        owned.unlink()


def main(args):
    action, *args = args
    if action == "matrix":
        print("matrix=" + json.dumps(matrix(json.loads(Path(args[0]).read_text())), separators=(",", ":")))
    elif action == "simulator":
        print("simulator=" + json.dumps(select_simulator(all_devices(), runtime_inventory(), sdk_version()),
                                        separators=(",", ":")))
    elif action == "prewarm":
        prewarm(Path(args[0]))
    elif action == "run":
        run(Path(args[0]))
    elif action == "cleanup":
        cleanup(Path(args[0]))
    elif action == "collect":
        collect(json.loads(Path(args[0]).read_text()), Path(args[1]), Path(args[2]))
    else:
        die("unknown split pilot operation")


if __name__ == "__main__":
    main(sys.argv[1:])
