"""Read-only merge batch planning; output is never test evidence or merge authority."""
import argparse
import base64
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path


def need(ok, message):
    if not ok:
        raise ValueError(message)


def oid(value):
    need(isinstance(value, str) and re.fullmatch("[0-9a-f]{40}", value), "invalid Git id")
    return value


class MergeConflict(ValueError):
    """A pinned head conflicts with main or an earlier member. Never auto-resolve."""

    def __init__(self, pr, error):
        lines = error.stdout.splitlines()[1:]
        paths = {line.split(b"\t")[-1] for line in lines}
        self.pr = pr
        self.reason = ("changelog_conflict" if paths and paths <= {b"CHANGELOG.md", b"ios/CHANGELOG.md"}
                       else "merge_conflict")
        super().__init__(f"#{pr}: {self.reason}")


FIELDS = """
number state isDraft baseRefName baseRefOid headRefOid isCrossRepository
headRepository { nameWithOwner } author { login } mergeable reviewDecision
potentialMergeCommit { oid tree { oid } parents(first:2) { totalCount nodes { oid } } }
latestOpinionatedReviews(first:32,writersOnly:true) {
  pageInfo { hasNextPage } nodes { id state author { __typename login } commit { oid } }
}
"""


def snapshot(repo, numbers):
    owner, name = repo.split("/")
    fields = " ".join(f"p{n}:pullRequest(number:{n}) {{ {FIELDS} }}" for n in numbers)
    query = ('query($owner:String!,$name:String!){repository(owner:$owner,name:$name){'
             'nameWithOwner ref(qualifiedName:"refs/heads/main"){target{oid}} ' + fields + '}}')
    data = json.loads(subprocess.check_output(
        ["gh", "api", "--hostname", "github.com", "graphql", "-f", "query=" + query,
         "-f", "owner=" + owner, "-f", "name=" + name], timeout=30))
    need(not data.get("errors"), "incomplete GitHub response")
    result = data["data"]["repository"]
    need(result["nameWithOwner"] == repo, "repository changed")
    base = oid(result["ref"]["target"]["oid"])
    return base, [member(repo, base, n, result[f"p{n}"]) for n in numbers]


def member(repo, base, n, pr):
    need(pr and pr["number"] == n and pr["state"] == "OPEN" and pr["isDraft"] is False
         and pr["isCrossRepository"] is False and pr["headRepository"]["nameWithOwner"] == repo
         and pr["baseRefName"] == "main" and pr["baseRefOid"] == base, f"#{n}: ineligible PR/base")
    head = oid(pr["headRefOid"])
    merge = pr["potentialMergeCommit"]
    need(pr["mergeable"] == "MERGEABLE" and merge and merge["parents"]["totalCount"] == 2 and
         [p["oid"] for p in merge["parents"]["nodes"]] == [base, head], f"#{n}: stale/conflicting preview")
    reviews = pr["latestOpinionatedReviews"]
    need(pr["reviewDecision"] == "APPROVED" and reviews["pageInfo"]["hasNextPage"] is False
         and all(r["state"] != "CHANGES_REQUESTED" for r in reviews["nodes"]), f"#{n}: missing/unclear approval")
    author = pr["author"]["login"].casefold()
    approvals = sorted(r["id"] for r in reviews["nodes"] if r["state"] == "APPROVED" and r["commit"]
                       and r["commit"]["oid"] == head and r["author"] and r["author"]["__typename"] == "User"
                       and r["author"]["login"].casefold() != author)
    need(approvals, f"#{n}: no independent writer approval of this head")
    return {"pr": n, "head": head, "individual_candidate": oid(merge["oid"]),
            "individual_tree": oid(merge["tree"]["oid"]), "approvals": approvals}


def git(cwd, env, *args, data=None):
    return subprocess.run(["git", "-C", str(cwd), *args], env=env, input=data,
                          stdout=subprocess.PIPE, check=True, timeout=90).stdout


MAX_MISSING_BATCH_BLOBS = 16
MAX_BATCH_BLOB_BYTES = 2 * 1024 * 1024
MAX_BATCH_REPAIR_SECONDS = 50


def fetch_batch_blob(repo, sha, timeout):
    # This is called only from the authenticated, owner-only preparation step.
    # The scratch repository never receives the token or an origin remote.
    reply = subprocess.check_output(["gh", "api", "--hostname", "github.com", "--method", "GET",
        f"repos/{repo}/git/blobs/{sha}", "--jq",
        f'select(.encoding == "base64" and .size <= {MAX_BATCH_BLOB_BYTES}) | {{sha, size, content}}'],
        timeout=timeout)
    need(reply and len(reply) <= 2 * MAX_BATCH_BLOB_BYTES, "batch blob exceeds the download limit")
    data = json.loads(reply)
    need(data["sha"] == sha and type(data["size"]) is int and
         0 <= data["size"] <= MAX_BATCH_BLOB_BYTES, "wrong batch blob metadata")
    content = base64.b64decode("".join(data["content"].splitlines()), validate=True)
    need(len(content) == data["size"], "wrong batch blob length")
    return content


def hydrate_batch_blobs(repo, base, heads, checkout, *, read_blob=fetch_batch_blob):
    """Supply missing bytes for the pinned native diff, no refs or working-tree edits."""
    from batch_rules import policy
    need(re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", repo), "invalid batch repository")
    base = oid(base)
    need(1 <= len(heads) <= 4 and len(set(heads)) == len(heads), "invalid batch heads")
    env = {"PATH": os.environ["PATH"], "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": os.devnull,
           "GIT_NO_REPLACE_OBJECTS": "1", "GIT_NO_LAZY_FETCH": "1", "GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C"}

    def local(*args, data=None):
        return git(checkout, env, *args, data=data)

    need(local("rev-parse", "HEAD").decode().strip() == base, "batch checkout is not pinned main")
    blobs = set()
    for value in heads:
        head = oid(value)
        fork = oid(local("merge-base", base, head).decode().strip())
        changed = local("diff", "--name-only", "--no-renames", "--no-ext-diff", "--no-textconv", "-z",
                        fork, head, "--")
        paths = set(filter(None, map(os.fsdecode, changed.split(b"\0"))))
        need(policy(paths) == "batch", "unexpected blob hydration scope")
        for revision in dict.fromkeys((fork, base, head)):
            entries = local("ls-tree", "--full-tree", "-z", revision, "--", *sorted(paths))
            for entry in filter(None, entries.split(b"\0")):
                header, name = entry.split(b"\t", 1)
                mode, kind, sha = header.decode("ascii").split()
                need(os.fsdecode(name) in paths and mode == "100644" and kind == "blob",
                     "unexpected blob hydration path or file mode")
                blobs.add(oid(sha))

    if not blobs:
        return 0
    ordered = sorted(blobs)
    found = local("cat-file", "--batch-check=%(objectname) %(objecttype)",
                  data=("\n".join(ordered) + "\n").encode()).decode("ascii").splitlines()
    need(len(found) == len(ordered), "incomplete local blob check")
    missing = []
    for sha, answer in zip(ordered, found):
        need(answer in (f"{sha} blob", f"{sha} missing"), "unexpected local blob check")
        if answer == f"{sha} missing":
            missing.append(sha)
    need(len(missing) <= MAX_MISSING_BATCH_BLOBS, "too many missing batch blobs; check the runner checkout")
    deadline = time.monotonic() + MAX_BATCH_REPAIR_SECONDS
    for sha in missing:
        remaining = deadline - time.monotonic()
        need(remaining > 0, "batch blob preparation timed out")
        content = read_blob(repo, sha, min(12, remaining))
        need(isinstance(content, bytes) and len(content) <= MAX_BATCH_BLOB_BYTES, "oversized batch blob")
        need(local("hash-object", "-t", "blob", "--stdin", data=content).decode().strip() == sha,
             "batch blob hash does not match the pinned revision")
        need(local("hash-object", "-w", "-t", "blob", "--stdin", data=content).decode().strip() == sha
             and local("cat-file", "-t", sha).strip() == b"blob", "could not store the pinned blob")
    return len(missing)


def plan(repo, numbers, checkout, read=snapshot, *, materialize=False):
    need(re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", repo), "invalid repository")
    need(2 <= len(numbers) <= 4 and len(set(numbers)) == len(numbers) and
         all(type(n) is int and n > 0 for n in numbers), "supply 2–4 distinct PR numbers, in order")
    return compose(repo, numbers, checkout, read, materialize=materialize, automatic=False)


def compose(repo, numbers, checkout, read, *, materialize, automatic, backlog=False):
    """Only the automatic test lane can take one member. It grants no merge authority."""
    need(1 <= len(numbers) <= 4 and len(numbers) == len(set(numbers)), "invalid batch size")
    need(not backlog or automatic, "backlog is test-only")
    initial = read(repo, numbers)
    base, members = initial
    need(len({m["head"] for m in members}) == len(members), "duplicate head")
    need([m["pr"] for m in members] == list(numbers), "wrong member order")
    # The trusted clone supplies immutable objects only. The scratch bare repo has no
    # checkout, hooks, configured merge drivers or remote, and never writes to the clone.
    with tempfile.TemporaryDirectory(prefix="goodnote-batch-") as scratch:
        env = {"PATH": os.environ["PATH"], "HOME": scratch, "GIT_CONFIG_NOSYSTEM": "1",
               "GIT_CONFIG_GLOBAL": os.devnull, "GIT_ATTR_NOSYSTEM": "1", "GIT_NO_REPLACE_OBJECTS": "1",
               "GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C"}
        for role in ("AUTHOR", "COMMITTER"):
            for key, value in (("NAME", "Batch planner"), ("EMAIL", "batch@invalid"),
                               ("DATE", "2000-01-01T00:00:00Z")):
                env[f"GIT_{role}_{key}"] = value
        objects = os.fsdecode(git(checkout, env, "rev-parse", "--path-format=absolute",
                                  "--git-path", "objects").rstrip(b"\n"))
        need(Path(objects).is_absolute() and "\n" not in objects and "\r" not in objects,
             "unsupported object directory")
        git(scratch, env, "init", "--bare", "--quiet", "--template=")
        (Path(scratch) / "objects/info/alternates").write_bytes(os.fsencode(objects) + b"\n")

        def run(*args, data=None):
            return git(scratch, env, *args, data=data)

        def tree(left, member):
            try:
                return oid(run("merge-tree", "--write-tree", "--no-messages", left, member["head"]).decode().strip())
            except subprocess.CalledProcessError as exc:
                if exc.returncode != 1 or backlog or not automatic:
                    raise
                raise MergeConflict(member["pr"], exc) from exc

        # Independent work often shares release notes. Permit that overlap only when Git
        # can reconcile it; changes to any shared source, tests or configuration stay separate.
        notes = {b"CHANGELOG.md", b"ios/CHANGELOG.md"}
        current, used, prefixes = base, set(), []
        attributes = Path(scratch) / "info/attributes"
        squash = base
        for m in members:
            attributes.unlink(missing_ok=True)
            head = m["head"]
            if backlog:
                # An old GitHub preview may have a different first parent. Rebuild against
                # pinned main. Only additive release notes may use the union driver.
                fork = oid(run("merge-base", base, head).decode().strip())
                stats = run("diff", "--numstat", "--no-renames", fork, head, "--", "CHANGELOG.md", "ios/CHANGELOG.md")
                need(all(line.split(b"\t")[1] == b"0" for line in stats.splitlines()),
                     f"#{m['pr']}: non-additive notes")
                attributes.parent.mkdir(exist_ok=True)
                attributes.write_text("/CHANGELOG.md merge=union\n/ios/CHANGELOG.md merge=union\n")
            try:
                single = tree(base, m)
            except subprocess.CalledProcessError as exc:
                if not backlog or exc.returncode != 1:
                    raise
                conflicts = exc.stdout.decode(errors="replace").splitlines()[1:]
                paths = sorted({p.split("\t")[-1] for p in conflicts})
                raise ValueError("合并冲突 " + ", ".join(paths)) from exc
            if not backlog or m.get("individual_tree"):
                need(single == m["individual_tree"], f"#{m['pr']}: local tree differs from preview")
            paths = set(run("diff", "--no-renames", "--no-ext-diff", "--name-only", "-z",
                            base, single, "--").split(b"\0")) - {b""}
            need(paths and not (paths.intersection(used) - notes), f"#{m['pr']}: empty or overlapping changes")
            if automatic:
                from batch_rules import policy
                # The trusted coordinator stays on main. Recheck actual source paths
                # and regular-file modes, independent of the API's list of changed files.
                scope = policy(os.fsdecode(p) for p in paths)
                need(scope == "batch" or (backlog and scope == "full" and len(numbers) == 1),
                     "unexpected automatic batch delta")
                if backlog:
                    need(sorted(os.fsdecode(path) for path in paths - notes) == m["paths"],
                         f"#{m['pr']}: changed source path set")
                for name in paths:
                    entry = run("ls-tree", "-z", single, "--", os.fsdecode(name))
                    need(entry.startswith(b"100644 blob "), "unexpected file type or deletion")
            elif materialize:
                # The workflow coordinator must remain byte-for-byte the trusted
                # main copy. Only reviewed native sources and notes enter a batch.
                from pr_scope import NATIVE_NOTE
                need(all(NATIVE_NOTE.fullmatch(os.fsdecode(p))
                         or re.fullmatch(rb"ios/(?:MilesWrite|MilesWriteTests|MilesWriteUITests)/(?:[A-Za-z0-9_]+/)*[A-Za-z0-9_]+\.swift", p)
                         for p in paths - notes), "non-native or infrastructure change: verify separately")
                for name in paths:
                    entry = run("ls-tree", "-z", single, "--", os.fsdecode(name))
                    need(not entry or entry.startswith(b"100644 blob "), "unexpected file type")
            used.update(paths)
            combined = single if current == base else tree(current, m)
            if automatic and not backlog:
                # GitHub squash does not record the previous PR head as a parent.
                # No union attributes here, even for additive changelog edits.
                if squash != base:
                    need(tree(squash, m) == combined, f"#{m['pr']}: squash and merge trees differ")
                squash = oid(run("commit-tree", combined, "-p", squash, data=b"squash\n").decode().strip())
            need(combined != run("rev-parse", current + "^{tree}").decode().strip(),
                 f"#{m['pr']}: no new change in the combined result")
            # Reject implicit directory moves or other interactions that silently change a
            # disjoint source edit. Compare modes, blob IDs and byte-exact names, not just lines.
            args = ("--", ".", ":(top,exclude)CHANGELOG.md", ":(top,exclude)ios/CHANGELOG.md")
            def delta(left, right):
                return run("diff", "--raw", "--no-abbrev", "--no-renames", "-z", left, right, *args)
            need(delta(current, combined) == delta(base, single), f"#{m['pr']}: changed source delta")
            prefixes.append(combined)
            current = oid(run("commit-tree", combined, "-p", current, "-p", head,
                              data=f"{'test' if automatic else 'reviewed'} batch step #{m['pr']}\n".encode()).decode().strip())
        if materialize:
            run("update-ref", "refs/heads/combined", current)
            git(checkout, env, "fetch", "--no-tags", "--no-write-fetch-head", "--no-recurse-submodules",
                scratch, "refs/heads/combined")
            need(git(checkout, env, "rev-parse", current + "^{tree}").decode().strip() == combined,
                 "could not bind local candidate")
    need(read(repo, numbers) == initial, "main, head, merge preview or review changed during planning")
    payload = {"schema": 1, "mode": "dry-run", "merge_authorized": False, "tests_run": False,
               "repository": repo, "base": base, "ordered_members": members,
               "combined_commit": current, "combined_tree": combined}
    if automatic:
        payload["prefix_trees"] = prefixes
    payload["plan_sha256"] = hashlib.sha256(json.dumps(payload, sort_keys=True,
        separators=(",", ":")).encode()).hexdigest()
    return payload


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--repo", required=True, metavar="OWNER/REPO")
    p.add_argument("--checkout", default=".", help="trusted full checkout with all selected heads and main")
    p.add_argument("--expect", help="require digest from an earlier plan")
    p.add_argument("pr", type=int, nargs="+", help="2–4 PR numbers, merge order left to right")
    a = p.parse_args()
    result = plan(a.repo, a.pr, a.checkout)
    need(a.expect is None or a.expect == result["plan_sha256"], "previous plan expired or inputs reordered")
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    try:
        main()
    except (ValueError, TypeError, AttributeError, KeyError, OSError, subprocess.SubprocessError) as exc:
        sys.exit(f"No batch plan; use separate PR review/verification. {exc}")
