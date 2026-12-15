#!/usr/bin/env python3
"""Fetch, interrupt, resume and run Pong offline in two Garden VMs."""
import argparse
import contextlib
import fcntl
import hashlib
import hmac
import importlib.util
import os
from pathlib import Path
import re
import secrets
import subprocess
import tempfile
import time

spec = importlib.util.spec_from_file_location("pong", Path(__file__).with_name("test-pong.py"))
pong = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pong)
BUILD = pong.BUILD


def instance_topic(private, actor):
    account = bytes.fromhex((private / (actor + ".id")).read_text())
    seed = bytes.fromhex((private / (actor + ".seed")).read_text())
    key = hmac.digest(seed, b"garden.instances.v1\0" + account, "sha256")
    return hashlib.sha256(b"garden.link.topic.v1\0" + key).digest()


def count_log(instance, text):
    path = BUILD / (instance + ".console")
    return path.read_bytes().count(text) if path.exists() else 0


def wait_log(instance, text, seconds=15, count=1):
    """Wait until the console has the line count times: a boot's log keeps earlier ones."""
    path = BUILD / (instance + ".console")
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        if count_log(instance, text) >= count:
            return
        time.sleep(.03)
    raise RuntimeError(f"{instance} did not report {text!r} {count} times, see {path}")


def start_relay(private, host, port, cut_size=0, blob_dir=None):
    env = {**os.environ, "GARDEN_TEST_PROFILES": str(private),
           "GARDEN_TEST_LISTEN": f"{host}:{port}", "GARDEN_TEST_CUT_BYTES": str(cut_size)}
    if blob_dir:
        env["GARDEN_TEST_BLOBS"] = str(blob_dir)
    fixture = os.environ.get("GARDEN_AP_FIXTURE")
    if not fixture:
        raise SystemExit("Set GARDEN_AP_FIXTURE to the AP test peer (see ap/guest.md).")
    proc = subprocess.Popen([fixture, "-test.run=^TestGardenProfiles$"],
                            env=env, stdout=subprocess.PIPE, text=True)
    line = proc.stdout.readline().strip()
    if not line.startswith(host + ":"):
        proc.terminate()
        proc.wait(timeout=5)
        raise RuntimeError(f"test relay failed: {line}")
    return proc, line.rsplit(":", 1)[1]


def check_capture(path, discovery=()):
    frames = [bytes.fromhex(line) for line in path.read_text().splitlines()]
    if not any(f[0] == 32 and f[1:33] not in discovery and any(f[33:49]) for f in frames):
        raise RuntimeError("no directed send captured")
    for f in frames:
        if any(bytes.fromhex(root) in f for root in pong.ROOTS) or b"app.pong" in f:
            raise RuntimeError("relay captured source plaintext")
        if f[0] == 32 and f[1:33] in discovery:
            assert len(f) == 73 + 16
            continue
        if f[0] == 32 and len(f) != 75 and not any(f[33:49]):
            raise RuntimeError("source record was broadcast")
    print("Verified directed source records and opaque capture", flush=True)


def check_routes(path, *wanted):
    rows = [line.split() for line in path.read_text().splitlines()]
    if any(len(row) != 6 or row[4] != "0x11ec" for row in rows):
        raise RuntimeError("Go AP did not report X25519MLKEM768 on every authenticated Join")
    routes = {" ".join(row[:2]) for row in rows}
    expected = {f"{actor} {route}" for actor in ("alice", "bob") for route in wanted}
    if not expected.issubset(routes):
        raise RuntimeError(f"expected authenticated Join for {sorted(expected)}, saw {sorted(routes)}")
    print("Verified authenticated connection routes:", ", ".join(sorted(expected)), flush=True)


def guest_mac(role):
    raw = bytearray(hashlib.sha256(f"Garden AP test {role} {pong.REPO}".encode()).digest()[:6])
    raw[0] = (raw[0] & 0xfc) | 2
    return os.environ.get("GARDEN_AP_" + role.upper() + "_MAC", raw.hex(":"))


@contextlib.contextmanager
def guest_nics(*guests):
    # GardenVM can outlive its launcher. Check the previous guests' PIDs
    # before reusing their addresses after an interrupted test or failed HALT.
    with (BUILD / "ap-vm-test.lock").open("a+") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        lock.seek(0)
        for name in lock.read().splitlines():
            pid_file = BUILD / (name + ".pid")
            pending = BUILD / (name + ".nic-boot")
            try:
                pid = int(pid_file.read_text())
            except FileNotFoundError:
                if pending.exists():
                    raise RuntimeError(f"unconfirmed fixture boot for {name} ({pending})")
                continue
            if pid <= 0:
                raise ValueError(f"invalid PID for {name}")
            # GardenVM publishes the PID before it configures the VM. Its
            # unique pid= argument distinguishes the guest from a recycled PID.
            pending.unlink(missing_ok=True)
            process = subprocess.run(["/bin/ps", "-ww", "-p", str(pid), "-o", "command="],
                                     capture_output=True, text=True, check=False)
            if process.returncode and not (process.returncode == 1 and not process.stderr):
                raise RuntimeError(f"could not check {name}: {process.stderr.strip()}")
            # Foundation and Python can spell the same path /tmp or /private/tmp.
            arg = re.search(rf" pid=(/.*?/{re.escape(name)}\.pid)(?= |$)", process.stdout)
            with contextlib.suppress(FileNotFoundError, NotADirectoryError):
                if arg and pid_file.samefile(arg[1]):
                    raise RuntimeError(f"test NIC still in use by {name} (pid {pid})")
        for name in guests:
            if (BUILD / (name + ".pid")).exists() or (BUILD / (name + ".nic-boot")).exists():
                raise RuntimeError(f"fixture instance name already in use: {name}")
        lock.seek(0)
        lock.truncate()
        lock.write("".join(name + "\n" for name in guests))
        lock.flush()
        yield
        lock.seek(0)
        lock.truncate()


def boot_guest(live, name, *args):
    # The CLI hands launch to macOS before GardenVM publishes its PID.
    # Record that interval even if the harness is interrupted inside boot.
    pending = BUILD / (name + ".nic-boot")
    pending.touch(exist_ok=False)
    live.append(name)
    try:
        result = pong.garden("boot", name, *args, check=False)
    except (FileNotFoundError, PermissionError):
        # The CLI itself could not be started.
        live.remove(name)
        pending.unlink()
        raise
    # Exit 2 certifies that the CLI never spawned open (docs/m6.md).
    if result.returncode == 2:
        live.remove(name)
    if result.returncode in (0, 2):
        pending.unlink()
    if result.returncode:
        raise RuntimeError(f"boot {name}: {result.stdout}{result.stderr}")


def halt_guests(names):
    errors = []
    for name in names:
        try:
            pong.garden("halt", name)
            (BUILD / (name + ".nic-boot")).unlink(missing_ok=True)
        except (OSError, RuntimeError, subprocess.SubprocessError) as error:
            errors.append(f"{name}: {error}")
    if errors:
        raise RuntimeError("fixture guests failed to halt: " + ", ".join(errors))


def run():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True, help="Mac IPv4 address reachable through VZ NAT")
    parser.add_argument("--dual", action="store_true", help="use recovered dual account credentials")
    parser.add_argument("--pq-server", action="store_true",
                        help="authenticate the Go AP with a pinned ML-DSA-65 key")
    args = parser.parse_args()
    os.umask(0o077)
    tag = secrets.token_hex(4)
    author, recipient = "apa" + tag, "apb" + tag
    with guest_nics(author, recipient):
        run_pair(args.host, author, recipient, args.dual, args.pq_server)


def run_pair(host, author, recipient, dual, pq_server):
    live = []
    relay = None
    private = Path(tempfile.mkdtemp(prefix="garden-ap-vms-"))
    print("Test identities and device secrets at", private, flush=True)

    anchor = private / ("tls.pub" if pq_server else "tls.crt")

    def boot(instance, network=True):
        cells = ["offscreen=1", "service=0", "gateway=0", "source=1"]
        binaries = ["_build/apps/gateway.g.bin", "_build/apps/source.bin"]
        if network:
            role = "author" if instance == author else "recipient"
            cells += ["quic=2", "gardenap=3", "apsetup=1", "vault=4", "mac=" + guest_mac(role)]
            binaries += ["_build/apps/quicprovider.g.bin", "_build/apps/gardenap.g.bin", "_build/apps/vault.g.bin"]
        boot_guest(live, instance, *cells, *binaries)
        if network:
            wait_log(instance, b"quicprovider.g.bin")

    def disconnect():
        ended = private / "disconnected"
        ended.unlink(missing_ok=True)
        (private / "disconnect").touch()
        deadline = time.monotonic() + 10
        while not ended.exists():
            if time.monotonic() >= deadline:
                raise RuntimeError("fixture did not close its live QUIC connections")
            time.sleep(.03)

    def wait_routes(start, route=None):
        deadline = time.monotonic() + 20
        while time.monotonic() < deadline:
            rows = [line.split() for line in (private / "routes").read_text().splitlines()[start:]]
            if {row[0] for row in rows if route is None or row[1] == route} == {"alice", "bob"}:
                return
            time.sleep(.03)
        raise RuntimeError(f"missing {route} memberships in {rows}")

    def halt(instance):
        pong.garden("halt", instance)
        live.remove(instance)

    def profile(instance, actor, enroll, valid=True, email=None, refused=False):
        """Send the device secret to the vault and the relay to the AP cell.

        An enrollment deposits the account key with the vault and signs in
        through the relay. The tool exits 2 when the secret does not open
        the vault."""
        command = ["node", "host/macos/profile.mjs", BUILD / (instance + ".sock"),
                   host, port, "garden.test", anchor, private / (actor + ".unlock")]
        if enroll:
            command += [(private / (actor + ".id")).read_text(), private / (actor + ".seed"), email or actor + "@example.invalid"]
        outcome = b"Garden AP enrollment refused" if refused else b"Garden AP enrolled"
        seen = count_log(instance, outcome)
        status = subprocess.run(command, timeout=25).returncode
        if status != (0 if valid else 2):
            raise RuntimeError(f"profile.mjs exited {status} for {actor} on {instance}")
        if enroll:
            wait_log(instance, outcome, count=seen + 1)
        wait_log(instance, b"Garden AP profile unlocked" if valid else b"Garden AP profile locked")

    try:
        for actor in ("alice", "bob"):
            if dual:
                subprocess.run(["node", pong.REPO / "ap/testdata/account-proof-v1.mjs", private, actor], check=True)
            else:
                for suffix in (".id", ".seed"):
                    (private / (actor + suffix)).write_text(secrets.token_hex(16))
        openssl = os.environ.get("OPENSSL", "openssl")
        key_args = (["-newkey", "ML-DSA-65", "-provparam", "ml-dsa.output_formats=seed-only"]
                    if pq_server else ["-newkey", "ed25519"])
        subprocess.run([openssl, "req", "-x509", *key_args,
                        "-nodes", "-days", "1", "-subj", "/CN=garden.test",
                        "-addext", "subjectAltName=DNS:garden.test",
                        "-keyout", private / "tls.key", "-out", private / "tls.crt"], check=True)
        if pq_server:
            subprocess.run([openssl, "x509", "-in", private / "tls.crt", "-noout", "-pubkey",
                            "-out", anchor], check=True)
        fixture = pong.REPO / "lang/test/source-pack-v2.hex"
        packs = [bytes.fromhex(line[2:]) for line in fixture.read_text().splitlines()
                 if line.startswith("< 0204")]
        relay, port = start_relay(private, host, "0", 73 + len(packs[1]))
        boot(author)
        boot(recipient)
        # The relay knows no such address: the proof is refused and nothing is kept.
        profile(author, "alice", True, email="typo@example.invalid", refused=True)
        halt(author)
        boot(author)
        profile(author, "alice", True)
        # On the open vault, another secret is not taken for the one that opened it.
        other = private / "other.unlock"
        other.write_bytes(secrets.token_bytes(32))
        other.chmod(0o600)
        status = subprocess.run(["node", "host/macos/profile.mjs", BUILD / (author + ".sock"), host, port,
                                 "garden.test", anchor, other], timeout=25).returncode
        if status != 2:
            raise RuntimeError(f"profile.mjs exited {status} for a secret that did not open {author}'s vault")
        profile(recipient, "bob", True)
        pong.author(author)
        old, new = pong.ROOTS
        pong.src(author, "publish", old)
        retired = private / ((private / "bob.id").read_text() + ".retired")
        retired.touch()
        # Drop Bob's existing admission and any resume tokens before the
        # authority starts denying fresh lookups.
        relay.terminate()
        relay.wait(timeout=5)
        relay, port = start_relay(private, host, port, 73 + len(packs[1]))
        pong.src(recipient, "add", old)
        failure = pong.status(recipient, old, "failed", 0, 0, timeout=75)
        if retired.read_text().splitlines() != ["denied"] * 3:
            raise RuntimeError("expected three denied verifier lookups before terminal failure")
        retired.unlink()
        if pong.src(recipient, "status", old) != failure:
            raise RuntimeError("restoring the verifier cleared the failed Add")
        print("three denied admissions", failure, flush=True)
        # Explicitly retry the same root in the same VM against the restored verifier.
        pong.src(recipient, "add", old)
        print("cut", pong.status(recipient, old, "fetching", 4, 462), flush=True)
        if pong.src(recipient, "collect") != "0 cached objects collected":
            raise RuntimeError("collection reclaimed pending objects")
        deadline = time.monotonic() + 12
        while not (private / "cut-disconnected").exists():
            if time.monotonic() >= deadline:
                raise RuntimeError("publisher kept waiting for a withheld send result")
            time.sleep(.025)
        print("Publisher recovered from a withheld send result", flush=True)
        relay.terminate()
        relay.wait(timeout=5)
        relay, port = start_relay(private, host, port)
        print("resumed", pong.status(recipient, old, "installed", 6, 314, timeout=75), flush=True)
        pong.src(recipient, "drop", old)
        if pong.src(recipient, "collect") != "10 cached objects collected":
            raise RuntimeError("unable to set up cold fetch")
        pong.src(recipient, "add", old)
        print("cold", pong.status(recipient, old, "installed", 10, 776), flush=True)
        # A topic change keeps the AP session. Lose the transport explicitly
        # to exercise a resumed handshake and the replay-safe prefix.
        for route in (None, "accept"):
            # The first CONNECT_OPEN after cold SignIn obtains a scoped TLS
            # ticket. The next one can use it for accepted 0-RTT.
            start = len((private / "routes").read_text().splitlines())
            disconnect()
            pong.src(author, "publish", old)
            pong.src(recipient, "publish", old)
            wait_routes(start, route)
        early = (private / "early").read_text().splitlines()
        if not early or set(early) != {"0 0 41 false"}:
            raise RuntimeError(f"expected only the 41-byte Resume on early stream 0, saw {early}")
        print("Verified native 0-RTT Resume on stream 0", flush=True)
        check_routes(private / "routes", "cold", "accept")
        for instance in (author, recipient):
            for mode in (b"full", b"resumed"):
                wait_log(instance, b"quic: garden-ap/3 X25519MLKEM768 (0x11ec) " + mode)
        (private / "reject-early").touch()
        start = len((private / "routes").read_text().splitlines())
        disconnect()
        pong.src(author, "publish", new)
        pong.src(recipient, "add", new)
        print("edit", pong.status(recipient, new, "installed", 3, 355), flush=True)
        wait_routes(start, "decline")
        check_routes(private / "routes", "decline")
        joins = [line.split() for line in (private / "routes").read_text().splitlines()]
        for actor in ("alice", "bob"):
            admissions = [j for j in joins if j[0] == actor]
            if {j[3] for j in admissions} != {"0", "1"}:
                raise RuntimeError(f"{actor} needs a cold lookup and a locally resumed Join")
            if len({j[2] for j in admissions}) != len(admissions):
                raise RuntimeError(f"{actor} reused a peer ID across memberships")
        print("Verified fresh peer IDs and zero authority reads on reconnect", flush=True)
        check_capture(private / "capture")
        (private / "unexpected-left").touch()
        pong.src(author, "publish", old)
        deadline = time.monotonic() + 15
        while not (private / "unexpected-left.closed").exists():
            if time.monotonic() >= deadline:
                raise RuntimeError("guest left the malformed topic stream open")
            time.sleep(.03)
        print("Verified malformed reply ended the topic stream", flush=True)
        relay.terminate()
        relay.wait(timeout=5)
        missing = secrets.token_hex(32)
        pong.src(recipient, "add", missing)
        print("offline admission", pong.status(recipient, missing, "failed", 0, 0, timeout=75),
              flush=True)
        if "installed locally" not in pong.src(recipient, "add", old):
            raise RuntimeError("cached Add required the relay")
        halt(author)
        halt(recipient)
        boot(recipient)
        (private / "wrong.unlock").write_bytes(secrets.token_bytes(32))
        profile(recipient, "wrong", False, valid=False)
        if "installed" not in pong.src(recipient, "status", old):
            raise RuntimeError("locked profile blocked the installed source")
        # More than the cross-cell queue depth. A locked adapter must keep
        # consuming changes and admit a new request after the correct unlock.
        for _ in range(20):
            if "installed locally" not in pong.src(recipient, "add", old):
                raise RuntimeError("cached operation while locked")
        relay, port = start_relay(private, host, port)
        pong.src(recipient, "publish", new)
        profile(recipient, "bob", False)
        wait_log(recipient, b"Garden AP joined")
        halt(recipient)
        boot(recipient, network=False)
        for root, code in ((old, 9), (new, 10)):
            output = pong.garden("run", recipient, "-w", "3", root).stdout
            if not re.search(rf"exited with {code}\b", output):
                raise RuntimeError(output)
            print(output.strip(), flush=True)
    finally:
        print("VM consoles", BUILD / (author + ".console"), BUILD / (recipient + ".console"), flush=True)
        try:
            if relay:
                relay.terminate()
                relay.wait(timeout=5)
        finally:
            halt_guests(reversed(live))


if __name__ == "__main__":
    run()
