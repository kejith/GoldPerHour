"""Runs scripts/release_train.py against throwaway repositories.

    uv run tests/test_release_train.py
"""

import os
import subprocess
import sys
import tempfile

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "scripts", "release_train.py")
ENV = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
ENV.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_SYSTEM=os.devnull)
for role in ("AUTHOR", "COMMITTER"):
    ENV.update({f"GIT_{role}_NAME": "test", f"GIT_{role}_EMAIL": "test@example.com"})


class Repo:
    """A clone with a bare origin: main and beta at version 1.0.0, tagged."""

    def __init__(self, root):
        self.path = os.path.join(root, "clone")
        origin = os.path.join(root, "origin.git")
        subprocess.run(["git", "init", "-q", "--bare", "-b", "main", origin], check=True, env=ENV)
        subprocess.run(["git", "init", "-q", "-b", "main", self.path], check=True, env=ENV)
        self.git("remote", "add", "origin", origin)
        self.release("1.0.0")
        self.git("tag", "v1.0.0")
        self.git("switch", "-q", "-c", "beta")
        self.push()

    def git(self, *args):
        return subprocess.run(
            ["git", *args], cwd=self.path, env=ENV, check=True, capture_output=True, text=True
        ).stdout.strip()

    def push(self):
        self.git("push", "-q", "--force", "--tags", "origin", "main", "beta")

    def commit(self, name, text="x\n", subject="work"):
        path = os.path.join(self.path, name)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "a", encoding="utf-8") as f:
            f.write(text)
        self.git("add", "-A")
        self.git("commit", "-q", "-m", subject)
        return self.git("rev-parse", "HEAD")

    def release(self, version, notes="- Something new.\n"):
        with open(os.path.join(self.path, "Addon.toc"), "w", encoding="utf-8") as f:
            f.write(f"## Title: Addon\n## Version: {version}\n")
        return self.commit("CHANGELOG.md", f"## [{version}]\n\n{notes}\n", f"Release {version}")

    def train(self, *command):
        return subprocess.run(
            [sys.executable, SCRIPT, *command], cwd=self.path, env=ENV, capture_output=True, text=True
        )

    def depart(self):
        """What the workflow does with the answer of `next`."""
        result = self.train("next")
        assert result.returncode == 0, result.stderr
        if not result.stdout.strip():
            return None
        commit, version = result.stdout.split()
        self.git("push", "-q", "--atomic", "origin", f"{commit}:refs/heads/main", f"{commit}:refs/tags/v{version}")
        self.git("fetch", "-q", "--tags", "origin")
        return version


def test_one_release_per_day_in_order(repo):
    repo.commit("a.lua")
    repo.release("1.1.0")
    repo.release("1.1.1")
    repo.release("1.10.0")
    repo.commit("open.lua")
    repo.push()
    assert repo.train("check").returncode == 0
    status = repo.train("status").stdout
    assert "queued: 3 of 7, open commits: 1" in status, status
    assert [repo.depart() for _ in range(4)] == ["1.1.0", "1.1.1", "1.10.0", None]
    assert "open.lua" not in repo.git("ls-tree", "--name-only", "origin/main"), "open work was released"


def test_work_before_a_release_leaves_with_it(repo):
    repo.commit("a.lua")
    repo.release("1.1.0")
    repo.commit("b.lua")
    repo.release("1.2.0")
    repo.push()
    repo.depart()
    files = repo.git("ls-tree", "--name-only", "origin/main").split()
    assert "a.lua" in files and "b.lua" not in files, files


def test_hotfix_on_main_blocks_until_beta_is_rebased(repo):
    repo.release("1.1.0")
    repo.push()
    repo.git("switch", "-q", "main")
    repo.commit("fix.lua")
    repo.push()
    result = repo.train("next")
    assert result.returncode and "rebase beta" in result.stderr, result.stderr
    repo.git("switch", "-q", "beta")
    repo.git("rebase", "-q", "main")
    repo.push()
    assert repo.depart() == "1.1.0"


def hotfix(repo, name, text="x\n"):
    repo.git("switch", "-q", "main")
    repo.commit(name, text, "hotfix")
    repo.git("push", "-q", "origin", "main")
    repo.git("switch", "-q", "beta")


def test_rebase_puts_beta_back_on_main(repo):
    repo.commit("a.lua")
    repo.release("1.1.0")
    repo.release("1.2.0")
    repo.push()
    hotfix(repo, "fix.lua")
    before = repo.git("rev-parse", "HEAD")
    result = repo.train("rebase", "--push")
    assert result.returncode == 0, result.stderr
    assert repo.git("rev-parse", "HEAD") == before and not repo.git("status", "--porcelain"), "the checkout moved"
    assert "beta" not in repo.git("worktree", "list").replace("[beta]", ""), "worktree left behind"
    repo.git("fetch", "-q", "origin")
    assert repo.train("check").returncode == 0
    assert [repo.depart() for _ in range(3)] == ["1.1.0", "1.2.0", None]
    assert "fix.lua" in repo.git("ls-tree", "--name-only", "origin/main").split()
    assert "already contains" in repo.train("rebase", "--push").stdout


def test_rebase_after_a_release_from_an_unpushed_rebase(repo):
    """GitHub may refuse the rebased beta. Then a release leaves main, and beta still has the old commits."""
    repo.release("1.1.0")
    repo.release("1.2.0")
    repo.push()
    hotfix(repo, "fix.lua")
    assert repo.train("rebase").returncode == 0
    assert repo.depart() == "1.1.0"
    repo.git("fetch", "-q", "origin", "+beta:refs/remotes/origin/beta")
    assert repo.train("next").returncode, "beta should be behind here"
    result = repo.train("rebase", "--push")
    assert result.returncode == 0, result.stderr
    assert [repo.depart() for _ in range(2)] == ["1.2.0", None]


def test_rebase_stops_at_a_conflict(repo):
    repo.commit("a.lua", "beta\n")
    repo.release("1.1.0")
    repo.push()
    hotfix(repo, "a.lua", "main\n")
    before = repo.git("rev-parse", "origin/beta")
    result = repo.train("rebase", "--push")
    assert result.returncode and "conflicts" in result.stderr, result.stderr
    assert repo.git("ls-remote", "origin", "refs/heads/beta").split()[0] == before, "beta changed"
    assert len(repo.git("worktree", "list").splitlines()) == 1, "worktree left behind"


def test_unfit_releases_are_named(repo):
    def expect(text):
        repo.push()
        result = repo.train("check")
        assert result.returncode and text in result.stderr, (text, result.stderr)
        repo.git("reset", "-q", "--hard", "main")

    repo.release("1.1.0", notes="")
    expect("1.1.0 has no entries")
    repo.release("0.9.0")
    expect("versions must rise")
    repo.commit(".github/workflows/ci.yml")
    repo.release("1.1.0")
    expect("changes .github/workflows")
    repo.release("1.1.0")
    repo.git("tag", "v1.1.0")
    expect("already tagged")


def test_a_later_problem_does_not_stop_today(repo):
    repo.release("1.1.0")
    repo.release("1.2.0", notes="")
    repo.push()
    assert repo.train("check").returncode
    assert repo.depart() == "1.1.0"
    assert repo.train("next").returncode


if __name__ == "__main__":
    for name, test in list(globals().items()):
        if name.startswith("test_"):
            with tempfile.TemporaryDirectory() as root:
                test(Repo(root))
            print("ok", name)
    print("all ok")
