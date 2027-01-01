#!/usr/bin/env python3
"""The way from an access point to the service on another machine (docs/hosting.md).

sudo python3 tests/firecracker/link.py --ap DIR [--kvm] [CASE...]

Linux with systemd, sshd and iptables, as root, on a machine to throw away.
It installs both ends here, and they reach each other through the loopback:
host/firecracker/provider.sh, and the units of the garden-ap checkout DIR. That
has garden-ap and ap-client for this machine in _build/linux, and a certificate
for localhost in _build/tls.crt and tls.key. The AP runs by its deployed unit,
with the words changed that name the live accounts and the object store.

Each client is ap-client, so it signs in, and the AP names its account.
"""
import argparse
import contextlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time

from service import (ACQUIRE, ALICE, BOB, COMPLETED, ENDED, INSPECT, LAUNCH, LAUNCHED, LIST, OK, OUTCOME, PROGRAMS,
                     READY, RELEASE, RELEASED, AGENT, CONNECT, E_NONE, Client, check as claim, hosting, printed, request, start)
from test import ROOT

ACCOUNTS = {ALICE: "alice", BOB: "bob"}
ETC, LINKS = Path("/etc/garden-ap"), Path("/etc/garden-ap/links/host")
SOCKET = "/run/garden-ap-services/host/socket"
KEEPALIVE = 25  # seconds: three unanswered questions, 5 s apart, end a link after 20


def check(what, good, evidence=None):
    claim(what, good, evidence)


def run(*words, **more):
    return subprocess.run([str(w) for w in words], check=True, capture_output=True, text=True, **more).stdout


OPEN = []


class Stream:
    """ap-client's input and output, as Client wants a socket."""

    def __init__(self, name):
        self.p = subprocess.Popen(["/usr/local/bin/ap-client", "-addr", "localhost:4433", "-ca", ETC / "tls.crt", "-email",
                                   name + "@example.invalid", "-seed-file", ETC / (name + ".seed"), "-service", "playbit.host/1"],
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, bufsize=0)
        OPEN.append(self)

    def sendall(self, data):
        with contextlib.suppress(BrokenPipeError):
            while data:
                data = data[self.p.stdin.write(data):]

    def recv(self, size):
        return self.p.stdout.read(size)

    def close(self):
        self.p.kill()
        self.p.wait()


class Signed(Client):
    def __init__(self, account=ALICE):
        self.s = Stream(ACCOUNTS[account])


def install(args):
    for unit in "garden-ap", "garden-ap-link@host", "garden-host-sshd", "garden-host":
        subprocess.run(["systemctl", "stop", unit], capture_output=True)
    shutil.rmtree("/opt/garden-host", ignore_errors=True)
    shutil.copytree(args.bundle, "/opt/garden-host")
    worker = {"initramfs": "service.cpio", "line": "gateway=0 first=1 -- /gateway /start", "port": "agent"}
    limits = {"workers": 1, "daily": 50, "seconds": 300}
    config = {"ap": "garden-ap", "vcpus": 2, "memory": 1 << 30, "retain": 3600,
              "sizes": {"small": {"vcpus": 1, "memory": 256 << 20}}, "systems": {"worker": worker},
              "accounts": {ALICE.hex(): limits, BOB.hex(): limits},
              "run": ["--firecracker", args.firecracker] + (["--kvm"] if args.kvm else [])}
    Path("/root/host.json").write_text(json.dumps(config))
    LINKS.mkdir(parents=True, exist_ok=True)
    if not (LINKS / "key").exists():
        run("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "garden-ap", "-f", LINKS / "key")
    said = run("sh", "/opt/garden-host/provider.sh", "/root/host.json", LINKS / "key.pub", "127.0.0.1")
    (LINKS / "known_hosts").write_text("[127.0.0.1]:443 " + said.splitlines()[-1] + "\n")
    (LINKS / "config").write_text("PROVIDER=garden-ap@127.0.0.1\nPORT=443\nSOCKET=/run/garden-host/ap.sock\n")

    for name in "garden-ap", "ap-client":
        run("install", args.ap / "_build/linux" / name, "/usr/local/bin/")
    for path in args.ap / "_build/tls.crt", args.ap / "_build/tls.key", *args.ap.glob("testdata/*.seed"), args.ap / "testdata/relay.json":
        shutil.copy(path, ETC)
    (ETC / "config").write_text("NAME=localhost\n")
    (ETC / "services").write_text(f"SERVICES=-service playbit.host/1={SOCKET}\n")
    units = Path("/etc/systemd/system")
    shutil.copy(args.ap / "deploy/garden-ap-link@.service", units)
    run("install", "-D", "-m", "0644", args.ap / "deploy/garden-ap-link.conf", "/etc/sysusers.d/garden-ap-link.conf")
    run("systemd-sysusers")
    unit = (args.ap / "deploy/garden-ap.service").read_text()
    for old, new in (("/opt/garden-ap/current ", "/usr/local/bin/garden-ap "), ("ADMISSION=-playbit", "ADMISSION=-fixtures=/etc/garden-ap/relay.json"),
                     (" -s3-region ${S3_REGION} -s3-bucket ${S3_BUCKET}", ""), ("Type=notify", "Type=simple")):
        check(f"the AP's unit has {old.strip()}", unit.count(old) == 1)
        unit = unit.replace(old, new)
    (units / "garden-ap.service").write_text(unit)
    (units / "garden-ap.service.d").mkdir(exist_ok=True)
    shutil.copy(args.ap / "deploy/services.conf", units / "garden-ap.service.d")
    run("systemctl", "daemon-reload")
    run("systemctl", "restart", "garden-ap-link@host", "garden-ap")
    reachable()
    for account in ALICE, BOB:  # what a run that failed has left
        for row in Signed(account).ask(LIST)[1]:
            if row.state != ENDED:
                Signed(account).release(row)


def reachable(seconds=30):
    """Until the whole way is there again, and how long that took."""
    began = time.monotonic()
    while time.monotonic() - began < seconds:
        c = Signed()
        with contextlib.suppress(EOFError):
            if c.ask(LIST)[0] == OK:
                c.close()
                return time.monotonic() - began
        c.close()
        time.sleep(.3)
    sys.exit("FAIL the service is not reachable through the AP")


def streams():
    """How many the service has open: each is an account it takes for admitted."""
    return sum("/run/garden-host/ap.sock" in line and "ESTAB" in line for line in run("ss", "-xH").splitlines())


def until(what, seconds):
    began = time.monotonic()
    while not what():
        if time.monotonic() - began > seconds:
            return None
        time.sleep(.05)
    return time.monotonic() - began


@contextlib.contextmanager
def cut():
    """Packets of the link go nowhere, and neither end hears of it."""
    rule = ["-i", "lo", "-p", "tcp", "-j", "DROP", "-m", "multiport", "--ports", "443"]
    run("iptables", "-I", "INPUT", *rule)
    try:
        yield
    finally:
        run("iptables", "-D", "INPUT", *rule)


def launches(a):
    """As whoever runs the parent reads it."""
    lines = run(sys.executable, "/opt/garden-host/ledger.py", "/var/lib/garden-host").splitlines()
    return next(row["launches"] for row in map(json.loads, lines) if row["allocation"] == a.id.hex())


def worker(program="tests.hello.main"):
    """A ready worker of alice's that has the program."""
    c, asked = Signed(), request()
    result, a = c.acquire(asked)
    check("a worker is ready", result == OK and a.state == READY, (result, a))
    agent, code = Signed(), (PROGRAMS / f"{program}.bin").read_bytes()
    check("its agent stream opens", agent.ask(CONNECT, a.id, a.boot, AGENT, 0) == (OK, []), a)
    agent.push(code)
    agent.close()
    return c, a, asked, start(code)


def hello(a, launch):
    return launch.state == COMPLETED and launch.code == 0 and "hello from cell" in printed(launch)


def given_back(a):
    result, got = Signed().ask(RELEASE, a.id)
    check("released, with what it used", result == OK and got[-1].state == ENDED and got[-1].reason == RELEASED and got[-1].vcpu_ms > 0
          and got[-1].byte_s > 0, got)
    return got[-1]


def accounts():
    """Another account learns nothing of a worker, with every ID in its hands."""
    c, a, asked, program = worker()
    one = request()
    check("Hello runs", hello(a, c.launch(a, one, program)))
    other = Signed(BOB)
    result, rows = other.ask(LIST)
    check("its list has none of the first one's", result == OK and not any(row.id == a.id or row.request == asked for row in rows))
    for kind, fields in ((INSPECT, (a.id,)), (RELEASE, (a.id,)), (OUTCOME, (a.id, one)), (LAUNCH, (a.id, a.boot, request(), program)),
                         (CONNECT, (a.id, a.boot, AGENT, 0))):
        check(f"request {kind} names no worker of its", Signed(BOB).ask(kind, *fields) == (E_NONE, []))
    result, mine = other.acquire(asked)
    check("the same request ID is another worker for it", result == OK and mine.id != a.id, mine)
    other.release(mine)
    check("the first one is as it was", Signed().inspect(a).state == READY and launches(a) == 1)
    given_back(a)


def lost():
    """The link is cut before the answer to a launch. It ran once, and the client finds that out."""
    c, a, asked, program = worker()
    one = request()
    check("the service has streams", streams() > 0)
    with cut():
        # Cut first, so neither the request nor an answer gets through.
        c.send(LAUNCH, a.id, a.boot, one, program)
        ended = until(lambda: c.s.p.poll() is not None, KEEPALIVE)
        check("the client's stream ends", ended is not None)
        print(f"      after {ended:.1f} s")
        check("meanwhile the AP says that the service is away", Signed().s.p.wait(10) != 0)
    print(f"      the way is back after {reachable():.1f} s")
    check("nothing was launched", Signed().ask(OUTCOME, a.id, one) == (E_NONE, []) and launches(a) == 0)

    c = Signed()
    c.send(LAUNCH, a.id, a.boot, one, program)
    check("the service took the launch", until(lambda: launches(a) == 1, 10) is not None)
    run("systemctl", "kill", "--kill-whom=main", "-s", "KILL", "garden-ap-link@host")
    c.close()
    print(f"      the way is back after {reachable():.1f} s")
    found = Signed().outcome(a, one)
    check("its outcome is there", hello(a, found), found)
    again = Signed().launch(a, one, program)
    check("the same launch again is the same one", again.accepted == found.accepted and launches(a) == 1, again)
    given_back(a)


def admission():
    """The AP goes, and with it each sign-in, while the parent cannot hear of it."""
    began = streams()
    c = Signed()
    check("a client is connected", c.ask(LIST)[0] == OK and streams() > began)
    with cut():
        run("systemctl", "kill", "--kill-whom=main", "-s", "KILL", "garden-ap")
        gone = until(lambda: streams() == 0, KEEPALIVE)
        check("the service loses the account by itself", gone is not None)
        print(f"      after {gone:.1f} s")
    run("systemctl", "restart", "garden-ap")
    print(f"      the way is back after {reachable():.1f} s")
    c = Signed()
    c.ask(LIST)
    before = streams()
    c.s.p.stdin.close()  # it leaves. Killed, it would tell the AP nothing.
    gone = until(lambda: streams() < before, 5)
    check("with the link up it hears of it at once", gone is not None and gone < 1, gone)


def ahead():
    """A client fills every buffer on the way behind its requests, and its account goes.
    Its second request waits for the first one meanwhile."""
    c, a, asked, program = worker()
    late, second = Signed(), request()
    late.s.sendall(hosting.record(RELEASE, hosting.REQUESTS[RELEASE].pack(a.id)) + hosting.record(
        ACQUIRE, hosting.REQUESTS[ACQUIRE].pack(second, b"small", b"worker", 60, 0)) + bytes(35 << 19))
    late.s.p.stdin.close()
    given_back(a)  # by the first, or by this if the service took neither
    time.sleep(3)
    rows = Signed().ask(LIST)[1]
    check("the second makes no worker", not any(row.request == second for row in rows), rows[:2])


def restarts():
    """Each part starts again under a worker, which goes on."""
    c, a, asked, program = worker()
    for unit in "garden-host", "garden-host-sshd", "garden-ap-link@host", "garden-ap":
        run("systemctl", "restart", unit)
        took = reachable()
        result, same = Signed().acquire(asked)
        check(f"{unit} is back, and the same request has its worker", result == OK and same.id == a.id and same.state == READY
              and same.boot == a.boot, same)
        print(f"      after {took:.1f} s")
    check("Hello runs", hello(a, Signed().launch(a, request(), program)))
    given_back(a)


def refused():
    """What else the AP's key could be used for on the parent."""
    ssh = ["ssh", "-F", "none", "-i", LINKS / "key", "-p", "443", "-o", "BatchMode=yes", "-o", "LogLevel=ERROR", "-o",
           f"UserKnownHostsFile={LINKS / 'known_hosts'}", "-o", "ExitOnForwardFailure=yes"]
    for what, words in (("a command", ["garden-ap@127.0.0.1", "id"]), ("sftp", ["-s", "garden-ap@127.0.0.1", "sftp"]),
                        ("a port", ["-W", "127.0.0.1:22", "garden-ap@127.0.0.1"]),
                        ("a port back", ["-N", "-R", "2299:127.0.0.1:22", "garden-ap@127.0.0.1"]),
                        ("a socket back", ["-N", "-R", "/tmp/x:/tmp/y", "garden-ap@127.0.0.1"]),
                        ("root", ["root@127.0.0.1", "id"])):
        end = subprocess.run([*map(str, ssh), *words], stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=10)
        check(f"it does not get {what}", end.returncode != 0 and not end.stdout, end)
    Path("/tmp/other").unlink(missing_ok=True)
    way = subprocess.Popen([*map(str, ssh), "-N", "-L", "/tmp/other:/run/dbus/system_bus_socket", "garden-ap@127.0.0.1"])
    try:
        check("the way to another socket is asked for", until(Path("/tmp/other").exists, 5) is not None)
        say = "import socket; s = socket.socket(socket.AF_UNIX); s.connect('/tmp/other'); s.sendall(b'\\0AUTH\\r\\n'); print(s.recv(9))"
        end = subprocess.run([sys.executable, "-c", say], capture_output=True, text=True, timeout=10)
        check("it does not get another socket", "REJ" not in end.stdout, end)
    finally:
        way.kill()
        way.wait()
    for who, path in ("nobody", "/run/garden-host/ap.sock"), ("nobody", SOCKET), ("garden-ap-link", "/run/garden-host/ap.sock"):
        try_it = f"import socket; socket.socket(socket.AF_UNIX).connect('{path}')"
        end = subprocess.run(["runuser", "-u", who, "--", sys.executable, "-c", try_it], capture_output=True, text=True)
        check(f"{who} cannot connect to {path}", "PermissionError" in end.stderr, end)


def leave():
    """An account has 8 streams at most."""
    while OPEN:
        OPEN.pop().close()


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--ap", type=Path, required=True)
    parser.add_argument("--kvm", action="store_true")
    parser.add_argument("--firecracker", default="/opt/bin/firecracker")
    parser.add_argument("--bundle", type=Path, default=ROOT / "_build/firecracker/bundle")
    parser.add_argument("case", nargs="*")
    args = parser.parse_args()
    if os.getuid() or sys.platform != "linux":
        sys.exit("run it as root on Linux")
    cases = {f.__name__: f for f in (refused, accounts, lost, admission, ahead, restarts)}
    try:
        install(args)
        for name in args.case or cases:
            print(name, flush=True)
            cases[name]()
            leave()
    finally:
        leave()


if __name__ == "__main__":
    main()
