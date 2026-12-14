#!/usr/bin/env python3
"""Real QUIC and AP, with a UDP cut between Ping's Garden and the relay."""
import argparse
import hashlib
import hmac
import importlib.util
import os
from pathlib import Path
import re
import secrets
import socket
import subprocess
import tempfile
import threading
import time

spec = importlib.util.spec_from_file_location("adapter", Path(__file__).with_name("test-ap.py"))
ap = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ap)


class Wire(threading.Thread):
    def __init__(self, host, port):
        super().__init__(daemon=True)
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.bind((host, 0))
        self.sock.settimeout(.1)
        self.relay = (host, int(port))
        self.cut = set()
        self.drops = [0, 0]
        self.finished = False

    def run(self):
        guest = None
        while not self.finished:
            try:
                packet, source = self.sock.recvfrom(65536)
            except socket.timeout:
                continue
            direction = int(source == self.relay)
            if not direction:
                guest = source
            if direction in self.cut:
                self.drops[direction] += 1
            elif guest:
                self.sock.sendto(packet, guest if direction else self.relay)


def exercise(host, private, cut, a, b, c):
    benchmark = cut in ("benchmark", "sustained")
    count = 8192 if cut == "sustained" else 512 if benchmark else 64
    live = []
    relay, port = ap.start_relay(private, host, "0")
    wire = Wire(host, port)
    wire.start()

    def boot(name, role):
        actor = "bob" if role == 3 else "alice"
        ap.boot_guest(live, name, "offscreen=1", "service=0", "gateway=0",
                      "source=1", "quic=2", "gardenap=3", "apsetup=1", "vault=4",
                      "mac=" + ap.guest_mac(name), "_build/apps/gateway.g.bin",
                      "_build/apps/source.bin", "_build/apps/quicprovider.g.bin",
                      "_build/tests/ap_link.g.bin", "_build/apps/vault.g.bin")
        ap.wait_log(name, b"DHCP: eth0 address and route ready", seconds=60)
        agent = ap.BUILD / (name + ".sock")
        endpoint = str(wire.sock.getsockname()[1]) if role == 1 else port
        subprocess.run(["node", "host/macos/profile.mjs", agent, host, endpoint, "garden.test",
                        private / "tls.crt", private / (name + ".unlock"),
                        (private / (actor + ".id")).read_text(), private / (actor + ".seed"),
                        actor + "@example.invalid"], check=True, timeout=30)
        record = bytes([255, role])
        if benchmark:
            record += bytes([2 if cut == "sustained" else 1])
        subprocess.run(["node", "host/macos/profile.mjs", "--record", agent],
                       input=record, check=True, timeout=15)

    def console(name):
        return (ap.BUILD / (name + ".console")).read_text(errors="replace")

    def progress():
        mark = b"AP link ordered "
        ap.wait_log(a, mark, seconds=15, count=ap.count_log(a, mark) + 2)

    def signal(value):
        subprocess.run(["node", "host/macos/profile.mjs", "--record", ap.BUILD / (a + ".sock")],
                       input=bytes([255, value]), check=True, timeout=15)

    print(cut, a, b, c, flush=True)
    try:
        boot(a, 1)
        boot(b, 2)
        ap.wait_log(a, b"AP link RTT ", seconds=60)
        result = re.search("AP link RTT .*", console(a))[0]
        if f", {count * 4000} bytes in " not in result:
            raise RuntimeError(f"expected {count} checked records, got {result}")
        print(result, flush=True)
        progress()
        if benchmark:
            for name in live:
                assert not re.search(r"\bfault:|assert failed|panic:", console(name))
            return
        wire.cut = {0, 1}
        time.sleep(3)
        wire.cut = set()
        progress()
        assert sum(wire.drops) > 0
        (private / "disconnect").touch()
        progress()
        routes = (private / "routes").read_text().splitlines()
        assert (private / "disconnected").exists() and len(set(row.split()[2] for row in routes)) >= 4
        if cut == "both":
            # No CONNECTION_CLOSE. The old QUIC idle timeout spans the lease.
            relay.terminate()
            relay.wait(timeout=5)
            time.sleep(.5)
            relay, newport = ap.start_relay(private, host, port)
            assert newport == port
            progress()
            assert len((private / "routes").read_text().splitlines()) >= len(routes) + 2
            print("Ordered progress after silent AP restart", flush=True)
        boot(c, 3)
        ap.wait_log(c, b"AP link outsider sent Hello", count=2)
        progress()
        print("Recovered after 3 s and a QUIC redial, Bob's two Hellos excluded", flush=True)
        before = time.time_ns()
        prior = wire.drops.copy()
        wire.cut = {"both": {0, 1}, "out": {0}, "in": {1}}[cut]
        ap.wait_log(b, b"AP link far closed", seconds=40)
        ap.wait_log(a, b"AP link near closed", seconds=45)
        # Both guests use this Mac's clock. Polling one console before
        # the other must not predetermine which close the test sees first.
        far = (int(re.search(r"AP link far closed (\d+)", console(b))[1]) - before) / 1e9
        near = (int(re.search(r"AP link near closed (\d+)", console(a))[1]) - before) / 1e9
        assert 26 <= far < near and near >= 32, (far, near)
        for i in wire.cut:
            assert wire.drops[i] > prior[i]
        wire.cut = set()
        time.sleep(2)
        signal(4)
        ap.wait_log(a, b"AP link still closed")
        # The port would also close if the worker never started.
        account = bytes.fromhex((private / "alice.id").read_text())
        seed = bytes.fromhex((private / "alice.seed").read_text())
        name = hashlib.sha256(b"garden.fixture.idle").digest()
        secret = hmac.digest(seed, b"garden.link.transport.v1\0" + account + name, "sha256")
        room = hashlib.sha256(b"garden.link.topic.v1\0" + secret).hexdigest()
        deadline = time.monotonic() + 25
        while "10" + room not in (private / "capture").read_text().splitlines():
            if time.monotonic() >= deadline:
                raise RuntimeError("idle service did not Join")
            time.sleep(.05)
        signal(5)
        ap.wait_log(a, b"AP link canceled")
        for name in live:
            assert not re.search(r"\bfault:|assert failed|panic:", console(name))
        subprocess.run(["node", Path(__file__).with_name("check-link-capture.mjs"), private],
                       check=True, timeout=15)
        print(f"{cut} closed far at {far:.2f}s and near at {near:.2f}s", flush=True)
    finally:
        wire.finished = True
        wire.join()
        wire.sock.close()
        relay.terminate()
        relay.wait(timeout=10)
        ap.halt_guests(reversed(live))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--benchmark", dest="trial", action="store_const", const="benchmark",
                      help="three 512-record transfers without cuts or restart")
    mode.add_argument("--sustained", dest="trial", action="store_const", const="sustained",
                      help="three 8192-record transfers without cuts or restart")
    args = parser.parse_args()
    os.umask(0o077)
    trials = [args.trial] * 3 if args.trial else ["both", "out", "in"]
    for cut in trials:
        tag = secrets.token_hex(4)
        names = ["apl" + tag + role for role in "abc"]
        with ap.guest_nics(*names):
            with tempfile.TemporaryDirectory(prefix="garden-ap-link-") as folder:
                private = Path(folder)
                for actor, start in (("alice", 16), ("bob", 32)):
                    (private / (actor + ".id")).write_text(bytes(range(start, start + 16)).hex())
                    seed = bytes(range(16)).hex() if actor == "alice" else secrets.token_hex(16)
                    (private / (actor + ".seed")).write_text(seed)
                subprocess.run([os.environ.get("OPENSSL", "openssl"), "req", "-x509", "-newkey",
                                "ed25519", "-nodes", "-days", "1", "-subj", "/CN=garden.test",
                                "-addext", "subjectAltName=DNS:garden.test", "-keyout", private / "tls.key",
                                "-out", private / "tls.crt"], check=True)
                exercise(args.host, private, cut, *names)


if __name__ == "__main__":
    main()
