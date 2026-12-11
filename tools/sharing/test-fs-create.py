#!/usr/bin/env python3
"""Create a private filesystem with the packaged boot roles and reopen it offline."""
import argparse
import importlib.util
import os
from pathlib import Path
import secrets
import subprocess
import tempfile

here = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("vault", here / "test-vault.py")
vault = importlib.util.module_from_spec(spec)
spec.loader.exec_module(vault)
adapter, pong, BUILD = vault.adapter, vault.pong, vault.BUILD


def run(private, host):
    for person in ("alice", "bob"):
        (private / (person + ".id")).write_text(secrets.token_hex(16))
        (private / (person + ".seed")).write_text(secrets.token_hex(16))
    secret = private / "device.secret"
    secret.write_bytes(secrets.token_bytes(32))
    subprocess.run([os.environ.get("OPENSSL", "openssl"), "req", "-x509", "-newkey", "ed25519", "-nodes",
                    "-days", "1", "-subj", "/CN=garden.test", "-addext", "subjectAltName=DNS:garden.test",
                    "-keyout", private / "tls.key", "-out", private / "tls.crt"], check=True,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    peer, port = adapter.start_relay(private, host, "0")
    instance = vault.Garden(private, host, port, "_build/apps/vault.g.bin")

    def boot(options, binaries):
        pong.garden("boot", instance.name, "offscreen=1", "service=0", "gateway=0", "source=1",
                    *options, "_build/apps/gateway.g.bin", "_build/apps/source.bin", *binaries)
        instance.live = True

    def filesystem(service, interval, *markers):
        boot(["fs=2", "vault=3", "fsclient=4", *interval],
             ["_build/apps/" + service + ".g.bin", instance.vault, "_build/tests/fs_founder.g.bin"])
        subprocess.run(["node", "host/macos/profile.mjs", BUILD / (instance.name + ".vault"), secret],
                       cwd=pong.REPO, check=True, timeout=25)
        for marker in markers:
            adapter.wait_log(instance.name, marker, seconds=30)
        instance.halt()

    def signin(actor):
        boot(["quic=2", "gardenap=3", "apsetup=1", "vault=4"],
             ["_build/apps/quicprovider.g.bin", instance.client, instance.vault])
        instance.profile(actor)
        instance.halt()

    create = ["fsids=1000-1999"]
    ready = b"fs: private filesystem ready"
    denied = b"founder: session denied"
    try:
        filesystem("fscreate", create, b"needs the confirmed owner's unlocked vault", denied)
        signin("alice")
        filesystem("fscreate", [], b"needs a valid founding File ID interval", denied)
        boot(["fs=2", "vault=3", *create], ["_build/tests/fs_founder/reserve.g.bin", instance.vault])
        subprocess.run(["node", "host/macos/profile.mjs", BUILD / (instance.name + ".vault"), secret],
                       cwd=pong.REPO, check=True, timeout=25)
        adapter.wait_log(instance.name, b"founder: reserved archive and allocated vault keys")
        instance.cut()
        filesystem("fs", [], denied)
        # An abandoned preparation used to leave four keys and an import per
        # interval. More requests than would fill the 37 slots still leave room
        # to finish the original owner's policy.
        for first in range(2000, 2010):
            filesystem("fscreate", [f"fsids={first}-{first}"], b"conflicts with the existing archive", denied)
        filesystem("fscreate", create, ready, denied)
        filesystem("fscreate", create, ready, denied)
        filesystem("fscreate", ["fsids=2000-2999"], b"conflicts with the existing archive", denied)
        filesystem("fs", ["fsids=1000-1009"], b"founder: encrypted note saved")
        filesystem("fs", [], b"founder: private note reopened offline")
        signin("bob")
        filesystem("fscreate", create, b"conflicts with the existing archive", denied)
        filesystem("fs", [], denied)
        print("A second confirmed account could neither claim nor open the archive", flush=True)
        print("Confirmed account created and reopened a private file across offline boots", flush=True)
    finally:
        if instance.live:
            pong.garden("halt", instance.name, check=False)
        peer.terminate()
        peer.wait(timeout=5)
        print("Guest console", BUILD / (instance.name + ".console"), flush=True)


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True, help="Mac IPv4 address reachable through VZ NAT")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="garden-fs-founder-") as private:
        run(Path(private), args.host)
