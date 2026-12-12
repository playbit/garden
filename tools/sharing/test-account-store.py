#!/usr/bin/env python3
"""Exercise the packaged AP/KVR root on two clones, then reopen both trees offline."""
import argparse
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

spec = importlib.util.spec_from_file_location("adapter", Path(__file__).with_name("test-ap.py"))
adapter = importlib.util.module_from_spec(spec)
spec.loader.exec_module(adapter)
pong = adapter.pong
BUILD = pong.BUILD
REPORT = re.compile(r"accountstore (seeded|flushed|reopened) local=([0-9a-f]{16}) root=([0-9a-f]{64}) rows=([0-9a-f]{16}(?: [0-9a-f]{16})?)")
ELECT = re.compile(r"replicator: the (lower|higher) identity:")
JOIN, LEAVE, SEND = 0x10, 0x14, 0x20


def console(name):
    return (BUILD / (name + ".console")).read_text(errors="replace").rsplit("bedrock: mounted share garden at /garden", 1)[-1]


def wait(name, check, what):
    limit = time.monotonic() + 75
    while time.monotonic() < limit:
        log = console(name)
        if "fault: BRK" in log or "accountstore: failed" in log:
            raise RuntimeError(log[-3500:])
        result = check(log)
        if result:
            return result
        time.sleep(.1)
    raise RuntimeError(f"{name} did not report {what}: {log[-2500:]}")


def report(name, phase):
    return wait(name, lambda log: next((row for row in reversed(REPORT.findall(log))
                                       if row[0] == phase), None), phase)


def store_frames(capture, topic):
    # The AP fixture appends one hex-encoded frame per line. Ignore an unfinished line.
    return [bytes.fromhex(line.decode()) for line in capture.read_bytes().split(b"\n")[:-1]
            if line[2:66] == topic]


def pair_ids(frames, a, b, a_rounds):
    # Both KVRs have checked the other's HELLO. Their election identifies
    # which of the two directed Send destinations belongs to each guest.
    orders = [ELECT.findall(console(name)) for name in (a, b)]
    assert [len(order) for order in orders] == [a_rounds, 1], orders
    assert orders[0][-1] != orders[1][-1], orders
    targets = {frame[33:49].hex() for frame in frames if frame[0] == SEND}
    peers = sorted(targets, reverse=orders[0][-1] == "higher")
    assert len(peers) == 2 and "00" * 16 not in peers, peers
    return tuple(peers)


def duplex_channels(name, slot):
    caps = pong.garden("caps", name, slot).stdout
    return set(re.findall(r"Channel SEND\|RECV[^,]*, object (\d+), [^\n]*the other end object (\d+)", caps))


def run(host):
    os.umask(0o077)
    tag = secrets.token_hex(4)
    a, b = "kvra" + tag, "kvrb" + tag
    release = BUILD / "release/Garden.app/Contents/Resources"
    packaged = (release / "disk.version").read_text().strip()
    live = []
    disks = []
    relay = None
    with adapter.guest_nics(a, b), tempfile.TemporaryDirectory(prefix="garden-kvr-") as directory:
        private = Path(directory)
        subprocess.run(["/usr/bin/tar", "-xJf", release / "disk.tar.xz", "-C", private, "disk.img"], check=True)
        actor = bytes(range(16, 32)).hex()
        (private / "alice.id").write_text(actor)
        # The relay fixture loads both disposable profiles at startup.
        (private / "bob.id").write_text(bytes(range(32, 48)).hex())
        (private / "bob.seed").write_text(secrets.token_hex(16))
        seed = private / "alice.seed"
        account_key = secrets.token_bytes(16)
        seed.write_text(account_key.hex())
        logical = hashlib.sha256(b"garden.store.v1\0" + bytes.fromhex(actor) + b"vault.account.v1").digest()[:16]
        secret = hmac.digest(account_key, b"garden.store.transport.v1\0" + logical, "sha256")
        topic = hashlib.sha256(b"garden.store.topic.v1\0" + secret).hexdigest().encode()
        capture = private / "capture"
        subprocess.run([os.environ.get("OPENSSL", "openssl"), "req", "-x509", "-newkey", "ed25519",
                        "-nodes", "-days", "1", "-subj", "/CN=garden.test", "-addext",
                        "subjectAltName=DNS:garden.test", "-keyout", private / "tls.key",
                        "-out", private / "tls.crt"], check=True)
        owner_slots = {}

        def boot(name):
            mac = adapter.guest_mac("author" if name == a else "recipient")
            adapter.boot_guest(live, name, "offscreen=1", "service=0", "apsetup=1", "mac=" + mac)

        def halt(name):
            pong.garden("halt", name)
            live.remove(name)

        def profile(name, enroll):
            args = ["node", "host/macos/profile.mjs", BUILD / (name + ".sock"),
                    host, port, "garden.test", private / "tls.crt", private / (name + ".unlock")]
            if enroll:
                args += [actor, seed, "alice@example.invalid"]
            subprocess.run(args, check=True, timeout=30)

        try:
            fixture_root = None
            local = {}
            for name in (a, b):
                disk = BUILD / (name + ".store.img")
                assert not disk.exists()
                subprocess.run(["/bin/cp", "-c", private / "disk.img", disk], check=True)
                disks.append(disk)
                boot(name)
                current = pong.garden("roots", name).stdout.split("good:", 1)[0]
                assert "current: root " + packaged in current
                bedrock, init = re.search(r"bedrock ([0-9a-f]{64}), [0-9]+ bytes; init ([0-9a-f]{64}),", current).groups()
                roles = re.search(r"^  line: (.+)$", current, re.M)[1].split()
                assert any(role.startswith("replicator=") for role in roles)
                staged = pong.garden("stage", name, "bedrock=" + bedrock, "init=" + init,
                                     *roles, "storeowner=_build/tests/accountstore.bin").stdout
                root = re.search(r"staged the root ([0-9a-f]{64})", staged)[1]
                assert fixture_root is None or root == fixture_root
                fixture_root = root
                pong.garden("activate", name, root)
                _, marker, _, rows = report(name, "seeded")
                assert rows == marker
                local[name] = marker
                cells = pong.garden("cells", name).stdout
                kvr = re.search(r"^cell (\d+): replicator,", cells, re.M)[1]
                if name == a:
                    a_kvr = kvr
                    a_ap = re.search(r"^cell (\d+): gardenap,", cells, re.M)[1]
                owner_slots[name] = re.search(r"^cell (\d+): storeowner,", cells, re.M)[1]
                caps = pong.garden("caps", name, kvr).stdout
                assert ": Channel " in caps and ": Instance " not in caps
                wait(name, lambda log: "accountstore selection sent" in log, "owner selection")
                pong.garden("pause", name, owner_slots[name])
            assert local[a] != local[b]
            print("Starter", packaged, "fixture root", fixture_root, flush=True)
            relay, port = adapter.start_relay(private, host, "0")
            profile(a, True)
            profile(b, True)
            for name in (a, b):
                wait(name, ELECT.search, "the first store HELLO")
            initial = store_frames(capture, topic)
            assert sum(f[0] == JOIN for f in initial) == 2
            original = pair_ids(initial, a, b, 1)
            print("Initial store peers A/B", *original, flush=True)

            # Keep APPLY pending until Add finishes so the same pair must
            # exchange store frames again after the source transfer.
            pong.src(a, "open", "main", "share")
            pong.src(a, "put", "share", "fixture.accountsync", text=f"fn sample = exit {int(tag[:6], 16)}")
            pong.src(a, "commit", "share", "Fixture source")
            source = pong.src(a, "hash", "main", "fixture.accountsync.sample").split()[0]
            pong.src(a, "publish", source)
            pong.src(b, "add", source)
            deadline = time.monotonic() + 60
            while True:
                status = pong.src(b, "status", source)
                if re.match(r"installed [1-9][0-9]* objects [1-9][0-9]* bytes ", status):
                    break
                if status.startswith("failed") or time.monotonic() > deadline:
                    raise RuntimeError(status)
                time.sleep(.1)
            print("Concurrent source transfer", status, flush=True)

            after_add = len(store_frames(capture, topic))
            for name in (a, b):
                pong.garden("resume", name, owner_slots[name])
            expected = sorted(local.values())
            first = []
            for name in (a, b):
                _, marker, root, rows = report(name, "flushed")
                assert marker == local[name] and sorted(rows.split()) == expected
                first.append(root)
            assert first[0] == first[1]
            print("Both owners flushed both rows", first[0], flush=True)

            active = store_frames(capture, topic)
            membership = [f[0] for f in active if f[0] in (JOIN, LEAVE)]
            assert membership == [JOIN, JOIN], f"store membership changed during Source Add: {membership}"
            assert pair_ids(active[after_add:], a, b, 1) == original
            print("Same store peers after Add", *original, flush=True)

            # Withdraw B alone. AP and QUIC can deliver a graceful departure
            # before B reboots. A retains both its subscriber and its tree.
            for name in (a, b):
                wait(name, lambda log: "1 applied there" in log, "the completed owner pull")
            ap_ends = duplex_channels(a, a_ap)
            data_end, = (end for end in duplex_channels(a, a_kvr) if (end[1], end[0]) in ap_ends)
            pong.garden("stop", b, owner_slots[b])
            # Leave B's transport running until A has processed the departure.
            # KVR drops its duplex data endpoint on End.
            wait(a, lambda log: data_end not in duplex_channels(a, a_kvr), "retirement of B's endpoint")
            halt(b)
            boot(b)
            _, _, root, rows = report(b, "reopened")
            assert root == first[0] and sorted(rows.split()) == expected
            profile(b, False)

            def fresh_a(log):
                rounds = list(ELECT.finditer(log))
                return len(rounds) >= 2 and "0 applied there" in log[rounds[-1].end():]

            wait(a, fresh_a, "a fresh pair and a completed unchanged pull")
            wait(b, lambda log: "0 applied there" in log.rsplit("accountstore reopened", 1)[-1],
                 "the reverse unchanged pull after reconnect")
            records = store_frames(capture, topic)
            joins = [i for i, f in enumerate(records) if f[0] == JOIN]
            assert len(joins) == 3 and joins[-1] >= len(active), joins
            fresh = pair_ids(records[joins[-1] + 1:], a, b, 2)
            assert fresh[0] == original[0], f"A reconnected: {original} -> {fresh}"
            assert fresh[1] not in original, f"B reused a store peer ID: {original} -> {fresh}"
            print("After B reboot, store peers A/B", *fresh, flush=True)
            for name in (a, b):
                halt(name)
            relay.terminate()
            relay.wait(timeout=10)
            relay = None
            for name in (a, b):
                boot(name)
                # A new cell prints the committed tree before either selection
                # grant. The relay is down and neither host has sent a profile.
                _, marker, root, rows = report(name, "reopened")
                assert marker == local[name] and root == first[0] and sorted(rows.split()) == expected
                print(name, "offline durable root", root, "rows", rows, flush=True)
        finally:
            print("Guest consoles", BUILD / (a + ".console"), BUILD / (b + ".console"), flush=True)
            try:
                if relay is not None:
                    relay.terminate()
                    relay.wait(timeout=10)
            finally:
                adapter.halt_guests(live)
            for disk in disks:
                disk.unlink(missing_ok=True)
    print("Both pulls restarted after B reconnected. Both disks reopened equal.", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True)
    run(parser.parse_args().host)
