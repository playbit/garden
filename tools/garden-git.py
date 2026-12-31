#!/usr/bin/env python3
"""Carry a reviewed Garden revision to Git. Run it in the integration checkout.

  seed COMMIT DIR       write a commit's files for Garden to import
  propose ...           commit the difference between two exported revisions
  merge COMMIT ONTO DIR write a proposal merged with a newer upstream

A directory holds each path's exact Git bytes as an ordinary file, a symlink
as a file with its target. Garden keeps no file modes. A path keeps the mode
it has in the base commit, a new one is 100644, and --mode states another.

Nothing here pushes, moves a branch or touches the checkout and its index.
docs/running.md, "Send a Garden revision to Git"."""
import argparse
import functools
import hashlib
import os
from pathlib import Path
import re
import shlex
import shutil
import stat
import subprocess
import sys
import tempfile

FILE, EXECUTABLE, SYMLINK = "100644", "100755", "120000"


class Refused(Exception):
    pass


def git(*args, data=None, index=None, ok=(0,)):
    # Only merge-tree reads attributes. No filter converts a file's bytes.
    # A path that a Mac or Windows checkout would take for .git is refused.
    env = {k: v for k, v in os.environ.items() if k not in ("GIT_INDEX_FILE", "GIT_LITERAL_PATHSPECS")}
    if index:
        env["GIT_INDEX_FILE"] = str(index)
    command = ["git", "--no-replace-objects", "-c", "core.protectHFS=true", "-c", "core.protectNTFS=true", *args]
    done = subprocess.run(command, input=data, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
    if done.returncode not in ok:
        raise Refused(f"git {args[0]}: {done.stderr.decode(errors='replace').strip() or done.returncode}")
    return done.stdout if ok == (0,) else (done.returncode, done.stdout)


def line(*args, **options):
    return git(*args, **options).decode().strip()


def commit_id(name):
    return line("rev-parse", "--verify", "--quiet", "--end-of-options", name + "^{commit}")


def show(path):
    """A path on one line, unambiguous. An agent's name may hold a newline or ESC."""
    text = path.decode(errors="backslashreplace")
    return "".join(c if c.isprintable() and c != "\\" else c.encode("unicode_escape").decode() for c in text)


def listing(tree):
    """{path: (mode, blob)} of a tree or commit, all of which Garden can hold."""
    entries = {}
    for entry in git("ls-tree", "-r", "-z", "--full-tree", tree).split(b"\0")[:-1]:
        head, path = entry.split(b"\t", 1)
        mode, _, blob = head.decode().split()
        if mode not in (FILE, EXECUTABLE, SYMLINK):
            raise Refused(f"{show(path)}: Garden cannot hold an entry of mode {mode}")
        check_path(path)
        entries[path] = mode, blob
    return entries


def check_path(path):
    try:
        path.decode()
    except UnicodeDecodeError:
        raise Refused(f"{show(path)}: the name is not UTF-8")
    parts = path.split(b"/")
    if len(path) > 4096 or any(len(part) > 255 or part in (b"", b".", b"..") for part in parts):
        raise Refused(f"{show(path)}: Garden cannot hold this name")


@functools.lru_cache(maxsize=None)
def object_format():
    return line("rev-parse", "--show-object-format")


def blob_id(data):
    return hashlib.new(object_format(), b"blob %d\0" % len(data) + data).hexdigest()


def read(directory):
    """{path: (bytes, executable)} of ordinary files, following no link."""
    files = {}
    root = os.fsencode(directory)
    if not stat.S_ISDIR(os.lstat(root).st_mode):
        raise Refused(f"{directory}: not a directory")

    def fail(error):
        raise error

    for folder, folders, names, fd in os.fwalk(root, onerror=fail):
        prefix = os.path.relpath(folder, root)
        if not folders and not names:
            raise Refused(f"{show(prefix)}: Git cannot hold an empty folder")
        for name in folders + names:
            path = name if prefix == b"." else prefix + b"/" + name
            if name in folders and stat.S_ISDIR(os.lstat(name, dir_fd=fd).st_mode):
                continue
            check_path(path)
            # Without O_NONBLOCK a pipe would wait here for its writer.
            try:
                file = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fd)
            except OSError as error:
                raise Refused(f"{show(path)}: not an ordinary file ({error.strerror})")
            with open(file, "rb") as body:
                mode = os.fstat(file).st_mode
                if not stat.S_ISREG(mode):
                    raise Refused(f"{show(path)}: not an ordinary file")
                files[path] = body.read(), bool(mode & 0o111)
    return files


def write(tree, directory):
    """The files of a tree in a new directory, whole or not at all."""
    directory = Path(directory).absolute()
    if os.path.lexists(directory):
        raise Refused(f"{directory}: already exists")
    entries = listing(tree)
    # A name that propose would refuse is refused here, before Garden has it.
    tree_of(entries, {}, {blob for _, blob in entries.values()})
    blobs = git("cat-file", "--batch", data="".join(blob + "\n" for _, blob in entries.values()).encode())
    partial = Path(tempfile.mkdtemp(prefix=f".{directory.name}.partial-", dir=directory.parent))
    try:
        at = 0
        for path in entries:
            end = blobs.index(b"\n", at)
            size = int(blobs[at:end].split()[2])
            target = os.path.join(os.fsencode(partial), path)
            try:
                os.makedirs(os.path.dirname(target), exist_ok=True)
                with open(target, "xb") as file:
                    file.write(blobs[end + 1 : end + 1 + size])
            except (FileExistsError, NotADirectoryError):
                raise Refused(f"{show(path)}: this disk cannot tell it from another path")
            at = end + size + 2
        # Two folders whose names differ only in case become one here.
        same(entries, read(partial), "the directory just written")
        partial.chmod(0o755)
        partial.rename(directory)
    except BaseException:
        shutil.rmtree(partial)
        raise
    return entries


def same(entries, files, what):
    wrong = [path for path in entries.keys() | files.keys()
             if path not in entries or path not in files or blob_id(files[path][0]) != entries[path][1]]
    if wrong:
        named = ", ".join(show(path) for path in sorted(wrong)[:5])
        raise Refused(f"{what} is not the base commit: {len(wrong)} paths differ, among them {named}")


def modes(old, files, stated):
    """{path: mode}. Refuse when a mode would be lost without anybody saying so."""
    unknown = stated.keys() - {show(path) for path in files}
    if unknown:
        raise Refused(f"--mode names {min(unknown)}, which the revision does not have")
    # A move is a removal and an addition here. Its mode is not to be guessed.
    gone = [path for path in old.keys() - files.keys() if old[path][0] != FILE]
    result = {}
    for path, (data, executable) in files.items():
        mode = stated.get(show(path)) or old.get(path, (None,))[0]
        if not mode and gone:
            raise Refused(f"{show(path)} is new and {show(min(gone))}, of mode {old[min(gone)][0]}, is gone: "
                          "state the new path's --mode")
        if not mode and data.startswith(b"#!"):
            raise Refused(f"{show(path)} is new and starts with #!: state its --mode")
        result[path] = mode = mode or FILE
        if executable and mode != EXECUTABLE:
            raise Refused(f"{show(path)} is executable on disk and {mode} in Git: state its --mode")
    return result


def check_link(path, target, entries):
    """After its leading .. a new target spells a path of the tree. A tree has
    nothing below a symlink and no name . or .. or empty, so it stays inside."""
    folder, parts = path.split(b"/")[:-1], target.split(b"/")
    while folder and parts[0] == b".." and len(parts) > 1:
        folder.pop()
        parts.pop(0)
    end = b"/".join(folder + parts)
    if entries.get(end, (None,))[0] == SYMLINK or not any((other + b"/").startswith(end + b"/") for other in entries):
        raise Refused(f"{show(path)}: the symlink target {show(target)} is not the plain path of a file or folder")


def tree_of(entries, files, known):
    """Write the new blobs and their tree. Until a branch names them they are garbage."""
    for path, (_, blob) in entries.items():
        if blob not in known:
            if line("hash-object", "-w", "--no-filters", "--stdin", data=files[path][0]) != blob:
                raise Refused(f"{show(path)}: Git stored other bytes")
    with tempfile.TemporaryDirectory(prefix="garden-git-") as scratch:
        index = Path(scratch) / "index"
        rows = [f"{mode} {blob}\t".encode() + path + b"\0" for path, (mode, blob) in entries.items()]
        git("update-index", "-z", "--index-info", data=b"".join(rows), index=index)
        tree = line("write-tree", index=index)
    # Git leaves out a name such as .git with a warning and status 0.
    made = listing(tree)
    if made != entries:
        lost = sorted(path for path in made.keys() | entries.keys() if made.get(path) != entries.get(path))
        raise Refused(f"{show(lost[0])}: Git does not take this path")
    return tree


def seed(args):
    commit = commit_id(args.commit)
    entries = write(commit, args.directory)
    print(f"base {commit}\ntree {line('rev-parse', commit + '^{tree}')}\nfiles {len(entries)}")


def propose(args):
    base = commit_id(args.base)
    branch = "refs/heads/" + args.branch
    git("check-ref-format", branch)
    if not re.fullmatch(r"[1-9A-HJ-NP-Za-km-z]{32,44}", args.revision):
        raise Refused("--revision takes the base58 digest of the reviewed Garden revision, as its link has it")
    old = listing(base)
    same(old, read(args.before), args.before)

    stated = {path: mode for mode, _, path in (word.partition(":") for word in args.mode)}
    if not set(stated.values()) <= {FILE, EXECUTABLE, SYMLINK}:
        raise Refused(f"--mode takes {FILE}, {EXECUTABLE} or {SYMLINK}, a colon and a path")
    files = read(args.after)
    new = {path: (mode, blob_id(files[path][0])) for path, mode in modes(old, files, stated).items()}
    for path, entry in new.items():
        if entry[0] == SYMLINK and entry != old.get(path):
            check_link(path, files[path][0], new)

    tree = tree_of(new, files, {blob for _, blob in old.values()})
    print(f"base {base}\ntree {tree}")
    if new == old:
        print("no change")
        return
    for path in sorted(old.keys() | new.keys()):
        if old.get(path) != new.get(path):
            letter = "A" if path not in old else "D" if path not in new else "M"
            mode = (new.get(path) or old[path])[0]
            note = f" was {old[path][0]}" if letter == "M" and mode != old[path][0] else ""
            target = f" -> {show(files[path][0])}" if letter != "D" and mode == SYMLINK else ""
            print(f"{letter} {mode} {show(path)}{target}{note}")

    # A message used before names the revision it was for.
    message = re.sub(rb"(?im)^garden-revision[ \t]*:.*\n?", b"", Path(args.message).read_bytes()).strip() + b"\n"
    if message == b"\n":
        raise Refused(f"{args.message}: no message")
    message = git("interpret-trailers", "--no-divider", "--where", "end", "--if-exists", "add",
                  "--if-missing", "add", "--trailer", f"Garden-Revision: {args.revision}", data=message)
    # The branch is the only thing published, once, and never moved.
    # The pattern also matches the branches under fix/ when asked for fix.
    refs = dict(row.split() for row in line("for-each-ref", "--format=%(refname) %(objectname)", branch).splitlines())
    existing = refs.get(branch)
    if existing:
        header, _, text = git("cat-file", "commit", existing).partition(b"\n\n")
        lines = header.decode(errors="replace").split("\n")
        if [l for l in lines if l.startswith(("tree ", "parent "))] != [f"tree {tree}", f"parent {base}"] or text != message:
            raise Refused(f"{args.branch} already holds another commit, {existing}")
        commit = existing
    else:
        commit = line("commit-tree", tree, "-p", base, data=message)
        git("update-ref", branch, commit, "0" * len(commit))
    print(f"commit {commit}\nbranch {args.branch}")


def merge(args):
    proposal, onto = commit_id(args.proposal), commit_id(args.onto)
    parents = line("rev-list", "--parents", "-n1", proposal).split()[1:]
    if len(parents) != 1:
        raise Refused(f"{args.proposal} is not a proposal: it has {len(parents)} parents")
    base = parents[0]
    if git("merge-base", "--is-ancestor", base, onto, ok=(0, 1))[0]:
        raise Refused(f"{args.onto} does not contain the proposal's base {base}")
    status, output = git("merge-tree", "--write-tree", "-z", "--name-only", "--no-messages",
                         f"--merge-base={base}", onto, proposal, ok=(0, 1))
    tree, *conflicts = [part for part in output.split(b"\0") if part]
    if status:
        raise Refused("both sides changed " + ", ".join(show(path) for path in conflicts) +
                      ". The proposal is unchanged. Merge the two in Garden on a new branch")
    tree = tree.decode()
    print(f"base {onto}\ntree {tree}")
    if tree == line("rev-parse", onto + "^{tree}"):
        print("upstream has this change")
    elif tree == line("rev-parse", proposal + "^{tree}"):
        print("the reviewed tree stands")
    else:
        merged, upstream = write(tree, args.directory), listing(onto)
        print("review and run this candidate, then propose it on the new base")
        for path in sorted(merged):
            if merged[path][0] != upstream.get(path, (None,))[0]:
                print("--mode " + shlex.quote(f"{merged[path][0]}:{show(path)}"))


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(required=True, metavar="COMMAND")
    p = commands.add_parser("seed", help="write a commit's files")
    p.add_argument("commit")
    p.add_argument("directory")
    p.set_defaults(run=seed)
    p = commands.add_parser("propose", help="commit a reviewed revision on its base")
    p.add_argument("--base", required=True, help="the commit the project was seeded from")
    p.add_argument("--revision", required=True, help="the base58 digest of the reviewed Garden revision")
    p.add_argument("--message", required=True, help="a file with the commit message")
    p.add_argument("--branch", required=True, help="a new local branch")
    p.add_argument("--mode", action="append", default=[], metavar="MODE:PATH")
    p.add_argument("before", help="the base revision, exported")
    p.add_argument("after", help="the reviewed revision, exported")
    p.set_defaults(run=propose)
    p = commands.add_parser("merge", help="write a proposal merged with a newer upstream")
    p.add_argument("proposal")
    p.add_argument("onto")
    p.add_argument("directory")
    p.set_defaults(run=merge)
    args = parser.parse_args()
    sys.stdout.reconfigure(errors="backslashreplace")
    try:
        args.run(args)
    except (Refused, OSError) as error:
        sys.exit(f"garden-git: {error}")


if __name__ == "__main__":
    main()
