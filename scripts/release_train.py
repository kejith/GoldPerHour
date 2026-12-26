"""The release stack: finished releases wait on the branch `beta`, one leaves for `main` per day.

    python3 scripts/release_train.py status   # what is queued, and for how many days it lasts
    python3 scripts/release_train.py check    # is every queued release fit to leave on its own?
    python3 scripts/release_train.py next     # "<commit> <version>" of the next release, nothing if empty
    python3 scripts/release_train.py rebase   # put beta back on top of main after a direct push to main

`beta` is `main` plus commits on top. The commit that changes `## Version:` in the .toc closes a release;
commits before it belong to it, commits after the last one are open work and stay on `beta`.
A release leaves by fast-forwarding `main` to its closing commit, so `beta` never needs a merge.
Compares origin/main with origin/beta; --main and --beta name other refs.
"""

import argparse
import glob
import os
import re
import subprocess
import sys
import tempfile

TARGET = 7  # releases that should be waiting


def git(*args, ok_to_fail=False):
    result = subprocess.run(["git", *args], capture_output=True, text=True, encoding="utf-8")
    if result.returncode and not ok_to_fail:
        sys.exit(f"git {' '.join(args)}: {result.stderr.strip()}")
    return None if result.returncode else result.stdout


def toc_name():
    root = git("rev-parse", "--show-toplevel").strip()
    tocs = glob.glob(os.path.join(root, "*.toc"))
    if len(tocs) != 1:
        sys.exit(f"expected one .toc in the repository root, found {len(tocs)}")
    return os.path.basename(tocs[0])


def version_at(ref, toc):
    match = re.search(r"^## Version:\s*(\S+)", git("show", f"{ref}:{toc}"), re.M)
    if not match:
        sys.exit(f"{toc} has no version at {ref}")
    return match.group(1)


def key(version):
    if not re.fullmatch(r"\d+\.\d+\.\d+", version):
        sys.exit(f"{version} is not a version of the form 1.2.3")
    return tuple(int(part) for part in version.split("."))


def has_changelog(ref, version):
    text = git("show", f"{ref}:CHANGELOG.md", ok_to_fail=True) or ""
    match = re.search(rf"^## \[{re.escape(version)}\][^\n]*\n(.*?)(?=^## \[|\Z)", text, re.M | re.S)
    return bool(match and match.group(1).strip())


def read_stack(main, beta, toc):
    """Returns the queued releases as (commit, version, subject), oldest first, and the open commits."""
    releases, pending = [], []
    version = version_at(main, toc)
    for commit in git("rev-list", "--reverse", "--first-parent", f"{main}..{beta}").split():
        pending.append(commit)
        here = version_at(commit, toc)
        if here != version:
            releases.append((commit, here, git("log", "-1", "--format=%s", commit).strip()))
            version, pending = here, []
    return releases, pending


def problems(main, beta, toc, releases):
    if git("merge-base", "--is-ancestor", main, beta, ok_to_fail=True) is None:
        return [f"{beta} does not contain {main}: rebase beta onto main"]
    found = []
    before, previous = main, version_at(main, toc)
    for commit, version, _ in releases:
        if key(version) <= key(previous):
            found.append(f"{version} follows {previous}: versions must rise")
        if git("rev-parse", "-q", "--verify", f"refs/tags/v{version}", ok_to_fail=True):
            found.append(f"{version} is already tagged")
        if not has_changelog(commit, version):
            found.append(f"{version} has no entries in CHANGELOG.md at its own commit")
        # The token of a workflow may not push changes to workflow files.
        if git("diff", "--name-only", before, commit, "--", ".github/workflows").strip():
            found.append(f"{version} changes .github/workflows: put that on main directly, then rebase beta")
        before, previous = commit, version
    return found


def rebase(main, beta, push):
    """Puts `beta` on top of `main` again. Works in a throwaway worktree, so the checkout stays as it is."""
    if git("merge-base", "--is-ancestor", main, beta, ok_to_fail=True) is not None:
        print(f"{beta} already contains {main}")
        return
    old = git("rev-parse", beta).strip()
    with tempfile.TemporaryDirectory() as folder:
        tree = os.path.join(folder, "beta")
        git("worktree", "add", "--quiet", "--detach", tree, old)
        try:
            done = subprocess.run(["git", "-C", tree, "rebase", "--quiet", main], capture_output=True, text=True)
            if done.returncode:
                subprocess.run(["git", "-C", tree, "rebase", "--abort"], capture_output=True)
                sys.exit(f"{beta} conflicts with {main}, rebase it by hand:\n{done.stdout}{done.stderr}")
            new = git("-C", tree, "rev-parse", "HEAD").strip()
        finally:
            git("worktree", "remove", "--force", tree)
    if beta.startswith("origin/"):
        git("update-ref", f"refs/remotes/{beta}", new, old)
    print(f"rebased {beta}: {old[:7]} -> {new[:7]}")
    if push:
        # With a lease: a push to beta that happened meanwhile is never overwritten.
        name = beta.removeprefix("origin/")
        git("push", f"--force-with-lease=refs/heads/{name}:{old}", "origin", f"{new}:refs/heads/{name}")
        print(f"pushed {name}")


def main():
    parser = argparse.ArgumentParser(description="The release stack on the branch beta.")
    parser.add_argument("command", choices=["status", "check", "next", "rebase"])
    parser.add_argument("--push", action="store_true", help="with rebase: also update the branch on GitHub")
    parser.add_argument("--main", default="origin/main")
    parser.add_argument("--beta", default="origin/beta")
    args = parser.parse_args()

    toc = toc_name()
    if git("rev-parse", "-q", "--verify", args.beta, ok_to_fail=True) is None:
        sys.exit(f"{args.beta} does not exist")
    if args.command == "rebase":
        rebase(args.main, args.beta, args.push)
        return
    releases, pending = read_stack(args.main, args.beta, toc)
    found = problems(args.main, args.beta, toc, releases)

    if args.command == "next":
        # Only the release that leaves now has to be fit; `check` looks at the rest.
        found = problems(args.main, args.beta, toc, releases[:1])
        if found:
            sys.exit("\n".join(found))
        if releases:
            print(releases[0][0], releases[0][1])
        return

    if args.command == "status":
        print(f"released: {version_at(args.main, toc)}")
        for day, (commit, version, subject) in enumerate(releases, 1):
            print(f"  day {day}: {version}  {commit[:7]}  {subject}")
        print(f"queued: {len(releases)} of {TARGET}, open commits: {len(pending)}")
    if found:
        sys.exit("\n".join(f"problem: {line}" for line in found))
    if args.command == "check":
        print(f"stack ok: {len(releases)} releases")


if __name__ == "__main__":
    main()
