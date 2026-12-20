"""Local readiness check for a private macOS CI worker. Never registers it."""

import argparse
import os
import platform
import re
import shutil
import subprocess
import sys

GIB = 1024**3
XCODE_VERSION = "27.3"
DEVELOPER_DIR = "/Applications/Xcode_27.3.app/Contents/Developer"


def output(*args):
    # Fixed executables and arguments only; do not inherit tokens or SDK overrides.
    env = {"DEVELOPER_DIR": DEVELOPER_DIR, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C"}
    return subprocess.run(args, check=True, text=True, capture_output=True, timeout=30, env=env).stdout.strip()


def inspect(args):
    errors = []
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        return ["native Apple silicon macOS required (not Rosetta)"]
    if not os.path.isdir(args.work_volume):
        return ["--work-volume must be an existing job workspace directory"]
    if args.host_job_slots not in (1, 2) or (args.host_job_slots == 2 and args.simulators_per_runner != 1):
        errors.append("two concurrent Xcode jobs require one simulator per runner")
    # The simulator pool checks live CPU and available memory in native_slot.py.
    if args.host_job_slots == 1:
        if int(output("/usr/sbin/sysctl", "-n", "hw.physicalcpu")) < 4:
            errors.append("need at least 4 physical CPU cores")
        if int(output("/usr/sbin/sysctl", "-n", "hw.memsize")) < 16 * GIB:
            errors.append("need at least 16 GiB of memory")
    if shutil.disk_usage(args.work_volume).free < 20 * GIB:
        errors.append("need at least 20 GiB free on the job volume")
    xcode = output("/usr/bin/xcodebuild", "-version").splitlines()
    if xcode != [f"Xcode {XCODE_VERSION}", f"Build version {args.xcode_build}"]:
        errors.append("Xcode version/build differs from the trusted baseline")
    for flag, expected in [("--show-sdk-version", args.sdk_version), ("--show-sdk-build-version", args.sdk_build)]:
        if output("/usr/bin/xcrun", "--sdk", "iphonesimulator", flag) != expected:
            errors.append(f"iPhoneSimulator SDK differs from trusted baseline ({flag})")
    return errors


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--xcode-build", required=True, help="trusted Xcode build ID")
    parser.add_argument("--sdk-version", required=True, help="trusted iPhoneSimulator SDK version")
    parser.add_argument("--sdk-build", required=True, help="trusted iPhoneSimulator SDK build ID")
    parser.add_argument("--work-volume", required=True, help="existing directory used for CI work and build products")
    parser.add_argument("--host-job-slots", required=True, type=int, help="total Xcode jobs allowed on the host")
    parser.add_argument("--simulators-per-runner", type=int, choices=[1])
    args = parser.parse_args(argv)
    if not all(re.fullmatch(r"[0-9]+[A-Z][0-9]+[a-z]?", value) for value in (args.xcode_build, args.sdk_build)):
        parser.error("use exact Apple build IDs, not a version range or label")
    if not re.fullmatch(r"27(?:\.[0-9]+){0,2}", args.sdk_version):
        parser.error("use an exact iPhoneSimulator 27.x SDK version")
    try:
        errors = inspect(args)
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        errors = [f"system or toolchain probe failed ({type(exc).__name__}); inspect the host locally"]
    for error in errors:
        print(error, file=sys.stderr)
    if errors:
        return 1
    print("Capability preflight passed. This is not runner registration, security attestation or test evidence.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
