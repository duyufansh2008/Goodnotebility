"""Bind the simulator runner to actual main, not to an empty trigger commit."""
import os
import re
import subprocess
import sys


def require(condition, message):
    if not condition:
        raise ValueError(message)


def object_id(value):
    require(re.fullmatch(r"[0-9a-f]{40}", value), "unexpected Git object ID")
    return value


def expected_sha(ref):
    match = re.fullmatch(r"refs/heads/ci/test-main/([0-9a-f]{40})", ref)
    require(match, "unexpected simulator verification ref")
    return match[1]


def check_refs(expected, carrier, live_main, live_carrier):
    require(live_main == expected, "main advanced; no evidence for the new commit")
    require(live_carrier == carrier, "trigger ref changed; abort the verification")


def validate(expected, carrier, checked, parents, tree, parent_tree):
    require(expected != carrier and checked == carrier, "checkout does not match the event carrier")
    require(parents == [expected], "carrier must be a direct, single-parent child of main")
    require(tree == parent_tree, "carrier includes changes; do not run it")


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


def remote_refs(ref):
    main_ref = "refs/heads/main"
    out = git("-c", "credential.helper=", "-c", "credential.https://github.com.helper=!gh auth git-credential",
              "ls-remote", "--exit-code", "--refs", "origin", main_ref, ref)
    lines = out.splitlines()
    results = dict(line.split("\t")[::-1] for line in lines)
    require(len(lines) == 2 and set(results) == {main_ref, ref}, "missing or ambiguous remote refs")
    return object_id(results[main_ref]), object_id(results[ref])


def main(action):
    require(os.environ["GITHUB_EVENT_NAME"] == "push", "this is a push-only verification")
    ref, carrier = os.environ["GITHUB_REF"], object_id(os.environ["GITHUB_SHA"])
    expected = expected_sha(ref)
    check_refs(expected, carrier, *remote_refs(ref))
    checked = git("rev-parse", "HEAD")
    if action == "bind":
        validate(expected, carrier, checked, git("show", "-s", "--format=%P", carrier).split(),
                 git("rev-parse", carrier + "^{tree}"), git("rev-parse", expected + "^{tree}"))
        subprocess.run(["git", "checkout", "--detach", expected], check=True)
    else:
        require(action == "confirm", "unexpected operation")
    require(git("rev-parse", "HEAD") == expected, "not testing the exact main commit")
    check_refs(expected, carrier, *remote_refs(ref))
    print(f"Exact simulator test subject: {expected} ({action})")


if __name__ == "__main__":
    try:
        main(sys.argv[1])
    except (IndexError, KeyError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(str(exc))
