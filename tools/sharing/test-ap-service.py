#!/usr/bin/env python3
"""Named services from the real AP cell, through a real AP to a fixture service."""
import argparse
import importlib.util
import os
from pathlib import Path
import re
import secrets
import subprocess
import tempfile
import time

spec = importlib.util.spec_from_file_location("adapter", Path(__file__).with_name("test-ap.py"))
ap = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ap)


def exercise(host, private, name):
    live = []
    os.environ["GARDEN_TEST_SERVICES"] = "1"
    relay, port = ap.start_relay(private, host, "0", blob_dir=private / "objects")

    def restart(services):
        nonlocal relay
        relay.terminate()
        relay.wait(timeout=10)
        os.environ["GARDEN_TEST_SERVICES"] = services
        relay, again = ap.start_relay(private, host, port, blob_dir=private / "objects")
        assert again == port

    def profile(actor):
        subprocess.run(["node", "host/macos/profile.mjs", ap.BUILD / (name + ".sock"), host, port,
                        "garden.test", private / "tls.crt", private / "unlock",
                        (private / (actor + ".id")).read_text(), private / (actor + ".seed"),
                        actor + "@example.invalid"], check=True, timeout=30)

    def step(command, text, seconds=90):
        """Run one step of the fixture and wait for the line that it ends with."""
        before = ap.count_log(name, text)
        subprocess.run(["node", "host/macos/profile.mjs", "--record", ap.BUILD / (name + ".sock")],
                       input=bytes([255, command]), check=True, timeout=15)
        ap.wait_log(name, text, seconds=seconds, count=before + 1)

    def console():
        return (ap.BUILD / (name + ".console")).read_text(errors="replace")

    def disconnect():
        (private / "disconnected").unlink(missing_ok=True)
        (private / "disconnect").touch()
        deadline = time.monotonic() + 10
        while not (private / "disconnected").exists():
            assert time.monotonic() < deadline, "the relay did not close its connections"
            time.sleep(.03)

    def connections():
        """The AP connections that an admitted Join has used."""
        return {row.split()[2] for row in (private / "routes").read_text().splitlines()}

    ANSWERS, TOGETHER, FULL, HOLD, LOST, SIGNOUT, UNSUPPORTED, REFUSED, GRANTED = range(1, 10)
    try:
        ap.boot_guest(live, name, "offscreen=1", "service=0", "gateway=0", "source=1", "quic=2",
                      "gardenap=3", "apsetup=1", "vault=4", "mac=" + ap.guest_mac("author"),
                      "_build/apps/gateway.g.bin", "_build/apps/source.bin",
                      "_build/apps/quicprovider.g.bin", "_build/tests/ap_service.g.bin",
                      "_build/apps/vault.g.bin")
        ap.wait_log(name, b"DHCP: eth0 address and route ready", seconds=60)
        profile("alice")
        ap.wait_log(name, b"Garden AP enrolled")
        ap.wait_log(name, b"Garden instances online=1", seconds=30)
        step(ANSWERS, b"AP service answers")
        step(GRANTED, b"AP service granted")
        first = connections()
        step(TOGETHER, b"AP service twelve beside")
        step(FULL, b"AP service full at")
        assert connections() == first, "a service disturbed the connection"
        print("Signed in:", *re.findall(r"AP service (?:twelve|full).*", console()), sep="\n  ", flush=True)

        # Resume offers the feature again.
        step(HOLD, b"AP service held at")
        online = ap.count_log(name, b"Garden instances online=1")
        disconnect()
        step(LOST, b"AP service held conversation lost")
        step(ANSWERS, b"AP service answers")
        ap.wait_log(name, b"Garden instances online=1", seconds=60, count=online + 1)
        assert connections() > first
        print("Resumed", flush=True)

        # An AP without services, reached by the same Resume or a new sign-in.
        step(HOLD, b"AP service held at")
        restart("0")
        step(LOST, b"AP service held conversation lost")
        step(UNSUPPORTED, b"AP service unsupported")
        online = ap.count_log(name, b"Garden instances online=1")
        restart("1")
        ap.wait_log(name, b"Garden instances online=1", seconds=90, count=online + 1)
        step(ANSWERS, b"AP service answers")
        print("Unsupported by an older AP, and back", flush=True)

        # The authority stops admitting the account while a conversation runs.
        step(HOLD, b"AP service held at")
        (private / "revoke").touch()
        step(LOST, b"AP service held conversation lost")
        step(REFUSED, b"AP service refused")
        (private / "revoke").unlink()
        step(ANSWERS, b"AP service answers")
        print("Revoked", flush=True)

        # Another account takes over. Nothing of the first one's survives it.
        step(HOLD, b"AP service held at")
        profile("bob")
        ap.wait_log(name, b"Garden AP enrolled", count=2)
        step(LOST, b"AP service held conversation lost")
        step(ANSWERS, b"AP service answers")
        step(HOLD, b"AP service held at")
        step(SIGNOUT, b"AP service signed out")
        step(LOST, b"AP service held conversation lost")
        print("Changed account and signed out", flush=True)
        assert not re.search(r"\bfault:|assert failed|panic:", console())
    finally:
        relay.terminate()
        relay.wait(timeout=10)
        ap.halt_guests(live)
        print("Guest console", ap.BUILD / (name + ".console"), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True, help="Mac IPv4 address reachable through VZ NAT")
    args = parser.parse_args()
    os.umask(0o077)
    name = "aps" + secrets.token_hex(4)
    with ap.guest_nics(name), tempfile.TemporaryDirectory(prefix="garden-ap-service-") as folder:
        private = Path(folder)
        (private / "objects").mkdir()
        for actor, start in (("alice", 16), ("bob", 32)):
            (private / (actor + ".id")).write_text(bytes(range(start, start + 16)).hex())
            (private / (actor + ".seed")).write_text(secrets.token_hex(16))
        subprocess.run([os.environ.get("OPENSSL", "openssl"), "req", "-x509", "-newkey", "ed25519",
                        "-nodes", "-days", "1", "-subj", "/CN=garden.test",
                        "-addext", "subjectAltName=DNS:garden.test", "-keyout", private / "tls.key",
                        "-out", private / "tls.crt"], check=True)
        exercise(args.host, private, name)


if __name__ == "__main__":
    main()
