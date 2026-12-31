#!/usr/bin/env python3
"""Change G in an installed Garden with garden mcp graph alone, offline.

The owner's part installs a copy of the packaged Garden.app outside the
checkout and starts and stops it. Everything else goes through one sandboxed
garden mcp graph, which can read nothing of the checkout and start no shell,
Python, Make or compiler. docs/running.md says what this does not cover yet.
"""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

from desktop.recovery import wait

ROOT = Path(__file__).resolve().parents[1]
TEST = "tests.ui_edit.main"  # its words case covers std.text.wordy
OTHER = "tests.ui_fields.main"  # double-clicks and moves by words in fields
ENDED = "exited with 0", 0
SANDBOX = f"""(version 1)
(allow default)
(deny file-read* file-write* (subpath "{ROOT}"))
(deny process-exec (regex #"/(gmake|make|python3?|clang|cc|gcc|ld|git|sh|bash|zsh)$"))
"""


class Owner:
    """Starts and stops the installed system on its own disk: no share, network or window."""

    def __init__(self, package, home):
        self.profile = home / "p"
        self.profile.mkdir()
        subprocess.run(["/bin/cp", "-cR", package, home / "Garden.app"], check=True)
        self.app = home / "Garden.app/Contents"
        subprocess.run(["/usr/bin/tar", "-xJf", self.app / "Resources/disk.tar.xz", "-C", self.profile], check=True)
        self.env = dict(os.environ, GARDEN_PROFILE=str(self.profile))
        self.vm = None

    def garden(self, *args):
        return subprocess.run([self.app / "MacOS/garden", *args], env=self.env, cwd=self.profile,
                              capture_output=True, text=True, timeout=60)

    def boot(self):
        resources = self.app / "Resources"
        with (self.profile / "garden.console").open("wb") as console:
            self.vm = subprocess.Popen(
                [self.app / "MacOS/GardenVM", resources / "Image", resources / "initramfs.cpio",
                 "console=hvc0 driver_async_probe=virtio-pci", "2048", "4", f"disk={self.profile}/disk.img",
                 f"pid={self.profile}/garden.pid", f"agent={self.profile}/garden.sock", "gpu=1"],
                env=self.env, cwd=self.profile, stdin=subprocess.DEVNULL, stdout=console, stderr=console)
        wait(lambda: self.vm.poll() is not None or self.garden("ping").returncode == 0, "the installed Garden", 60)
        assert self.vm.poll() is None, self.console()[-2000:]
        assert "virtio_net" not in self.console()

    def console(self):
        return (self.profile / "garden.console").read_text(errors="replace")

    def halt(self):
        if self.vm and self.vm.poll() is None:
            self.garden("halt")
            try:
                self.vm.wait(30)
            except subprocess.TimeoutExpired:
                self.vm.kill()
                raise


class Agent:
    """One garden mcp graph. Its client has nothing else."""

    def __init__(self, owner, home):
        rules = home / "deny.sb"
        rules.write_text(SANDBOX)
        denied = subprocess.run(["/usr/bin/sandbox-exec", "-f", rules, "/bin/cat", ROOT / "AGENTS.md"], capture_output=True)
        assert denied.returncode != 0, "the sandbox lets the agent read the checkout"
        self.count = 0
        self.p = subprocess.Popen(["/usr/bin/sandbox-exec", "-f", rules, owner.app / "MacOS/garden", "mcp", "graph"],
                                  env=owner.env, cwd=home, text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE)

    def call(self, tool, **arguments):
        self.count += 1
        print(json.dumps({"jsonrpc": "2.0", "id": self.count, "method": "tools/call",
                          "params": {"name": "garden_" + tool, "arguments": arguments}}), file=self.p.stdin, flush=True)
        for line in self.p.stdout:
            answer = json.loads(line)
            if answer.get("id") == self.count:
                assert "result" in answer, answer
                return answer["result"]
        raise AssertionError("garden mcp graph ended")

    def src(self, operation, *args, status=0, **more):
        r = self.call("src", operation=operation, args=list(args), **more)
        data = r.get("structuredContent", {})
        assert data.get("status") == status, (operation, args, r)
        return data.get("output", "") if status == 0 else data.get("diagnostics", "")

    def refused(self, tool, **arguments):
        r = self.call(tool, **arguments)
        assert r.get("isError") and "kept from the Mac's files" in r["content"][0]["text"], r

    def run(self, program, where):
        """A run's exact end, from a fresh cell."""
        r = self.call("run", program=program, where=where, wait=100)
        data = r.get("structuredContent", {})
        assert "how" in data, r
        print(f"  {program} at {where[:12]}: {r['content'][0]['text'].splitlines()[-1]}", flush=True)
        return data["how"], data["code"]

    def end(self):
        self.p.stdin.close()
        self.p.wait(10)


def exercise(package, home):
    owner = Owner(package, home)
    try:
        owner.boot()
        agent = Agent(owner, home)
        agent.refused("src", operation="export", args=["main", str(home / "out")])
        agent.refused("src", operation="import", args=[str(home / "in")])
        agent.refused("push", binary="x")
        agent.refused("boot")
        base = agent.src("log", "main").split()[0]
        # The definition, without the signatures of what it refers to.
        right = agent.src("show", "main", "std.text.wordy").partition("\n}\n")[0] + "\n}\n"

        # A revision with a bug that TEST catches: an emoji is part of a word.
        head, brace, rest = right.partition("= {\n")
        assert brace, right
        agent.src("merge", "alone", "main")
        agent.src("open", "alone", "work")
        agent.src("put", "work", "std.text", text=head + brace + "  if cp == 0x1F44D then return true\n" + rest)
        broken = agent.src("commit", "work", "Count an emoji as a letter").split()[0]
        failed = agent.run(TEST, broken)
        assert failed[0] == "faulted", failed
        assert "\nwords:" in owner.console(), "the fault is not the failed assert of the words case"

        # A type error is reported and starts nothing.
        agent.src("put", "work", "std.text", text=head + brace + '  if cp == "," then return false\n' + rest)
        assert "E008" in agent.src("check", "work", status=1)
        agent.src("put", "work", "std.text", text=right)
        assert agent.src("diff", "main", "work") == ""
        assert agent.src("diff", "alone", "work") == "~ std.text.wordy"
        for program in (TEST, OTHER):
            assert agent.run(program, "work") == ENDED
        fixed = agent.src("commit", "work", "Do not").split()[0]
        hashes = {at: agent.src("hash", at, TEST) for at in (broken, fixed)}
        assert hashes[broken] != hashes[fixed] == agent.src("hash", "main", TEST)
        agent.end()

        # Both revisions are there after a restart and end as they did.
        owner.halt()
        owner.boot()
        agent = Agent(owner, home)
        assert agent.src("log", "main").split()[0] == base
        assert {at: agent.src("hash", at, TEST) for at in (broken, fixed)} == hashes
        assert agent.run(TEST, broken) == failed
        assert agent.run(TEST, fixed) == agent.run(OTHER, fixed) == ENDED
        agent.end()
        print(f"PASS base {base[:12]}, broken {broken[:12]}, fixed {fixed[:12]}")
    except BaseException:
        if owner.vm:
            print(owner.console()[-3000:])
        raise
    finally:
        owner.halt()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--package", type=Path, default=ROOT / "_build/release/Garden.app",
                        help="the Garden.app that host/macos/package.sh made")
    package = parser.parse_args().package.resolve()
    place = Path(tempfile.mkdtemp(prefix="garden-alone.", dir="/private/tmp"))
    try:
        exercise(package, place)
    finally:
        shutil.rmtree(place)
