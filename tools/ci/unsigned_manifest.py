"""Bind the unsigned artifact to its checkout, version, run and attempt."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import zipfile

from changelog import VERSION

IPA = "MilesWrite-unsigned.ipa"
MANIFEST = IPA + ".json"
APP = "Payload/MilesWrite.app/"
WIDGET = APP + "PlugIns/StudyWidget.appex/"


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def evidence(directory, env, head):
    sha, ref = env["GITHUB_SHA"], env["GITHUB_REF"]
    tagged = env["GITHUB_EVENT_NAME"] == "push" and ref.startswith("refs/tags/ios-v")
    require(tagged or (env["GITHUB_EVENT_NAME"] == "workflow_dispatch" and ref.startswith("refs/heads/")),
            "unsigned export requires an explicit branch run or version tag")
    require(re.fullmatch("[a-f0-9]{40}", sha) and head == sha, "checkout changed")
    for field in ("GITHUB_RUN_NUMBER", "GITHUB_RUN_ID", "GITHUB_RUN_ATTEMPT"):
        require(re.fullmatch("[1-9][0-9]*", env[field]), "invalid build identity")
    path = directory / IPA
    require(path.is_file() and not path.is_symlink(), "missing unsigned IPA")
    with path.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
    checksum = directory / (IPA + ".sha256")
    require(not checksum.is_symlink() and checksum.read_text() == f"{digest}  {IPA}\n", "checksum mismatch")
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        require(len(set(names)) == len(names), "duplicate archive entries")
        for root, bundle in ((APP, "bar.miles.MilesWrite"), (WIDGET, "bar.miles.MilesWrite.StudyWidget")):
            item = archive.getinfo(root + "Info.plist")
            require(0 < item.file_size < 1024 * 1024, "unexpected property list size")
            info = plistlib.loads(archive.read(item))
            require(info["CFBundleIdentifier"] == bundle and info["CFBundleVersion"] == env["GITHUB_RUN_NUMBER"]
                    and info["DTPlatformName"] == "iphoneos", "wrong product or build")
            if root == APP:
                version = info["CFBundleShortVersionString"]
                require(info["GoodnotebilitySourceRevision"] == sha, "wrong embedded source commit")
                require(VERSION.fullmatch(version) and "-" not in version, "invalid marketing version")
            else:
                require(info["CFBundleShortVersionString"] == version, "widget version mismatch")
    if tagged:
        label = ref.removeprefix("refs/tags/ios-v")
        require(VERSION.fullmatch(label) and label.split("-")[0] == version, "version tag mismatch")
    return dict(schema=1, mode="unsigned", source=sha, ref=ref, version=version, build=env["GITHUB_RUN_NUMBER"],
                run=int(env["GITHUB_RUN_ID"]), attempt=int(env["GITHUB_RUN_ATTEMPT"]), sha256=digest)


def check_tag(record, refs):
    ref = record["ref"]
    targets = dict((name, sha) for sha, name in (line.split() for line in refs.splitlines()))
    require(ref.startswith("refs/tags/ios-v") and ref in targets
            and targets.get(ref + "^{}", targets.get(ref)) == record["source"], "tag moved or missing")


def main(mode):
    directory = Path("ios/build") if mode == "record" else Path(".")
    head = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
    record = evidence(directory, os.environ, head)
    path = directory / MANIFEST
    if mode == "record":
        with path.open("x") as out:
            json.dump(record, out, sort_keys=True, indent=2)
    else:
        require(mode == "verify" and not path.is_symlink() and json.loads(path.read_text()) == record,
                "artifact metadata differs from this run")
        ref = record["ref"]
        check_tag(record, subprocess.check_output(
            ["git", "ls-remote", "--tags", "origin", ref, ref + "^{}"], text=True, timeout=30))
    print(f"已核对未签名设备包 {record['version']}、构建 {record['build']}、源码 {head} 和文件摘要。")


if __name__ == "__main__":
    main(sys.argv[1])
