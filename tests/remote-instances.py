#!/usr/bin/env python3
"""Manage instances of another machine by name, <host>/<name>.

The client is a copy of the app with a build directory of its own. Its ssh is
a script that runs the request here, against this checkout, or on the Mac that
--host <login>:<checkout> names, over the real ssh. Host studio is a login that
may manage everything, guest a key that sshd would limit to one instance.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
PROGRAMS = {
    "visit.g": "-- remote.visit: how often it has run on this store, as its exit code\n"
               "persist count int\n\nfn main = {\n  count = count + 1\n  commit count\n  exit count\n}\n",
    "slow.g": "-- remote.slow: a program that a client can wait for\nfn main = {\n  std.time.sleep 12sec\n  exit 7\n}\n",
    "long.g": "-- remote.long: a program that outlives its client\nfn main = {\n  std.time.sleep 90sec\n  exit 8\n}\n",
}
SSH = """#!/usr/bin/env python3
import os, sys
at = sys.argv.index("--")
options, host, words = sys.argv[1:at], sys.argv[at + 1], sys.argv[at + 2:]
login, tree, name = {login!r}, {tree!r}, {name!r}
open({log!r}, "a").write(" ".join([host, *words]) + "\\n")
if host == "drops":  # takes one request and is gone
    os.write(1, bytes([200, 0, 0, 0, 4, 0, 0, 0, 0, 0, 0, 0]))
    os.read(0, 1)
    sys.exit(255)
if host == "stranger":
    options, host = options + ["-F", "/dev/null", "-o", "IdentitiesOnly=yes", "-i", {key!r}, "-o", "IdentityAgent=none"], login
elif host in ("studio", "guest"):
    command = " ".join(words)
    if host == "guest":  # what sshd does for command="... garden host only <name>"
        command = "env SSH_ORIGINAL_COMMAND='" + command + "' garden host only " + name
    command = "PATH=" + tree + "/_build:$PATH; export PATH; exec " + command
    if not login:
        os.execv("/bin/sh", ["sh", "-c", command])
    host, words = login, [command]
os.execv("/usr/bin/ssh", ["ssh", *options, "--", host, *words])
"""


class Trial:
    def __init__(self, tmp, login, tree):
        self.tmp, self.login, self.tree = tmp, login, tree
        self.name = "rmt" + uuid.uuid4().hex[:8]
        self.bare = self.name + "bare"
        app = tmp / "laptop/_build/Garden.app/Contents/MacOS"
        app.mkdir(parents=True)
        shutil.copy2(ROOT / "_build/Garden.app/Contents/MacOS/garden", app)
        self.laptop = tmp / "laptop/_build"
        self.garden = app / "garden"
        # An instance of the same name here, which nothing may touch.
        self.decoy = self.laptop / f"{self.name}.store.img"
        self.decoy.write_bytes(b"the laptop's own store")
        subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", tmp / "stranger"], check=True)
        shim = tmp / "bin/ssh"
        shim.parent.mkdir()
        self.log = tmp / "requests"
        shim.write_text(SSH.format(login=login, tree=tree, name=self.name, log=str(self.log), key=str(tmp / "stranger")))
        shim.chmod(0o755)
        self.env = dict(os.environ, PATH=f"{shim.parent}:{os.environ['PATH']}")

    def client(self, *words, ok=True, timeout=60):
        r = subprocess.run([self.garden, *words], env=self.env, capture_output=True, text=True, timeout=timeout)
        assert (r.returncode == 0) == ok, (words, r.returncode, r.stdout, r.stderr)
        return r.stdout if ok else r.stderr

    def start(self, *words):
        return subprocess.Popen([self.garden, *words], env=self.env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)

    def on_host(self, command, ok=True, timeout=120):
        command = f"cd {self.tree} && {command}"
        argv = ["/usr/bin/ssh", "-o", "BatchMode=yes", self.login, command] if self.login else ["/bin/sh", "-c", command]
        r = subprocess.run(argv, capture_output=True, text=True, timeout=timeout)
        assert not ok or r.returncode == 0, (command, r.stdout, r.stderr)
        return r.stdout

    def requests(self):
        return self.log.read_text().splitlines()

    # ---- The scenarios ----

    def prepare(self):
        """A stopped instance on the host that boots a root with Source."""
        there, n = f"studio/{self.name}", self.name
        self.on_host(f"_build/garden boot -n {n} offscreen=1 service=0 network=0 gateway=0 source=1 "
                     "_build/apps/gateway.g.bin _build/apps/source.bin")
        tree = self.tmp / "src"
        shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns(".base"))
        (tree / "remote").mkdir()
        for file, text in PROGRAMS.items():
            (tree / "remote" / file).write_text(text)
        self.client("src", "-n", there, "import", str(tree), timeout=120)
        built = self.on_host(f"_build/garden src -n {n} build remote.long.main main").split()[0]
        self.on_host(f"cp '{built}' _build/{self.bare}.bin")
        staged = self.on_host(f"_build/garden stage -n {n} bedrock=_build/bedrock init=_build/apps/init.bin "
                              "gateway=_build/apps/gateway.g.bin source=_build/apps/source.bin")
        self.root = re.search(r"root ([0-9a-f]{64})", staged)[1]
        self.client("activate", "-n", there, self.root, timeout=90)
        self.client("halt", "-n", there)

    def run_exact(self, program, code, wait="20"):
        out = self.client("run", "-n", f"studio/{self.name}", "-w", wait, program)
        cell = re.search(r"cell (\d+)", out)[1]
        assert f"cell {cell} ({program}@main) exited with {code}\n" in out, out
        return out

    def lifecycle(self):
        there = f"studio/{self.name}"
        assert f"{there}: no pid file" in self.client("instances", "studio")
        assert "is up as pid" in self.client("boot", "-n", there, timeout=170)
        assert re.search(rf"{there}: pid \d+, running; pong", self.client("instances", "studio"))
        assert "is running" in self.client("boot", "-n", there, ok=False)
        self.run_exact("tests.hello.main", 0)
        assert "hello from cell" in self.client("console", "-n", there, "-l", "60")
        self.run_exact("remote.visit.main", 1)
        self.client("halt", "-n", there)
        assert f"{there}: no pid file" in self.client("instances", "studio")
        assert "not running" in self.client("cells", "-n", there, ok=False)
        self.client("boot", "-n", there, timeout=170)
        self.run_exact("remote.visit.main", 2)

    def inspected_while_waiting(self):
        """A second client, over MCP, sees the cell the first waits for."""
        there = f"studio/{self.name}"
        waiter = self.start("run", "-n", there, "-w", "30", "remote.slow.main")
        cell = self.started(waiter)
        calls = [("garden_cells", {"instance": there}), ("garden_boot", {"instance": there, "binaries": ["x"]}),
                 ("garden_instances", {"host": "studio"})]
        lines = [{"jsonrpc": "2.0", "id": i, "method": "tools/call", "params": {"name": n, "arguments": a}}
                 for i, (n, a) in enumerate(calls)]
        r = subprocess.run([self.garden, "mcp"], env=self.env, input="".join(json.dumps(x) + "\n" for x in lines),
                           capture_output=True, text=True, timeout=40)
        answers = [json.loads(x) for x in r.stdout.splitlines()]
        # The list holds live cells, so the first client had no result yet.
        assert f"cell {cell}: remote.slow.main" in json.dumps(answers[0]), answers[0]
        assert "error" in answers[1], answers[1]
        assert there in json.dumps(answers[2]), answers[2]
        out = waiter.communicate(timeout=40)[0]
        assert f"cell {cell} (remote.slow.main@main) exited with 7\n" in out, out

    def started(self, process):
        said = ""
        while line := process.stdout.readline():
            said += line
            if cell := re.search(r"cell (\d+)", line):
                return cell[1]
        raise AssertionError(said)

    def disconnected(self):
        """The client's ssh dies after the start: the program runs on, once."""
        there = f"studio/{self.name}"
        waiter = self.start("run", "-n", there, "-w", "60", "remote.long.main")
        cell = self.started(waiter)
        before = len(self.requests())
        children = subprocess.run(["pgrep", "-P", str(waiter.pid)], capture_output=True, text=True).stdout.split()
        assert children
        since = time.monotonic()
        for pid in children:
            os.kill(int(pid), signal.SIGKILL)
        out = waiter.communicate(timeout=30)[0]
        assert "outcome unknown" in out and time.monotonic() - since < 10, out
        assert len(self.requests()) == before, "the client asked again by itself"
        cells = self.client("cells", "-n", there)
        assert cells.count("remote.long.main") == 1, cells
        self.client("stop", "-n", there, cell)

    def restarted(self):
        """The guest restarts, then the instance is halted, during a wait."""
        there = f"studio/{self.name}"
        for change in (["activate", "-n", there, self.root], ["halt", "-n", there]):
            waiter = self.start("run", "-n", there, "-w", "80", "remote.long.main")
            self.started(waiter)
            self.client(*change, timeout=90)
            out = waiter.communicate(timeout=20)[0]
            assert "outcome unknown" in out and "exited" not in out, out
            if change[0] == "activate":
                assert "remote.long.main" not in self.client("cells", "-n", there)

    def refused(self):
        def no(*words, says):
            said = self.client(*words, ok=False)
            assert says in said, (words, said)

        name, unknown = self.name, self.name + "typo"
        for command in ("boot", "cells", "halt", "console"):
            no(command, "-n", f"studio/{unknown}", says=f"there is no instance {unknown} here")
        assert not self.on_host(f"ls _build | grep {unknown} || true"), "an unknown name left files"
        no("boot", "-n", f"studio/{name}", "gateway=0", "_build/apps/gateway.g.bin", says="not binaries")
        no("cells", "-n", f"nowhere.invalid/{name}", says="no connection to nowhere.invalid")
        for command in ("try", "agent"):
            no(command, "-n", f"studio/{name}", says="this machine")
        no("cells", "-n", f"-oProxyCommand=x/{name}", says="not a host")
        no("cells", "-n", f"studio/a/{name}", says="not a path")
        # The key of one instance, and names it does not have, there or not.
        assert f"guest/{name}: " in self.client("instances", "guest")
        assert self.bare not in self.client("instances", "guest")
        for other in (self.bare, unknown):
            for command in ("boot", "cells", "halt"):
                no(command, "-n", f"guest/{other}", says=f"this key may not manage {other}")
        shell = subprocess.run([self.tmp / "bin/ssh", "--", "guest", "id"], env=self.env, capture_output=True, text=True)
        assert shell.returncode != 0 and "uid" not in shell.stdout and "nothing else" in shell.stderr, shell
        # Words that no garden sent: a tab would divide one on the kernel's command line.
        for words in (f"boot {name} system={self.root}\tframes=3", f"boot {name} system=abc"):
            raw = subprocess.run([self.tmp / "bin/ssh", "--", "guest", "garden", "host", words], env=self.env,
                                 capture_output=True, text=True)
            assert raw.returncode == 2 and ("a word has only" in raw.stderr or "all 64 digits" in raw.stderr), raw
        # A request that was sent and never answered, not even with STARTED.
        no("run", "-n", f"drops/{name}", "-w", "10", "tests.hello.main", says="ended before the DONE for the start; its outcome is unknown")
        call = {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                "params": {"name": "garden_console", "arguments": {"instance": f"studio/{unknown}"}}}
        said = subprocess.run([self.garden, "mcp"], env=self.env, input=json.dumps(call) + "\n", capture_output=True, text=True, timeout=40).stdout
        assert json.loads(said)["result"]["isError"], said
        if self.login:
            no("cells", "-n", f"stranger/{name}", says="Permission denied")

    def no_gateway(self):
        """A system with no gateway is reported and ended by its host."""
        there = f"studio/{self.bare}"
        self.on_host(f"(_build/garden boot -n {self.bare} offscreen=1 service=0 network=0 _build/{self.bare}.bin "
                     f">/dev/null 2>&1 & p=$!; for i in $(seq 100); do [ -S _build/{self.bare}.sock ] && break; sleep 0.2; done; kill $p)")
        said = self.client("cells", "-n", there, ok=False)
        assert "does not answer" in said, said
        assert f"{there}: pid" in (listed := self.client("instances", "studio")) and "the gateway does not answer" in listed, listed
        assert "cut=1" in self.client("halt", "-n", there, ok=False)
        assert "power cut, not halted" in self.client("halt", "-n", there, "cut=1")
        assert f"{there}: no pid file" in self.client("instances", "studio")

    def clean(self):
        for name in (self.name, self.bare):
            self.on_host(f"_build/garden halt -n {name} cut=1; rm -rf _build/{name}.*", ok=False)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--host", help="<login>:<absolute checkout> of a built checkout on another Mac")
    where = parser.parse_args().host
    login, _, tree = where.partition(":") if where else (None, "", shlex.quote(str(ROOT)))
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="grm") as tmp:
        t = Trial(Path(tmp), login, tree)
        try:
            with ThreadPoolExecutor() as pool:
                t.prepare()
                bare = pool.submit(t.no_gateway)
                for step in (t.lifecycle, t.inspected_while_waiting, t.refused, t.disconnected, t.restarted):
                    since = time.monotonic()
                    step()
                    print(f"remote-instances: {step.__name__} {time.monotonic() - since:.1f} s", flush=True)
                bare.result()
            assert t.decoy.read_bytes() == b"the laptop's own store"
            assert sorted(p.name for p in t.laptop.iterdir()) == ["Garden.app", t.decoy.name], list(t.laptop.iterdir())
        finally:
            t.clean()
    print("remote-instances: ok")


if __name__ == "__main__":
    sys.exit(main())
