"""Run python3 tests/garden-git.py. Needs Git and no build.

Round trips through tools/garden-git.py in temporary repositories, with
ordinary directories in place of a Garden project. Git itself says what each
commit holds. The last case is this checkout's own tree at HEAD.
"""
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
TOOL = ROOT / "tools/garden-git.py"
REVISION = "7MmPwD1TqgJXv3xKfZ8sYhRbCn5EoLu2WtQa9GrVe4k"
BINARY = bytes(range(256)) * 40
# Kills the tool as it makes its Nth call to Git, before or after Git ran, or
# makes the branch RACE just before the tool does.
KILLER = """#!/bin/sh
[ -n "$RACE" ] && [ "$6" = update-ref ] && "$GIT" update-ref "$RACE" main
n=$(($(cat "$COUNT") + 1)); echo $n > "$COUNT"
[ $n = "$KILL" ] && [ "$WHEN" = before ] && kill -9 $PPID && exit 1
"$GIT" "$@"; status=$?
[ $n = "$KILL" ] && [ "$WHEN" = after ] && kill -9 $PPID
exit $status
"""


class Repo:
    def __init__(self, tmp, name):
        self.tmp, self.root = tmp / name, tmp / name / "repo"
        self.root.mkdir(parents=True)
        self.env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        self.env.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1",
                        GIT_AUTHOR_NAME="Anna", GIT_AUTHOR_EMAIL="anna@example.com",
                        GIT_COMMITTER_NAME="Ben", GIT_COMMITTER_EMAIL="ben@example.com")
        self.git("init", "-q", "-b", "main")
        self.message = self.tmp / "message"
        self.message.write_text("Say hello\n\nBecause it was silent.\n")

    def git(self, *args, data=None):
        return subprocess.run(["git", *args], cwd=self.root, env=self.env, input=data, check=True,
                              stdout=subprocess.PIPE).stdout.decode(errors="surrogateescape").strip()

    def tool(self, *args, refused=None, env={}):
        done = subprocess.run([sys.executable, TOOL, *map(str, args)], cwd=self.root, env={**self.env, **env},
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        if refused is None:
            assert not done.returncode, done.stderr
        else:
            assert done.returncode == 1 and refused in done.stderr, (refused, done)
            assert "Traceback" not in done.stderr, done.stderr
        return done.stdout

    def commit(self, files):
        """Commit {path: bytes, (bytes, mode) or None} on main, unfiltered."""
        for path, body in files.items():
            if body is None:
                self.git("update-index", "--force-remove", path)
                continue
            body, mode = body if isinstance(body, tuple) else (body, "100644")
            blob = self.git("hash-object", "-w", "--stdin", data=body)
            self.git("update-index", "--add", "--cacheinfo", f"{mode},{blob},{path}")
        self.git("commit", "-qm", "Upstream")
        self.git("reset", "-q", "--hard")
        return self.git("rev-parse", "HEAD")

    def propose(self, base, before, after, branch="fix", **options):
        modes = [word for pair in options.pop("modes", []) for word in ("--mode", ":".join(pair))]
        return self.tool("propose", "--base", base, "--revision", REVISION, "--message", self.message,
                         "--branch", branch, *modes, before, after, **options)

    def branches(self):
        return self.git("for-each-ref", "--format=%(refname) %(objectname)")

    def changes(self, base, branch):
        return self.git("diff", "--no-renames", "--raw", "--abbrev=1", base, branch).splitlines()


def garden(tmp, name):
    """A repository with one of each kind of entry, seeded twice."""
    repo = Repo(tmp, name)
    base = repo.commit({
        "Makefile": b"all:\n\techo\n",
        ".gitattributes": b"*.txt text eol=crlf\nsecret export-ignore\n* ident\n",
        "docs/crlf.txt": b"one\r\ntwo\n$Id$\n",
        "secret": b"kept though export-ignore says otherwise",
        "empty": b"",
        "art/icon.png": BINARY,
        "run.sh": (b"#!/bin/sh\necho hi\n", "100755"),
        "fixtures/license": (b"../../outside/LICENSE", "120000"),
        "src/std/naïve name.g": b"-- caf\xc3\xa9\n",
        "src/a.g": b"one\ntwo\nthree\nfour\nfive\nsix\nseven\n",
        "src/b.g": b"b\n",
    })
    before, after = repo.tmp / "before", repo.tmp / "after"
    repo.tool("seed", base, before)
    shutil.copytree(before, after)
    return repo, base, before, after


def round_trip(tmp):
    repo, base, before, after = garden(tmp, "round_trip")
    assert not [p for p in before.rglob("*") if p.is_symlink() or p.is_file() and p.stat().st_mode & 0o111]
    assert (before / "fixtures/license").read_bytes() == b"../../outside/LICENSE"
    assert (before / "docs/crlf.txt").read_bytes() == b"one\r\ntwo\n$Id$\n"

    refs = repo.branches()
    out = repo.propose(base, before, after)
    assert "no change" in out and "tree " + repo.git("rev-parse", base + "^{tree}") in out, out
    assert repo.branches() == refs

    (after / "src/a.g").write_bytes(b"ONE\ntwo\nthree\nfour\nfive\nsix\nseven\n")
    (after / "art/icon.png").write_bytes(BINARY[::-1])
    (after / "run.sh").write_bytes(b"#!/bin/sh\necho hello\n")
    (after / "fixtures/license").write_bytes(b"../secret")
    (after / "new/deep").mkdir(parents=True)
    (after / "new/deep/raw.bin").write_bytes(b"\0\r\n\xff")
    (after / "src/b.g").unlink()
    (repo.root / "src/b.g").write_bytes(b"unsaved work in the checkout\n")
    (repo.root / "staged").write_bytes(b"")
    repo.git("add", "staged")
    state = repo.git("status", "--porcelain")
    out = repo.propose(base, before, after)
    assert repo.git("status", "--porcelain") == state, "the checkout or its index changed"
    kinds = [row.split() for row in repo.changes(base, "fix")]
    assert [(k[0][1:], k[1], k[4], " ".join(k[5:])) for k in kinds] == [
        ("100644", "100644", "M", "art/icon.png"), ("120000", "120000", "M", "fixtures/license"),
        ("000000", "100644", "A", "new/deep/raw.bin"), ("100755", "100755", "M", "run.sh"),
        ("100644", "100644", "M", "src/a.g"), ("100644", "000000", "D", "src/b.g")], kinds
    assert repo.git("rev-parse", "fix^") == base and repo.git("rev-parse", "main") == base
    assert repo.git("log", "-1", "--format=%B", "fix") == (
        "Say hello\n\nBecause it was silent.\n\nGarden-Revision: " + REVISION)
    # The branch gives back exactly the directory that was proposed.
    again = repo.tmp / "again"
    repo.tool("seed", "fix", again)
    subprocess.run(["diff", "-r", after, again], check=True)
    # As a patch on a fresh clone, the change gives the same tree.
    clone = repo.tmp / "clone"
    patch = subprocess.run(["git", "format-patch", "-1", "--stdout", "--binary", "fix"], cwd=repo.root,
                           env=repo.env, check=True, stdout=subprocess.PIPE).stdout
    repo.git("clone", "-q", repo.root, clone)
    subprocess.run(["git", "am", "-q", "--keep-cr"], cwd=clone, env=repo.env, input=patch, check=True)
    tree = subprocess.check_output(["git", "rev-parse", "HEAD^{tree}"], cwd=clone, env=repo.env, text=True).strip()
    assert tree == repo.git("rev-parse", "fix^{tree}")

    # Asked again, the same answer. A different proposal never takes its place.
    assert repo.propose(base, before, after) == out
    message = repo.message.read_bytes()
    repo.message.write_bytes(b"Say goodbye\n")
    repo.propose(base, before, after, refused="already holds another commit")
    # The rule line would end the message for git interpret-trailers.
    repo.message.write_bytes(b"Say hello\n\n---\n\nMore.\n\nCo-Authored-By: C <c@x>\nGarden-Revision: old\n"
                             b"garden-revision : older\nCo-Authored-By: D <d@x>\n")
    repo.propose(base, before, after, "again")
    assert repo.git("log", "-1", "--format=%(trailers)", "again").splitlines() == [
        "Co-Authored-By: C <c@x>", "Co-Authored-By: D <d@x>", "Garden-Revision: " + REVISION]
    assert "old" not in repo.git("log", "-1", "--format=%B", "again")
    repo.message.write_bytes(b"\n")
    repo.propose(base, before, after, "empty", refused="no message")
    repo.message.write_bytes(message)
    other = repo.git("commit-tree", "-m", "The same files", base + "^{tree}")
    repo.propose(other, before, after, refused="already holds another commit")
    # A branch under the name is another branch, and Git cannot hold both.
    repo.propose(base, before, after, "deep/one")
    repo.propose(base, before, after, "deep", refused="git update-ref")
    (after / "src/a.g").write_bytes(b"later\n")
    repo.propose(base, before, after, refused="already holds another commit")
    assert "commit " + repo.git("rev-parse", "fix") in out


def mode_changes(tmp):
    repo, base, before, after = garden(tmp, "mode_changes")
    (after / "run.sh").rename(after / "go.sh")
    repo.propose(base, before, after, refused="run.sh, of mode 100755, is gone")
    repo.propose(base, before, after, modes=[("100755", "nowhere")], refused="does not have")
    repo.propose(base, before, after, modes=[("100600", "go.sh")], refused="--mode takes")
    repo.propose(base, before, after, modes=[("100755", "go.sh")])
    assert [row.split()[1::3] for row in repo.changes(base, "fix")] == [["100755", "A"], ["000000", "D"]]

    (after / "go.sh").rename(after / "run.sh")
    (after / "tool.py").write_bytes(b"#!/usr/bin/env python3\n")
    repo.propose(base, before, after, "tool", refused="tool.py is new and starts with #!")
    repo.propose(base, before, after, "tool", modes=[("100644", "tool.py")])
    (after / "tool.py").unlink()
    (after / "src/b.g").chmod(0o755)
    repo.propose(base, before, after, "bits", refused="src/b.g is executable on disk")
    repo.propose(base, before, after, "bits", modes=[("100755", "src/b.g")])
    assert repo.changes(base, "bits")[0].split()[:2] == [":100644", "100755"]
    (after / "src/b.g").chmod(0o644)
    (after / "src/alias").write_bytes(b"../src/b.g")
    (after / "folder").write_bytes(b"src/std")
    repo.propose(base, before, after, "link", modes=[("120000", "src/alias"), ("120000", "folder")])
    assert repo.git("ls-tree", "link", "src/alias").startswith("120000")

    # A name from an agent prints on one line and moves no cursor.
    (after / "z\ncommit 0\x1b[1A\u202e").write_bytes(b"")
    (after / "\u00e9").write_bytes(b"")
    out = repo.propose(base, before, after, "names", modes=[("120000", "src/alias"), ("120000", "folder")],
                       env={"PYTHONIOENCODING": "ascii"})
    assert "\nA 100644 z\\ncommit 0\\x1b[1A\\u202e\n" in out and "\x1b" not in out, out
    assert "\nA 120000 folder -> src/std\n" in out, out


def refusals(tmp):
    repo, base, before, after = garden(tmp, "refusals")
    outside = repo.tmp / "outside"
    outside.mkdir()
    (outside / "key").write_bytes(b"not in the tree")
    refs = repo.branches()

    def case(refused, change, modes=[]):
        copy = repo.tmp / "case"
        shutil.copytree(before, copy)
        (copy / "src/a.g").write_bytes(b"a good change beside the bad one\n")
        change(copy)
        repo.propose(base, before, copy, modes=modes, refused=refused)
        assert repo.branches() == refs, refused
        (copy / "src").chmod(0o755)
        shutil.rmtree(copy)

    def link(target):
        return lambda copy: (copy / "fixtures/license").write_bytes(target)

    def replaced(copy):
        shutil.rmtree(copy / "src/std")
        (copy / "src/std").symlink_to(outside)

    case("key: not an ordinary file", lambda copy: (copy / "key").symlink_to(outside / "key"))
    case("folder: not an ordinary file", lambda copy: (copy / "folder").symlink_to(outside))
    case("src/std: not an ordinary file", replaced)
    case("pipe: not an ordinary file", lambda copy: os.mkfifo(copy / "pipe"))
    case("nothing: Git cannot hold an empty folder", lambda copy: (copy / "nothing").mkdir())
    for name in (".git", "src/.GIT", "src/.g\u200cit"):
        def hidden(copy):
            (copy / name).mkdir()
            (copy / name / "config").write_bytes(b"[core]\n")
        case(name.replace("\u200c", "\\u200c") + "/config: Git does not take this path", hidden)
    for target in (b"", b"/etc/passwd", b"../../key", b"../../secret", b"../secret\n", b"..", b"../", b".",
                   b"../src/../secret", b"../absent/../secret", b"../src/b.g/../../secret", b"../src/", b"../absent",
                   b"../.git/config", b"../.git/config\0/../../secret", b"..\0x/../secret", b"license"):
        case("is not the plain path of", link(target))
    for target in (b"/src/b.g", b"fixtures/license", b"fixtures/license/../../secret", b"SRC/b.g", b"../secret"):
        case("l: the symlink target", lambda copy: (copy / "l").write_bytes(target), [("120000", "l")])
    if os.getuid():
        case("Permission denied", lambda copy: (copy / "src").chmod(0))
    repo.tool("propose", "--base", base, "--revision", "5e" * 32, "--message", repo.message, "--branch", "fix",
              before, after, refused="--revision takes")
    repo.propose(base, before, after, branch="a..b", refused="check-ref-format")
    repo.propose(base, before, repo.tmp / "absent", refused="No such file")
    alias = repo.tmp / "alias"
    alias.symlink_to(after)
    repo.propose(base, before, alias, refused="not a directory")
    repo.tool("seed", base, after, refused="already exists")
    repo.tool("seed", "nonsense", repo.tmp / "n", refused="git rev-parse")

    # What a commit holds and Garden, or this disk, cannot.
    blob = repo.git("hash-object", "-w", "--stdin", data=b"x")

    def committed(rows):
        for path in rows:
            repo.git("update-index", "--add", "--cacheinfo", path)
        commit = repo.git("commit-tree", "-m", "Odd", repo.git("write-tree"))
        repo.git("reset", "-q")
        return commit

    odd = {"mode 160000": [f"160000,{base},module"], "not UTF-8": [f"100644,{blob},caf\udce9"],
           "cannot hold this name": [f"100644,{blob},{'n' * 256}"]}
    if (repo.tmp / "MESSAGE").exists():  # a disk that folds case, as a Mac's does
        odd["cannot tell it from another path"] = [f"100644,{blob},SECRET"]
        odd["the directory just written"] = [f"100644,{blob},SRC/other.g"]
    for refused, rows in odd.items():
        repo.tool("seed", committed(rows), repo.tmp / "odd", refused=refused)
        assert not [p for p in repo.tmp.iterdir() if "odd" in p.name], "part of a seed was left"
    inner = repo.git("mktree", data=f"100644 blob {blob}\tconfig\n".encode())
    outer = repo.git("mktree", data=f"040000 tree {inner}\t.git\n".encode())
    repo.tool("seed", repo.git("commit-tree", "-m", "Odd", outer), repo.tmp / "odd",
              refused=".git/config: Git does not take this path")
    assert not (repo.tmp / "odd").exists()
    assert repo.branches() == refs


def moved_upstream(tmp):
    repo, base, before, after = garden(tmp, "moved_upstream")
    (after / "src/a.g").write_bytes(b"ONE\ntwo\nthree\nfour\nfive\nsix\nseven\n")
    (after / "src/b.g").chmod(0o755)
    repo.propose(base, before, after, modes=[("100755", "src/b.g")])
    fix, candidate = repo.git("rev-parse", "fix"), repo.tmp / "candidate"
    assert "the reviewed tree stands" in repo.tool("merge", "fix", base, candidate)
    assert not candidate.exists()

    # Upstream edits the same file elsewhere, another file, and an asset.
    onto = repo.commit({"src/a.g": b"one\ntwo\nthree\nfour\nfive\nsix\nSEVEN\n", "Makefile": b"all:\n",
                        "art/icon.png": BINARY[1:]})
    # The old revision on the new base would take upstream's changes back.
    repo.propose(onto, before, after, "stale", refused="before is not the base commit: 3 paths differ")
    out = repo.tool("merge", "fix", "main", candidate)
    assert out.startswith(f"base {onto}\n"), "the later steps need the commit, since main moves"
    assert "review and run this candidate" in out and "--mode 100755:src/b.g" in out, out
    assert (candidate / "src/a.g").read_bytes() == b"ONE\ntwo\nthree\nfour\nfive\nsix\nSEVEN\n"
    assert (candidate / "art/icon.png").read_bytes() == BINARY[1:]
    assert repo.git("for-each-ref", "--format=%(refname:short)").split() == ["fix", "main"], "a merge committed"
    assert repo.git("rev-parse", "fix") == fix

    # Reviewed again, it goes on the new base and holds only this change.
    now = repo.tmp / "now"
    repo.tool("seed", onto, now)
    repo.propose(onto, now, candidate, "fix-2", modes=[("100755", "src/b.g")])
    assert repo.git("diff", "--name-only", onto, "fix-2").split() == ["src/a.g", "src/b.g"]
    assert "tree " + repo.git("rev-parse", "fix-2^{tree}") in out, "what was reviewed is not what was committed"
    repo.git("reset", "-q", "--hard", "fix-2")
    assert "upstream has this change" in repo.tool("merge", "fix", "main", repo.tmp / "unused")

    # Every path that upstream lacks gets its mode, since propose will ask.
    repo.git("reset", "-q", "--hard", base)
    second = repo.tmp / "second"
    shutil.copytree(before, second)
    (second / "run.sh").rename(second / "it's.sh")
    (second / "note").write_bytes(b"")
    for name in ("-dash", "a\\nb", "e\u200dz"):
        (second / name).write_bytes(b"")
    # As printed: a backslash and what does not print are escaped.
    stated = [("100644", name) for name in ("-dash", "a\\\\nb", "e\\u200dz", "it's.sh", "note")]
    repo.propose(base, before, second, "second", modes=stated)
    onto = repo.commit({"Makefile": b"new:\n"})
    out = repo.tool("merge", "second", onto, repo.tmp / "candidate-2")
    words = [shlex.split(row) for row in out.splitlines() if row.startswith("--mode")]
    assert words == [["--mode", ":".join(pair)] for pair in stated], out
    repo.tool("seed", onto, repo.tmp / "now-2")
    repo.propose(onto, repo.tmp / "now-2", repo.tmp / "candidate-2", "second-2", modes=[w[1].split(":", 1) for w in words])

    # Both changed one line, then one side removed the file.
    repo.git("reset", "-q", "--hard", base)
    repo.commit({"src/a.g": b"1\ntwo\nthree\nfour\nfive\nsix\nseven\n"})
    refs = repo.branches()
    repo.tool("merge", "fix", "main", repo.tmp / "unused", refused="both sides changed src/a.g. The proposal is unch")
    repo.git("reset", "-q", "--hard", base)
    repo.commit({"src/a.g": None})
    repo.tool("merge", "fix", "main", repo.tmp / "unused", refused="both sides changed src/a.g")
    repo.git("checkout", "-q", "--orphan", "other")
    repo.git("commit", "-qm", "Unrelated")
    repo.tool("merge", "fix", "other", repo.tmp / "unused", refused="does not contain")
    repo.tool("merge", base, "fix", repo.tmp / "unused", refused="is not a proposal")
    assert not (repo.tmp / "unused").exists() and repo.git("rev-parse", "fix") == fix
    assert refs.split()[1] == fix


def interruptions(tmp):
    """Kill the tool at each call to Git. Nothing is published in part and a retry completes."""
    repo, base, before, after = garden(tmp, "interruptions")
    (after / "src/a.g").write_bytes(b"changed\n")
    (after / "src/c.g").write_bytes(b"added\n")
    wrapper = repo.tmp / "bin/git"
    wrapper.parent.mkdir()
    wrapper.write_text(KILLER)
    wrapper.chmod(0o755)
    env = {**repo.env, "PATH": f"{wrapper.parent}:{os.environ['PATH']}", "GIT": shutil.which("git")}

    def killed(when, n, *args):
        count = repo.tmp / f"count-{when}-{n}"
        count.write_text("0")
        done = subprocess.run([sys.executable, TOOL, *map(str, args)], cwd=repo.root, stdout=subprocess.DEVNULL,
                              env={**env, "COUNT": str(count), "KILL": str(n), "WHEN": when}, stderr=subprocess.DEVNULL)
        assert done.returncode in (0, -9), done
        return done.returncode != 0

    def propose(at):
        """Whether the kill came, and whether the branch was there after it."""
        when, n = at
        branch = f"fix-{when}-{n}"
        dead = killed(when, n, "propose", "--base", base, "--revision", REVISION, "--message", repo.message,
                      "--branch", branch, before, after)
        published = bool(repo.git("for-each-ref", "refs/heads/" + branch))
        if published:
            assert repo.git("diff", "--name-only", base, branch).split() == ["src/a.g", "src/c.g"]
        out = repo.propose(base, before, after, branch)
        assert "commit " + repo.git("rev-parse", branch) in out
        return dead, published

    def seed(n):
        directory = repo.tmp / f"seeded-{n}"
        dead = killed("before", n, "seed", base, directory)
        written = directory.exists()
        if not written:
            repo.tool("seed", base, directory)
        subprocess.run(["diff", "-r", before, directory], check=True)
        return dead, written

    count = repo.tmp / "count"
    count.write_text("0")
    repo.propose(base, before, after, "raced", refused="git update-ref",
                 env={**env, "COUNT": str(count), "RACE": "refs/heads/raced"})
    assert repo.git("rev-parse", "raced") == base, "another's branch was replaced"

    with ThreadPoolExecutor(4) as pool:
        for when in ("before", "after"):
            ends = list(pool.map(propose, [(when, n) for n in range(1, 25)]))
            dead = [end for end in ends if end[0]]
            # Only a kill after update-ref returned finds the branch.
            assert 10 < len(dead) < 24 and sum(end[1] for end in dead) == (when == "after"), ends
        ends = list(pool.map(seed, range(1, 13)))
        # The directory is there for the last call, which prints the tree, and no sooner.
        assert ends.count((True, True)) == 1 and (False, True) in ends and (False, False) not in ends, ends


def own_tree(tmp):
    """This checkout's HEAD, from its own objects and into a repository of its own."""
    repo = Repo(tmp, "own_tree")
    objects = subprocess.check_output(["git", "rev-parse", "--path-format=absolute", "--git-path", "objects"],
                                      cwd=ROOT, text=True)
    (repo.root / ".git/objects/info/alternates").write_text(objects)
    head = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
    before, after = repo.tmp / "before", repo.tmp / "after"
    out = repo.tool("seed", head, before)
    tree = repo.git("rev-parse", head + "^{tree}")
    paths = repo.git("ls-tree", "-r", "--name-only", "-z", head).split("\0")[:-1]
    assert f"tree {tree}\nfiles {len(paths)}\n" in out, out
    shutil.copytree(before, after)
    assert repo.propose(head, before, after) == f"base {head}\ntree {tree}\nno change\n"

    with (after / "src/std/text.g").open("ab") as file:
        file.write(b"\n-- One comment.\n")
    repo.propose(head, before, after)
    rows = [row.split("\t") for row in repo.git("diff", "--numstat", head, "fix").splitlines()]
    assert rows == [["2", "0", "src/std/text.g"]], rows
    print(f"  {len(paths)} files, tree {tree}")


def main():
    with tempfile.TemporaryDirectory() as name:
        tmp = Path(name)
        cases = round_trip, mode_changes, refusals, moved_upstream, interruptions, own_tree
        with ThreadPoolExecutor(4) as pool:
            for case, done in [(case, pool.submit(case, tmp)) for case in cases]:
                done.result()
                print("ok", case.__name__, flush=True)


if __name__ == "__main__":
    main()
