"""Keep heavy tasks off lightweight listeners, including during rollout."""
from pathlib import Path
import re
import unittest

import batch_queue
import batch_rules
import pr_scope


WORKFLOWS = Path(__file__).resolve().parents[2] / ".github/workflows"
SHARED_REQUEST = "【共享模拟器】"


def jobs(name):
    data = (WORKFLOWS / (name + ".yml")).read_text().split("jobs:\n", 1)[1]
    parts = re.split(r"(?m)^  ([a-z][a-z0-9_-]*): *\n", data)
    return dict(zip(parts[1::2], parts[2::2]))


class LightRoutingSourceContract(unittest.TestCase):
    def test_mac_entry_jobs_pin_repository_and_owner_before_assignment(self):
        for path in WORKFLOWS.glob("*.yml"):
            for name, job in jobs(path.stem).items():
                if "\n    needs:" in "\n" + job and "    if: always()" not in job.split("    steps:")[0]:
                    continue
                with self.subTest(workflow=path.name, job=name):
                    guard = job.split("    runs-on:", 1)[0]
                    self.assertIn(f"github.repository_id == '{batch_queue.REPO_ID}'", guard)
                    self.assertIn(f"github.repository == '{batch_queue.REPO}'", guard)
                    self.assertIn("github.actor == github.repository_owner", guard)
                    self.assertIn("github.triggering_actor == github.repository_owner", guard)
                    if path.stem == "ios-merge-preview":
                        self.assertIn("github.event_name == 'merge_group' && github.event.repository.private == true", guard)
                    else:
                        self.assertNotIn("github.event.repository.private", guard)

    def test_only_owner_local_prs_reach_the_mac(self):
        for workflow, name in [("changelog", "notes"), ("ios", "plan"), ("ios-recheck", "plan"), ("checks", "static"), ("pr-description", "check")]:
            guard = jobs(workflow)[name].split("    runs-on:", 1)[0]
            self.assertIn("github.event.pull_request.user.login == github.repository_owner", guard)
            self.assertIn("github.event.pull_request.head.repo.id == github.event.repository.id", guard)
            self.assertIn("github.event.pull_request.head.repo.full_name == github.repository", guard)
        check = jobs("pr-description")["check"].split("statuses/$sha", 1)[0]
        self.assertIn(".user.login == $owner", check)
        self.assertIn("(.head.repo.id | tostring) == $id", check)
        select = jobs("ios-auto-batch")["select"].split("    runs-on:", 1)[0]
        self.assertIn("github.event.workflow_run.actor.login == github.repository_owner", select)
        self.assertIn("github.event.workflow_run.head_repository.id == github.event.repository.id", select)
        self.assertIn("inputs.sign && github.event.repository.private != true", jobs("ios")["plan"])
        self.assertIn("mode == 'adhoc' && github.event.repository.private == true && inputs.sign", jobs("ios")["build"])

    def test_routes_are_bounded(self):
        for workflow, light in {"changelog": {"notes"},
                                "ios": {"plan", "enqueue", "ui-ready"}, "ios-auto-batch": {"select", "publish", "replay"},
                                "ios-backlog": {"plan", "publish"}, "ios-recheck": {"plan", "overlap"},
                                "ios-batch": set(), "ios-main-simulator": set(), "ios-merge-preview": set(),
                                "ios-split-pilot": {"authorize", "plan", "static", "verdict"},
                                "checks": {"static"}, "pr-description": {"check"}}.items():
            tasks = jobs(workflow)
            self.assertTrue(light <= tasks.keys())
            for name, job in tasks.items():
                label = next(line for line in job.splitlines() if "runs-on:" in line)
                self.assertIn("[self-hosted, macOS, ARM64,", label)
                if name in light:
                    self.assertIn("vars.MILES_LIGHT_READY == 'true' && 'miles-light' || 'miles-web'", label)
                    if name == "replay":
                        self.assertNotIn(": write", job)
                        self.assertNotIn("upload-artifact", job)
                        self.assertIn("github.event_name == 'workflow_dispatch' && inputs.inspect", job)
                    for heavy in ["mac-cache.sh web", "ios/ci/test.sh full", "bun run", "playwright install"]:
                        self.assertNotIn(heavy, job)
                elif workflow == "ios" and name == "ui-peer":
                    self.assertIn("miles-sim-1]", label)
                    self.assertIn("needs: [plan, verify-device, ui-ready]", job)
                    self.assertIn("needs.ui-ready.outputs.available == 'true'", job)
                    self.assertIn("needs: [plan, verify-device]", tasks["ui-ready"])
                    self.assertIn("needs.plan.outputs.split == 'true'", job)
                    self.assertIn("ios/ci/test.sh ui-peer", job)
                    self.assertNotIn("secrets.", job)
                elif workflow == "ios-recheck" and name == "dependencies":
                    self.assertIn("miles-sim-{0}", label)
                    self.assertIn("miles-ci", label)
                    self.assertNotIn("secrets.", job)
                    self.assertNotIn("ios/ci/test.sh", job)
                elif workflow in {"ios", "ios-backlog", "ios-batch", "ios-auto-batch", "ios-recheck",
                                  "ios-merge-preview", "ios-main-simulator"} and name in {
                                      "simulator", "native", "batch", "verify"}:
                    self.assertIn("vars.MILES_SIM_POOL == 'true' && 'miles-simulator' || 'miles-ci'", label)
                    if workflow != "ios-recheck":
                        self.assertIn("vars.MILES_SIM_POOL == 'true' && vars.MILES_SHARED_SIM != 'true' && 'miles-sim-2'", label)
                    if workflow == "ios":
                        self.assertIn("needs.plan.outputs.device != 'true'", label)
                    if workflow == "ios-recheck":
                        self.assertIn("vars.MILES_PIN_SIM == 'true'", label)
                        self.assertIn("inputs.suite == 'pair' && format('miles-sim-{0}', matrix.part) ||", label)
                    self.assertIn("MILES_SIM_POOL:", job)
                    self.assertNotIn("secrets.", job)
                else:
                    self.assertIn("miles-web]" if workflow == "checks" else "miles-ci]", label)

    def test_split_preflight_does_not_share_credentials_with_tests_or_start_expired_peer(self):
        tasks = jobs("ios")
        simulator = tasks["simulator"]
        before, tests = simulator.split("      - name: Test on iPad simulator\n")
        listener = before.rsplit("      - name:", 1)[1]
        self.assertIn("if: needs.plan.outputs.split == 'true'", listener)
        self.assertIn("ios/ci/ui_split.py listener", listener)
        self.assertIn("MILES_UI_LISTENER_ENDED: ${{ steps.listener.outputs.ended }}", tests)
        self.assertNotIn("GH_TOKEN", tests.split("      - name:", 1)[0])
        self.assertIn("available: ${{ steps.capacity.outputs.available }}", tasks["ui-ready"])
        self.assertIn("if: steps.offer.outputs.available == 'true'", tasks["ui-ready"])
        self.assertIn("native_slot.py peer-dispatch", tasks["ui-ready"])
        self.assertIn("vars.MILES_PAIR_PREFER_SECOND == 'true'", tasks["plan"])
        peer = tasks["ui-peer"]
        self.assertLess(peer.index("*require-current"), peer.index("ios/ci/ui_split.py preflight"))
        self.assertLess(peer.index("ios/ci/ui_split.py preflight"), peer.index("mac-cache.sh simulator"))
        for command in ("mac-cache.sh simulator", "ios/ci/test.sh ui-peer"):
            step = peer.split(command, 1)[0].rsplit("\n      - ", 1)[1]
            self.assertIn("if: steps.offer.outputs.expired != 'true'", step)

    def test_shared_simulators_only_expand_to_unsplit_pairs(self):
        tasks = jobs("ios")
        plan = tasks["plan"].split("    steps:", 1)[0]
        self.assertIn("split: ${{ github.event_name == 'pull_request' && steps.batch.outputs.mode == 'full'", plan)
        self.assertIn("paired: ${{ vars.MILES_SIM_POOL == 'true' && vars.MILES_SERIAL_DEVICE != 'true' && "
                      "(github.event_name == 'pull_request' || (github.event_name == 'push' && github.ref == 'refs/heads/main')) &&", plan)
        label = next(line for line in tasks["simulator"].splitlines() if "runs-on:" in line)
        self.assertIn("${{ ((github.event_name == 'pull_request' && needs.plan.outputs.device != 'true') || "
                      "(needs.plan.outputs.paired == 'true' && needs.plan.outputs.split != 'true' && needs.plan.outputs.prefer_second != 'true')) && "
                      "vars.MILES_SIM_POOL == 'true' && vars.MILES_PIN_SIM != 'true' && 'miles-simulator' || "
                      "vars.MILES_SIM_POOL == 'true' && vars.MILES_SHARED_SIM != 'true' && 'miles-sim-2' || "
                      "vars.MILES_SIM_POOL == 'true' && 'miles-simulator' || 'miles-ci' }}", label)
        self.assertIn("if: needs.plan.outputs.paired == 'true'", tasks["verify-device"])
        self.assertIn("needs.plan.outputs.paired != 'true'", tasks["build"])

    def test_shared_full_request_only_changes_simulator_distribution(self):
        tasks = jobs("ios")
        lines = [line.strip() for job in tasks.values() for line in job.splitlines() if SHARED_REQUEST in line]
        self.assertEqual(len(lines), 1)
        self.assertTrue(lines[0].startswith("split: "))
        self.assertIn("steps.batch.outputs.mode == 'full' && vars.MILES_SIM_POOL == 'true' && "
                      "vars.MILES_SHARED_SIM != 'true' && vars.MILES_SERIAL_DEVICE != 'true' && "
                      "(contains(github.event.pull_request.title, '【双机验证】') || "
                      "(vars.MILES_UI_SPLIT == 'true' && (vars.MILES_PIN_SIM == 'true' || "
                      "!contains(github.event.pull_request.title, '【共享模拟器】'))))", lines[0])
        self.assertIn("needs.plan.outputs.mode != 'full' && 'changed'", tasks["simulator"])
        self.assertIn("MILES_UI_SPLIT: ${{ needs.plan.outputs.split }}", tasks["simulator"])
        self.assertIn("runs-on: [self-hosted, macOS, ARM64, miles-ci]", tasks["verify-device"])

    def test_light_jobs_can_use_system_git_without_the_build_hosts_xcode(self):
        # On a light runner an absent DEVELOPER_DIR also breaks /usr/bin/git.
        workflow = (WORKFLOWS / "ios.yml").read_text()
        self.assertNotIn("DEVELOPER_DIR:", workflow.split("jobs:\n", 1)[0])
        tasks = jobs("ios")
        for name in ("plan", "enqueue", "ui-ready"):
            self.assertNotIn("DEVELOPER_DIR:", tasks[name])
        for name in ("simulator", "ui-peer", "verify-device", "build", "release"):
            self.assertIn("DEVELOPER_DIR: /Applications/Xcode_27.3.app/Contents/Developer",
                          tasks[name].split("    steps:", 1)[0])

    def test_only_selected_main_pushes_share_the_native_waiting_slots(self):
        tasks = jobs("ios")
        for name in ("simulator", "verify-device"):
            job = tasks[name].split("    runs-on:", 1)[0]
            self.assertIn(f"group: ios-{name}-", job)
            self.assertIn("github.event_name == 'push' && github.ref == 'refs/heads/main' && "
                          "github.run_attempt == '1' && 'main-push'", job)
            self.assertIn("github.run_id, github.run_attempt", job)
            self.assertIn("cancel-in-progress: false", job)
            self.assertNotIn("queue: max", job)
        for name in ("plan", "build", "release", "enqueue"):
            self.assertNotIn("'main-push'", tasks[name])

    def test_web_build_uses_route_and_same_revision(self):
        tasks = jobs("checks")
        self.assertIn("pr_scope.py web", tasks["static"])
        self.assertIn("needs: static", tasks["verify"])
        self.assertIn("ref: ${{ github.sha }}", tasks["verify"])
        self.assertNotIn("steps.route.", tasks["verify"])
        for lane in ("shared", "server", "web"):
            self.assertIn("needs.static.outputs." + lane, tasks["verify"])

    def test_minimal_web_is_exclusive_to_shared_prs(self):
        verify = jobs("checks")["verify"]
        self.assertIn("github.event_name == 'pull_request' && needs.static.outputs.web == 'false' && "
                      "needs.static.outputs.server == 'false' && vars.MILES_DISABLE_MINIMAL_SHARED != 'true'", verify)
        self.assertIn("MILES_SHARED_VERIFIED", verify)
        self.assertIn("bun run check:shared", verify)
        self.assertIn("inputs.extra_suite != 'shared-compare'", verify)

    def test_registration_is_separate_from_pr_and_verification(self):
        tasks = jobs("light-runners")
        install, verify = tasks["install"], tasks["verify"]
        self.assertIn("environment: mac-light-setup", install)
        for task in [install, verify]:
            self.assertIn("github.ref == 'refs/heads/main'", task)
            self.assertIn("github.actor == github.repository_owner", task)
            self.assertIn("github.triggering_actor == github.repository_owner", task)
            self.assertIn("persist-credentials: false", task)
        self.assertNotIn("secrets.", verify)
        self.assertIn("miles-sim-2]", tasks["simulator"])
        self.assertNotIn("secrets.", tasks["simulator"])
        self.assertIn("miles-sim-{0}", jobs("ios-recheck")["simulator"])
        self.assertIn("inputs.operation == 'expand'", install)
        self.assertIn("slot: [1, 2, 3, 4]", verify)
        self.assertIn('runs-on: [self-hosted, macOS, ARM64, "miles-light-${{ matrix.slot }}"]', verify)
        self.assertIn('[[ "$RUNNER_NAME" == "Goodnotebility-Light-$SLOT" ]]', verify)
        script = Path(__file__).with_name("install-light-runners.sh").read_text()
        self.assertIn("install) slots=(1 2 3 4) ;;", script)
        self.assertIn("expand) slots=(3 4) ;;", script)
        self.assertIn('labels="miles-light-$slot"', script)
        self.assertIn('if [[ "$RUNNER_SETUP" == install ]]; then labels="miles-light,$labels"; fi', script)
        self.assertNotIn("miles-ci", install)


class LightRoutingBehavior(unittest.TestCase):
    def test_shared_full_request_preserves_batch_and_full_routing(self):
        pr = dict(title=SHARED_REQUEST, head=dict(ref="topic"), base=dict(ref="main"), labels=[], draft=False)
        diff = [("M", "ios/MilesWrite/App/HomeView.swift")]
        self.assertEqual(batch_rules.route(pr, diff, True), "batch")
        self.assertEqual(batch_rules.route(pr, [("M", "ios/MilesWrite/Storage/Library.swift")], True), "full")
        pr["title"] += "【单独验证】"
        self.assertEqual(batch_rules.route(pr, diff, True), "full")
        pr["draft"] = True
        self.assertEqual(batch_rules.route(pr, diff, True), "draft")

    def test_local_ipad_cannot_credit_other_members_of_a_batch(self):
        pr = dict(title="iPad", head=dict(ref="topic"), base=dict(ref="main"), labels=[], draft=False)
        diff = [("M", "ios/MilesWrite/App/HomeView.swift")]
        self.assertEqual(batch_rules.route(pr, diff, True, local_ipad=True), "full")
        self.assertEqual(batch_rules.route(pr, diff, False, local_ipad=True), "direct")
        pr["draft"] = True
        self.assertEqual(batch_rules.route(pr, diff, True, local_ipad=True), "draft")

    def test_new_ipad_verifiers_require_native_validation(self):
        diff = [("A", "ios/ci/local_ipad.py"), ("A", "ios/ci/sync_ipad.py"), ("M", "ios/ci/test.sh")]
        self.assertIsNone(pr_scope.non_simulator_scope(diff))
        self.assertTrue({"simulator", "device", "ci"} <= pr_scope.scope(diff))

    def test_registration_is_maintenance_unless_packaging_also_changes(self):
        changes = [("M", str(path.relative_to(WORKFLOWS.parents[1]))) for path in WORKFLOWS.glob("*.yml")
                   if path.stem in {"ios", "ios-recheck", "ios-split-pilot", "checks", "pr-description", "light-runners"}]
        changes += [("A", "tools/ci/install-light-runners.sh"), ("M", ".github/actionlint.yaml")]
        self.assertTrue(pr_scope.maintenance_only(changes))
        self.assertFalse(pr_scope.maintenance_only(changes + [("M", "ios/ci/package.sh")]))
