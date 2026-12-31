#!/usr/bin/env python3
"""Three disposable guests, a real AP membership table, and the fixture KVR endpoint."""
import argparse
import hashlib
import importlib.util
import os
from pathlib import Path
import re
import secrets
import subprocess
import tempfile
import time

spec = importlib.util.spec_from_file_location("adapter", Path(__file__).with_name("test-ap.py"))
adapter = importlib.util.module_from_spec(spec)
spec.loader.exec_module(adapter)
pong = adapter.pong


def run(host):
    os.umask(0o077)
    tag = secrets.token_hex(3)
    a, b, c = ["aps" + tag + role for role in "abc"]
    live = []
    with tempfile.TemporaryDirectory(prefix="garden-store-ap-") as directory:
        private = Path(directory)
        for actor, start in (("alice", 16), ("bob", 32)):
            (private / (actor + ".id")).write_text(bytes(range(start, start + 16)).hex())
            seed = bytes(range(16)).hex() if actor == "alice" else secrets.token_hex(16)
            (private / (actor + ".seed")).write_text(seed)
        subprocess.run([os.environ.get("OPENSSL", "openssl"), "req", "-x509", "-newkey", "ed25519",
                        "-nodes", "-days", "1", "-subj", "/CN=garden.test",
                        "-addext", "subjectAltName=DNS:garden.test", "-keyout", private / "tls.key",
                        "-out", private / "tls.crt"], check=True)
        blob_dir = private / "objects"
        blob_dir.mkdir()
        os.environ["GARDEN_TEST_SERVICES"] = "1"
        relay, port = adapter.start_relay(private, host, "0", cut_size=73 + 24, blob_dir=blob_dir)

        def upload_signal():
            subprocess.run(["node", "host/macos/profile.mjs", "--record", pong.BUILD / (a + ".sock")],
                           input=bytes([255, 254]), check=True, timeout=15)

        def boot(instance, actor, enroll):
            raw = bytearray(hashlib.sha256(f"Garden store AP {instance[-1]} {pong.REPO}".encode()).digest()[:6])
            raw[0] = (raw[0] & 0xfc) | 2
            mac = raw.hex(":")
            guest = "_build/tests/ap_store_guest.g.bin"
            selection = []
            if instance == c:
                guest = "_build/tests/ap_store_outsider.g.bin"
            else:
                selection.append(subprocess.check_output(
                    ["python3", "tools/selection.py", "3", guest, "--fixture", "_build/tests/apstorekvr.bin"],
                    text=True, cwd=pong.REPO).strip())
            pong.garden("boot", instance, "offscreen=1", "service=0", "gateway=0", "source=1",
                        *selection, "quic=2", "gardenap=3", "apsetup=1", "vault=4", "mac=" + mac,
                        "_build/apps/gateway.g.bin", "_build/apps/source.bin",
                        "_build/apps/quicprovider.g.bin",
                        guest,
                        "_build/apps/vault.g.bin")
            live.append(instance)
            adapter.wait_log(instance, b"DHCP: eth0 address and route ready", seconds=60)
            profile(instance, actor, enroll)

        def profile(instance, actor, enroll):
            args = ["node", "host/macos/profile.mjs", pong.BUILD / (instance + ".sock"),
                    host, port, "garden.test", private / "tls.crt", private / (instance + ".unlock")]
            if enroll:
                args += [(private / (actor + ".id")).read_text(), private / (actor + ".seed"), actor + "@example.invalid"]
            subprocess.run(args, check=True, timeout=30)

        def halt(instance):
            pong.garden("halt", instance)
            live.remove(instance)

        def pairs(instance):
            log = (pong.BUILD / (instance + ".console")).read_text(errors="replace")
            return re.findall(r"fixture Pair (\d+) ([0-9a-f]{32}) ([0-9a-f]{32})", log)

        try:
            boot(c, "bob", True)
            adapter.wait_log(c, b"fixture outsider joined")
            boot(a, "alice", True)
            adapter.wait_log(c, b"fixture outsider directed BYE accepted")
            assert not pairs(a)
            boot(b, "alice", True)
            for guest in (a, b):
                adapter.wait_log(guest, b"fixture endpoint received 8193 bytes on pair 1")
                adapter.wait_log(guest, b"fixture storage retry on pair 1")
            _, aid, bid = pairs(a)[0]
            assert pairs(b) == [("1", bid, aid)]
            upload_signal()
            adapter.wait_log(a, b"fixture PUT waiting at offset zero")
            pong.author(a)
            root = pong.ROOTS[-1]
            pong.src(b, "add", root)
            print("Concurrent source sharing:", pong.status(b, root, "installed", 10, 776, timeout=60), flush=True)
            upload_signal()
            adapter.wait_log(a, b"fixture PUT reset")
            # Exchange the earlier revision after the PUT reset. Its three
            # changed objects require fresh network traffic on both sessions.
            other = pong.ROOTS[0]
            pong.src(a, "publish", other)
            pong.src(b, "add", other)
            print("Source after upload reset:", pong.status(b, other, "installed", 3, 355, timeout=60), flush=True)
            assert pairs(a) == [("1", aid, bid)] and pairs(b) == [("1", bid, aid)]
            routes = [line.split() for line in (private / "routes").read_text().splitlines()]
            sessions = {}
            for row in routes:
                if row[0] == "alice":
                    sessions.setdefault(row[5], set()).add(row[2])
            if len(sessions) != 2 or any(len(members) < 2 for members in sessions.values()):
                raise RuntimeError(f"expected each of two Gardens to share one session for both topics: {sessions}")
            # B's fixture owner was spawned after its KVR endpoint. Withdrawing
            # the selection closes just that store subscription before reboot.
            console = (pong.BUILD / (b + ".console")).read_text(errors="replace")
            children = re.findall(r"bedrock: cell (\d+): .*spawned by cell 3", console)
            pong.garden("stop", b, children[-1])
            adapter.wait_log(a, b"fixture End 1")
            halt(b)
            boot(b, "alice", False)
            adapter.wait_log(a, b"fixture endpoint received 8193 bytes on pair 2")
            adapter.wait_log(b, b"fixture endpoint received 8193 bytes on pair 1")
            _, local, fresh = pairs(a)[1]
            assert local == aid and fresh != bid and pairs(b)[-1] == ("1", fresh, aid)
            adapter.wait_log(a, b"fixture old endpoint rejected delayed HELLO")
            adapter.wait_log(a, b"fixture queued OPEN and OVER")
            deadline = time.monotonic() + 5
            while not any(line.startswith("20") and len(line) == 2 * (73 + 24) for line in (private / "capture").read_text().splitlines()):
                if time.monotonic() > deadline:
                    raise RuntimeError("relay did not withhold the queued OPEN receipt")
                time.sleep(.02)
            # Record the outsider before A also joins Bob's discovery topic.
            outsiders = [line.split()[2] for line in (private / "routes").read_text().splitlines()
                         if line.startswith("bob ")]
            assert len(outsiders) == 1
            # A service conversation has run beside all of this on both Gardens.
            # B's is from its second boot. A's ends with its account.
            conversing = re.compile(r"fixture service \d+ ended after")

            def console(guest):
                return (pong.BUILD / (guest + ".console")).read_text(errors="replace")

            for guest in (a, b):
                adapter.wait_log(guest, b"fixture service 0 echoed")
                assert not conversing.search(console(guest))
            profile(a, "bob", True)
            adapter.wait_log(a, b"fixture End 2")
            adapter.wait_log(a, b"Garden AP enrolled", count=2)
            # The fixture records the old membership's stream closing.
            deadline = time.monotonic() + 10
            while not (private / "cut-disconnected").exists():
                if time.monotonic() > deadline:
                    raise RuntimeError("old account's store connection stayed open")
                time.sleep(.02)
            observer = (pong.BUILD / (c + ".console")).read_text(errors="replace")
            assert not re.search(r"\bfault:", observer) and "assert failed" not in observer
            subprocess.run(["node", Path(__file__).with_name("check-store-capture.mjs"),
                            private / "capture", outsiders[0], aid, bid, fresh], check=True)
            for guest, lost in ((a, 1), (b, 0)):
                log = console(guest)
                assert len(conversing.findall(log)) == lost
                print(re.findall(r"fixture service 0 echoed.*", log)[-1], flush=True)
                assert not re.search(r"\bfault:|assert failed|panic:", log)
            adapter.wait_log(a, b"fixture service 1 opened")
            print("Verified C first, bidirectional exchange, B-only reconnect and account replacement.", flush=True)
        finally:
            for instance in reversed(live):
                pong.garden("halt", instance, check=False)
            relay.terminate()
            relay.wait(timeout=10)
            print("Guest consoles", *(pong.BUILD / (name + ".console") for name in (a, b, c)), flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True)
    args = parser.parse_args()
    run(args.host)
