"""Run with python3 ios/ci/test_sim_products.py. Fake tools, no Apple SDK or simulator."""
import io
import json
import os
import shutil
import subprocess
import sys
import tarfile
import tempfile
import unittest
from pathlib import Path

import sim_products as products

SHA = "1" * 40
UDID = "12345678-1234-1234-1234-123456789abc"
FAKE = r'''
import json, os, plistlib, sys
from pathlib import Path
name = Path(sys.argv[0]).name
args = sys.argv[1:]
def val(flag):
    return args[args.index(flag)+1]
with open(os.environ["RECORD"], "a") as f:
    print(json.dumps([name] + args), file=f)
if name == "git" and args == ["rev-parse", "HEAD"]:
    print("1"*40)
elif name == "git":
    assert args[:3] == ["diff", "--quiet", "HEAD"]
elif name == "xcrun" and args[0] == "--sdk":
    print("24A123")
elif name == "xcrun":
    print(json.dumps({"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-27-0":
        [{"udid":"12345678-1234-1234-1234-123456789abc","name":"private-shard",
          "deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M4-8GB"}]}}))
elif args == ["-version"]:
    print("Xcode 27.1\nBuild version " + os.environ.get("XCB", "18B1"))
elif args == ["-help"]:
    print(os.environ.get("CLI_HELP", "  -parallel-testing-enabled YES|NO   -parallel-testing-worker-count NUMBER"))
elif "-resolvePackageDependencies" in args:
    lock = Path(val("-project")) / "project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
    if not lock.exists():
        lock.parent.mkdir(parents=True)
        lock.write_text(json.dumps({"version":3,"pins":[{"identity":"fixture","state":{"revision":"2"*40}}]}))
elif "build-for-testing" in args:
    assert "-onlyUsePackageVersionsFromResolvedFile" in args and "-jobs" not in args
    assert val("-destination") == "generic/platform=iOS Simulator"
    products = Path(val("-derivedDataPath")) / "Build/Products"
    base = products / "Debug-iphonesimulator"
    testables = []
    for name, app in [("MilesWriteTests","MilesWrite.app"),("MilesWriteUITests","MilesWriteUITests-Runner.app")]:
        bundle = base / app / "PlugIns" / (name+".xctest")
        bundle.mkdir(parents=True)
        binary = bundle/name
        binary.write_bytes(b"fixture")
        binary.chmod(0o755)
        (bundle/"Alias").symlink_to(name)
        testables.append({"BlueprintName":name, "TestHostPath":"__TESTROOT__/Debug-iphonesimulator/"+app,
                    "TestBundlePath":"__TESTHOST__/PlugIns/"+name+".xctest",
                    "DependentProductPaths":["__TESTROOT__/Debug-iphonesimulator/"+app]})
    (products/"fixture.xctestrun").write_bytes(plistlib.dumps({"TestConfigurations":[{"TestTargets":testables}]}))
    (base/"unrelated.txt").write_text("not a product")
elif args[0] == "test-without-building":
    plan = Path(val("-xctestrun"))
    assert plan.is_file() and "-project" not in args and "-scheme" not in args
    if os.environ.get("MILES_PARALLEL_CORE") == "true":
        assert val("-parallel-testing-enabled") == "YES" and val("-parallel-testing-worker-count") == "2"
        assert len([a for a in args if a.startswith("-only-testing:")]) == 5 and not any(a.startswith("-skip-testing:") for a in args)
    else:
        assert val("-parallel-testing-enabled") == "NO" and "-parallel-testing-worker-count" not in args
    for name, app in [("MilesWriteTests","MilesWrite.app"),("MilesWriteUITests","MilesWriteUITests-Runner.app")]:
        binary = plan.parent/"Debug-iphonesimulator"/app/"PlugIns"/(name+".xctest")/"Alias"
        assert binary.is_symlink() and os.access(binary, os.X_OK)
    assert os.environ["TEST_RUNNER_MILESWRITE_PREVIEWS"] == "0"
    Path(val("-resultBundlePath")).mkdir()
else:
    raise AssertionError(args)
'''


class ProductsTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.script = self.root / "ios/ci/sim_products.py"
        self.script.parent.mkdir(parents=True)
        shutil.copyfile(products.__file__, self.script)
        self.record = self.root / "commands"
        self.art = self.root / "producer"
        self.env = {"HOME": str(self.root), "PATH": str(self.bin) + ":" + os.defpath,
                    "RECORD": str(self.record), "MILES_PACKAGE_CACHE_PATH": str(self.root / "package cache")}
        for command in ("git", "xcodebuild", "xcrun"):
            tool = self.bin / command
            tool.write_text("#!" + sys.executable + "\n" + FAKE)
            tool.chmod(0o755)

    def invoke(self, mode, *args, sha=SHA, ok=True):
        proc = subprocess.run([sys.executable, str(self.script), mode, "--sha", sha, "--artifact",
                               str(self.art), *map(str, args)], env=self.env, capture_output=True, text=True)
        self.assertEqual(proc.returncode == 0, ok, proc.stdout + proc.stderr)

    def consume(self, *args, **kwargs):
        checksum = kwargs.pop("digest", products.digest(self.art / "products.tar"))
        result = kwargs.pop("result", self.root / "fresh" / "run.xcresult")
        self.invoke("test", "--device", UDID, "--digest", checksum, "--result", result, *args, **kwargs)

    def commands(self):
        return [json.loads(line) for line in self.record.read_text().splitlines()] if self.record.exists() else []

    def test_build_and_relocated_runs_without_build(self):
        self.invoke("build")
        with tarfile.open(self.art / "products.tar") as archive:
            self.assertFalse(any("unrelated" in n or "DerivedData" in n for n in archive.getnames()))
        # Different checkout path, no producer DerivedData, cache or package lock.
        new = self.root / "consumer"
        self.art.rename(new)
        self.art = new
        self.script = self.root / "other checkout/ios/ci/sim_products.py"
        self.script.parent.mkdir(parents=True)
        shutil.copyfile(products.__file__, self.script)
        self.consume("--only", "MilesWriteTests", "--skip", "MilesWriteTests/SearchTests/testLive")
        self.consume("--only", "MilesWriteUITests", result=self.root / "ui" / "run.xcresult")
        commands = self.commands()
        self.assertEqual(sum("build-for-testing" in c for c in commands), 1)
        self.assertEqual(sum("test-without-building" in c for c in commands), 2)
        self.assertEqual(sum("-packageCachePath" in c for c in commands), 2)
        runs = [c for c in commands if "test-without-building" in c]
        self.assertIn("-only-testing:MilesWriteTests", runs[0])
        self.assertIn("-skip-testing:MilesWriteTests/SearchTests/testLive", runs[0])
        self.assertIn("-only-testing:MilesWriteUITests", runs[1])

    def pilot_env(self):
        return {"GITHUB_REPOSITORY": "duyufansh2008/Goodnotebility", "GITHUB_REF": "refs/heads/main",
                "GITHUB_EVENT_NAME": "workflow_dispatch", "GITHUB_SHA": SHA,
                "GITHUB_WORKFLOW_REF": "duyufansh2008/Goodnotebility/.github/workflows/"
                                       "ios-split-pilot.yml@refs/heads/main",
                "MILES_NATIVE_COMPILATION_CACHE": "true"}

    def test_parallel_opt_in_is_bound_to_five_cases_trusted_context_and_capable_worker(self):
        cases = sorted(products.PARALLEL_CORE)
        base = {**self.env, **self.pilot_env(), "SHARD": "core", "MILES_DISPOSABLE_MAC": "true",
                "MILES_PARALLEL_CORE": "true"}
        self.invoke("build")
        for i, (env, ids, skip, ok) in enumerate([
                ({}, cases, [], True), ({"MILES_DISPOSABLE_MAC": "", "RUNNER_ENVIRONMENT": "github-hosted"}, cases, [], True),
                ({"MILES_DISPOSABLE_MAC": ""}, cases, [], False), ({"SHARD": "ui"}, cases, [], False),
                ({"GITHUB_WORKFLOW_REF": "another"}, cases, [], False), ({"GITHUB_REF": "refs/pull/1/merge"}, cases, [], False),
                ({"GITHUB_SHA": "2" * 40}, cases, [], False), ({"CLI_HELP": "-parallel-testing-enabled"}, cases, [], False),
                ({}, cases[:-1], [], False), ({}, [*cases, cases[0]], [], False), ({}, ["MilesWriteTests"], [], False),
                ({}, [*cases[:-1], "MilesWriteTests/StorageTests/testSomething"], [], False),
                ({}, cases, [cases[0]], False)]):
            with self.subTest(env=env, ids=ids, skip=skip):
                self.env = {**base, **env}
                flags = [s for case in ids for s in ("--only", case)] + [s for case in skip for s in ("--skip", case)]
                self.consume(*flags, result=self.root / f"run-{i}.xcresult", ok=ok)
        runs = [c for c in self.commands() if "test-without-building" in c]
        self.assertEqual(len(runs), 2)
        self.assertEqual({tuple(c[c.index("-resultBundlePath") + 2:]) for c in runs},
                         {tuple("-only-testing:" + case for case in cases)})

    def test_cache_requested_only_for_compile_and_never_in_products(self):
        self.env.update(self.pilot_env())
        self.invoke("build")
        self.consume("--only", "MilesWriteTests")
        commands = [c for c in self.commands() if any(x.startswith("COMPILATION_CACHE_") for x in c)]
        self.assertEqual(len(commands), 1)
        self.assertIn("build-for-testing", commands[0])
        self.assertIn("COMPILATION_CACHE_ENABLE_CACHING=YES", commands[0])
        self.assertIn("COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS=YES", commands[0])
        self.assertIn("COMPILATION_CACHE_ENABLE_PLUGIN=NO", commands[0])
        self.assertIn("COMPILATION_CACHE_REMOTE_SERVICE_PATH=", commands[0])
        dd = Path(commands[0][commands[0].index("-derivedDataPath") + 1])
        self.assertIn("COMPILATION_CACHE_CAS_PATH=" + str(dd.parent / "CompilationCache.noindex"), commands[0])
        self.assertFalse(dd.parent.exists())
        with tarfile.open(self.art / "products.tar") as archive:
            self.assertFalse(any("CompilationCache" in n for n in archive.getnames()))

    def test_cache_opt_out_and_unknown_context_preserve_normal_settings(self):
        context = self.pilot_env()
        identity = {"xcode": "Xcode 27.1\nBuild version test", "sha": SHA}
        for key, bad in [("MILES_NATIVE_COMPILATION_CACHE", None), ("MILES_NATIVE_COMPILATION_CACHE", "false"),
                         ("GITHUB_EVENT_NAME", "pull_request"), ("GITHUB_EVENT_NAME", "push"),
                         ("GITHUB_REPOSITORY", "other/fork"), ("GITHUB_WORKFLOW_REF", "other/workflow"),
                         ("GITHUB_SHA", "0" * 40), ("GITHUB_REF", "refs/heads/topic")]:
            with self.subTest(key=key, bad=bad):
                env = {**context, key: bad}
                self.assertEqual(products.native_cache_settings(identity, self.root, env), [])
        self.assertEqual(products.native_cache_settings({**identity, "xcode": "Xcode 27.2"},
                                                        self.root, context), [])
        self.assertFalse((self.root / "CompilationCache.noindex").exists())

    def test_reject_mismatched_xcode_sha_and_lock(self):
        self.invoke("build")
        self.consume(digest="0" * 64, ok=False)
        self.consume(sha="3" * 40, ok=False)
        self.env["XCB"] = "Different"
        self.consume(ok=False)
        del self.env["XCB"]
        lock = self.root/"ios/MilesWrite.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
        lock.write_text(lock.read_text().replace("2" * 40, "3" * 40))
        self.consume(ok=False)
        self.assertFalse(any("test-without-building" in c for c in self.commands()))

    def test_invalid_jobs_and_selector(self):
        self.invoke("build", "--jobs", "9999", ok=False)
        self.invoke("build")
        self.consume("--only", "OtherTarget/OtherTest", ok=False)
        self.assertFalse(any("test-without-building" in c for c in self.commands()))

    def test_archive_rejects_paths_types_and_unexpected_products(self):
        for name, kind, link in [("../outside", tarfile.REGTYPE, ""),
              ("Debug-iphonesimulator/MilesWrite.app/secret.p12", tarfile.REGTYPE, ""),
              ("Debug-iphonesimulator/MilesWrite.app/bad", tarfile.SYMTYPE, "../../../outside"),
              ("MilesWrite.xctestrun", tarfile.LNKTYPE, "/tmp/file"),
              ("derived/Logs/log.txt", tarfile.REGTYPE, "")]:
            with self.subTest(name=name):
                archive = self.root / "bad.tar"
                dest = self.root / "unpacked"
                dest.mkdir(exist_ok=True)
                with tarfile.open(archive, "w:") as tar:
                    member = tarfile.TarInfo(name)
                    member.type, member.linkname = kind, link
                    tar.addfile(member, io.BytesIO(b""))
                with self.assertRaises(ValueError):
                    products.unpack(archive, dest)
                self.assertFalse((self.root / "outside").exists())


if __name__ == "__main__":
    unittest.main()
