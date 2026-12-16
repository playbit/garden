#!/usr/bin/env python3
"""Vault step 3 through ordinary starts, using a named VM and its development secret."""
import hashlib
import importlib.util
import os
from pathlib import Path
import re
import secrets
import shutil
import struct
import subprocess
import tempfile

spec = importlib.util.spec_from_file_location("adapter", Path(__file__).with_name("test-ap.py"))
adapter = importlib.util.module_from_spec(spec)
spec.loader.exec_module(adapter)
pong = adapter.pong


def run(secret, alternate):
    instance = "vc" + secrets.token_hex(3)
    print("Console", pong.BUILD / (instance + ".console"), flush=True)

    def garden(op, *args, check=True):
        return pong.garden(op, instance, *args, check=check)

    def boot(unlock=True, vault="_build/apps/vault.g.bin", display=False):
        roles = ("compositor=6", "gpu=7") if display else ()
        apps = ("_build/apps/compositor.g.bin", "_build/apps/gpu.g.bin") if display else ()
        garden("boot", "offscreen=1", "service=0", "gateway=0", "source=1", "quic=2",
               "gardenap=3", "vault=4", "clipboard=5", *roles,
               "prog0=/garden/_build/tests/vault_client/reader.g.bin", "_build/apps/gateway.g.bin",
               "_build/apps/source.bin", "_build/apps/quicprovider.g.bin", "_build/apps/gardenap.g.bin",
               vault, "_build/apps/clipboard.g.bin", *apps)
        if not unlock:
            return
        subprocess.run(["node", "host/macos/profile.mjs", pong.BUILD / (instance + ".vault"),
                        secret],
                       cwd=pong.REPO, check=True, timeout=20)

    def roots(label):
        live = garden("spaces").stdout.splitlines()
        result = []
        for kind in ["heap", "store"]:
            digest = hashlib.sha256(("garden " + kind + "\0" + label).encode()).digest()
            root = "%016x%016x" % struct.unpack("<QQ", digest[:16])
            result.append(any(": " + root + "," in line and "being deleted" not in line for line in live))
        return result

    def push(binary):
        result = garden("push", "_build/tests/" + binary)
        return re.search(r"\b[0-9a-f]{64}\b", result.stdout)[0]

    def start(binary, label, *grants, marker):
        count = adapter.count_log(instance, marker)
        result = garden("start", binary, label, *grants)
        adapter.wait_log(instance, marker, seconds=45, count=count + 1)
        return re.search(r"cell (\d+) runs", result.stdout)[1]

    def refused(op, *args, code):
        result = garden(op, *args, check=False)
        assert result.returncode and (f"({code})" in result.stderr or f"refused: {code} (" in result.stderr), result.stdout + result.stderr

    try:
        boot(display=True)
        first, other = push("vault_client/first.g.bin"), push("vault_client/other.g.bin")
        large = push("swell.bin")
        assert first != other
        a, b = "vault-fixture-a", "vault-fixture-b"
        start(other, "raw-parent", marker=b"vault fixture raw reader kept its channel")
        start(first, a, marker=b"vault fixture has no grant")
        start(first, a, "clipboard", marker=b"vault fixture has clipboard only")
        window = push("vault_client/window.g.bin")
        # Refuse extra grants on a binary with no such parameter. Test RAM separately.
        refused("start", large, "window", "client", "vault", "clipboard", "ram=2", code=-1)
        refused("start", large, "window", "client", "ram=2", code=-5)
        graphical = start(window, "window", "client", "vault", "clipboard",
                          marker=b"vault fixture connected to all three services")
        # The launcher cannot synthesize a custom record. A rejected
        # replacement must leave the running window and its grants intact.
        refused("start", push("entry_note.g.bin"), "window", "client", code=-1)
        rights = re.findall(r"^slot \d+: Channel ([^,]+),", garden("caps", graphical).stdout, re.M)
        assert sorted(rights) == sorted(["SEND", "RECV"] * 2 + [
            "SEND|DUPLICATE|TRANSFER", "RECV|DUPLICATE|TRANSFER"]), rights
        start(window, "window", "client", marker=b"vault fixture opened direct scene")
        one = start(first, a, "vault", "clipboard", marker=b"vault fixture build 1 reads owner 1")
        adapter.wait_log(instance, b"vault fixture opened clipboard second")
        adapter.wait_log(instance, b"vault fixture quotas passed")
        # Only the granted service ends remain after entry.
        channel_rights = re.findall(r"^slot \d+: Channel ([^,]+),", garden("caps", one).stdout, re.M)
        assert "RECV" in channel_rights and "SEND" in channel_rights
        assert all(r in ("SEND", "RECV") for r in channel_rights), channel_rights
        two = start(other, b, "clipboard", "vault", marker=b"vault fixture build 2 reads owner 2")
        adapter.wait_log(instance, b"vault fixture opened clipboard first")
        three = start(other, "third", "vault", marker=b"vault fixture build 2 reads owner 2")
        refused("start", other, "fourth", "vault", code=-5)  # AP occupies the fourth slot.
        # Both CHECK_IMAGE outcomes at capacity. A refusal leaves its writer live.
        refused("start", large, a, "vault", "ram=2", code=-1)
        refused("start", large, a, "ram=2", code=-5)
        assert re.search(rf"^cell {one}: {a}, (waiting|runnable),", garden("cells").stdout, re.M)
        one = start(other, a, "vault", marker=b"vault fixture build 2 reads owner 1")
        refused("retire", a, code=-7)
        garden("stop", three)
        start(other, "fourth", "vault", marker=b"vault fixture build 2 reads owner 2")
        garden("stop", one)
        garden("stop", two)
        # The private store is attached to the vault before this boot ends.
        digest = hashlib.sha256(b"garden private store\0/garden/_build/apps/vault.g.bin").digest()
        vault_id = "%016x%016x" % struct.unpack("<QQ", digest[:16])
        table = next(line for line in garden("spaces").stdout.splitlines() if ": " + vault_id + "," in line)
        assert "owned by" not in table, table
        obj = re.search(r", object (\d+),", table)[1]
        assert re.search(rf"^slot \d+: Space [^,]+, object {obj},", garden("caps", "4").stdout, re.M)
        garden("halt")
        # On a later replicator-only boot, the replicator discovers both ordinary tables.
        # The inactive vault's existing table must remain unopened.
        garden("boot", "offscreen=1", "service=0", "gateway=0", "replicator=1",
               "_build/apps/gateway.g.bin", "_build/apps/replicator.g.bin")
        for label in (a, b):
            table = hashlib.sha256(("garden store\0" + label).encode()).hexdigest()[:16]
            adapter.wait_log(instance, ("replicator: store " + table + " is a tree").encode())
        rows = [line for line in garden("spaces").stdout.splitlines() if ": " + vault_id + "," in line]
        assert len(rows) == 1 and ", object " not in rows[0], rows
        # A fresh argument and the root's replication channel travel together.
        start(first, "synced", marker=b"vault fixture has no grant")
        garden("halt")
        boot()
        one = start(first, a, "vault", marker=b"vault fixture build 1 reads owner 1")
        start(first, a, marker=b"vault fixture has no grant")
        # A different binary uses a's original data and key after a reboot.
        one = start(other, a, "vault", marker=b"vault fixture build 2 reads owner 1")
        start(other, b, "vault", marker=b"vault fixture build 2 reads owner 2")
        garden("stop", one)
        garden("halt")
        # Persist an erase intent while the unlock source is still pending.
        # A restart cannot bypass it, even through a start without vault.
        boot(unlock=False)
        assert all(roots(a)) and all(roots(b))
        refused("retire", a, code=-38)
        refused("start", first, a, code=-38)
        garden("halt")
        boot(vault=alternate)
        garden("retire", a)
        assert not any(roots(a)) and all(roots(b))
        garden("halt")
        boot()
        fresh = adapter.count_log(instance, b"vault fixture fresh 2")
        start(other, a, "vault", marker=b"vault fixture build 2 reads owner 2")
        adapter.wait_log(instance, b"vault fixture fresh 2", count=fresh + 1)
        fresh = adapter.count_log(instance, b"vault fixture fresh 2")
        start(first, b, "vault", marker=b"vault fixture build 1 reads owner 2")
        assert adapter.count_log(instance, b"vault fixture fresh 2") == fresh
        print("Vault grants, limits, reboot, replacement and label retirement passed", flush=True)
    finally:
        garden("halt", check=False)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        secret = Path(directory) / "device.secret"
        with open(secret, "xb", opener=lambda p, f: os.open(p, f, 0o600)) as out:
            out.write(secrets.token_bytes(32))
        with tempfile.TemporaryDirectory(dir=pong.BUILD) as binaries:
            alternate = Path(binaries) / "vault.bin"
            shutil.copyfile(pong.BUILD / "apps/vault.g.bin", alternate)
            run(secret, str(alternate.relative_to(pong.REPO)))
