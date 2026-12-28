#!/usr/bin/env python3
"""Time independent vault writes on two ordinary selected-store guests."""
import concurrent.futures
import hashlib
import hmac
import importlib.util
import os
from pathlib import Path
import re
import secrets
import shutil
import subprocess
import sys
import tempfile
import time

spec = importlib.util.spec_from_file_location("pair", Path(__file__).with_name("test-account-store.py"))
pair = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pair)
ap, garden, build = pair.adapter, pair.pong.garden, pair.BUILD


def run(host, ap_binary, actor, account_key):
    os.umask(0o077)
    tag = "wake" + secrets.token_hex(3)
    names = [tag + suffix for suffix in "ab"]
    live, clients = [], []
    with ap.guest_nics(*names), tempfile.TemporaryDirectory(dir=build) as path:
        tmp = Path(path)
        (tmp / "bob.id").write_text(secrets.token_hex(16))
        (tmp / "bob.seed").write_text(secrets.token_hex(16))
        (tmp / "alice.id").write_text(actor)
        seed = tmp / "alice.seed"
        seed.write_text(account_key.hex())
        logical = hashlib.sha256(b"garden.store.v1\0" + bytes.fromhex(actor) + b"vault.account.v1").digest()[:16]
        key = hmac.digest(account_key, b"garden.store.transport.v1\0" + logical, "sha256")
        topic = hashlib.sha256(b"garden.store.topic.v1\0" + key).hexdigest().encode()
        subprocess.run([os.environ.get("OPENSSL", "openssl"), "req", "-x509", "-newkey", "ed25519",
                        "-nodes", "-days", "1", "-subj", "/CN=garden.test", "-addext",
                        "subjectAltName=DNS:garden.test", "-keyout", tmp / "tls.key",
                        "-out", tmp / "tls.crt"], check=True, stderr=subprocess.DEVNULL)
        tree = tmp / "src"
        shutil.copytree("src", tree, ignore=shutil.ignore_patterns("tests", ".base"))
        (tree / "tests").mkdir()
        shutil.copyfile("tests/fixtures/vault-account/edit.g", tree / "tests/edit.g")
        with (tmp / "edit.c").open("w") as source:
            subprocess.run([build / "lang", "build", tree, "tests.edit.main"], stdout=source, check=True)
        subprocess.run([build / "app-backend", "--direct", build / "app.env", tmp / "edit.c", tmp], check=True)

        def sends():
            return [f for f in pair.store_frames(tmp / "capture", topic) if f[0] == pair.SEND]

        # Measure until the later of observed remote APPLY and the last Send.
        def settled(start):
            last = time.monotonic()
            count = len(sends())
            while time.monotonic() - last < 1.2:
                assert time.monotonic() - start < 30
                time.sleep(.01)
                if len(sends()) != count:
                    last, count = time.monotonic(), len(sends())
            return last - start

        def sample():
            result = []
            for name in names:
                cells = garden("cells", name).stdout
                result.append([re.search(r"(\d+) exits.*? ([0-9.]+) of", line).groups()
                               for line in cells.splitlines() if re.match("^cell [2345]:", line)])
                assert len(result[-1]) == 4
            return result

        def applied(i):
            return pair.console(names[i]).count(", 1 applied there,")

        # Each fresh compartment adds one distinct key even though the
        # existing vault edit client always writes the same item name.
        def measure(writers, trial):
            before = len(sends())
            prior = [applied(i) for i in range(2)]

            def write(i):
                garden("start", names[i], clients[i], f"wake-{trial}-{i}", "vault")

            with concurrent.futures.ThreadPoolExecutor(2) as pool:
                start = time.monotonic()
                list(pool.map(write, writers))
                while any(applied(1 - i) == prior[1 - i] for i in writers):
                    assert time.monotonic() - start < 20
                    time.sleep(.001)
            delay = time.monotonic() - start
            last = settled(start)
            frames = sends()[before:]
            assert all(applied(1 - i) == prior[1 - i] + 1 for i in writers)
            print(writers, "apply ms", round(1000 * delay, 1), "last ms", round(1000 * last, 1),
                  "sends", len(frames), "bytes", sum(len(f)+4 for f in frames), flush=True)

        relay, port = ap.start_relay(tmp, host, "0")
        try:
            for name in names:
                assert not (build / (name + ".store.img")).exists()
                ap.boot_guest(live, name, "offscreen=1", "service=0", "gateway=0", "source=1", "quic=2",
                              "gardenap=3", "apsetup=1", "vault=4", "replicator=5", "mac=" + ap.guest_mac(name),
                              "_build/apps/gateway.g.bin", "_build/apps/source.bin", "_build/apps/quicprovider.g.bin",
                              ap_binary, "_build/apps/vault.g.bin", "_build/apps/replicator.g.bin")
                ap.wait_log(name, b"DHCP: eth0 address and route ready", seconds=60)
                clients.append(re.search(r"\b[0-9a-f]{64}\b", garden("push", name, tmp / "app.bin").stdout)[0])
                subprocess.run(["node", "host/macos/profile.mjs", build / (name + ".sock"), host, port,
                                "garden.test", tmp / "tls.crt", tmp / (name + ".unlock"), actor, seed,
                                "alice@example.invalid"], check=True, timeout=30)
            for name in names:
                ap.wait_log(name, b"identity:")
            settled(time.monotonic())
            print("guests", names, "leader", [i for i in range(2) if "lower identity:" in pair.console(names[i])])
            for trial, writers in enumerate([[0], [1]] * 3 + [[0, 1]] * 3):
                measure(writers, trial)
            start = len(sends())
            first = sample()
            time.sleep(8)
            second = sample()
            print("idle sends", len(sends()) - start)
            for name, initial, final in zip(names, first, second):
                print(name, "QUIC, AP, vault, KVR exits",
                      [int(b[0]) - int(a[0]) for a, b in zip(initial, final)],
                      "held MiB", [float(b[1]) for b in final])
            assert len(sends()) == start
            assert all("assert failed" not in pair.console(name) and ": fault:" not in pair.console(name)
                       for name in names)
            assert sum(f[0] == pair.JOIN for f in pair.store_frames(tmp / "capture", topic)) == 2
        finally:
            try:
                ap.halt_guests(live)
            finally:
                relay.terminate()
                relay.wait(timeout=10)
            for name in live:
                (build / (name + ".store.img")).unlink(missing_ok=True)


if __name__ == "__main__":
    if len(sys.argv) < 3:
        sys.exit("usage: measure-store-wake.py HOST_IPV4 AP_BINARY ...")
    # Hold the account-derived row indexes constant across the builds.
    actor, account_key = secrets.token_hex(16), secrets.token_bytes(16)
    for binary in sys.argv[2:]:
        print(binary, flush=True)
        run(sys.argv[1], binary, actor, account_key)
