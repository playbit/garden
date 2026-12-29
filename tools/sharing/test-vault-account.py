#!/usr/bin/env python3
"""Exercise the vault and the selected KVR through the real AP with disposable accounts."""
import argparse
import hashlib
import importlib.util
import os
from pathlib import Path
import re
import secrets
import shutil
import socket
import subprocess
import tempfile
import time

from home_account import account, select_window

spec = importlib.util.spec_from_file_location("adapter", Path(__file__).with_name("test-ap.py"))
adapter = importlib.util.module_from_spec(spec)
spec.loader.exec_module(adapter)
pong = adapter.pong


def run(host):
    os.umask(0o077)
    tag = "vt" + secrets.token_hex(3)
    a, b, c = (tag + suffix for suffix in "abc")
    live = []
    with tempfile.TemporaryDirectory(prefix="garden-account-tier-") as directory:
        private = Path(directory)
        for actor in ("alice", "bob"):
            (private / (actor + ".id")).write_text(secrets.token_hex(16))
            (private / (actor + ".seed")).write_text(secrets.token_hex(16))
        subprocess.run([os.environ.get("OPENSSL", "openssl"), "req", "-x509", "-newkey", "ed25519",
                        "-nodes", "-days", "1", "-subj", "/CN=garden.test", "-addext",
                        "subjectAltName=DNS:garden.test", "-keyout", private / "tls.key",
                        "-out", private / "tls.crt"], check=True, stderr=subprocess.DEVNULL)
        tree = private / "src"
        shutil.copytree(pong.REPO / "src", tree, ignore=shutil.ignore_patterns("tests", ".base"))
        (tree / "tests").mkdir()
        shutil.copyfile(pong.REPO / "src/tests/vault.g", tree / "tests/vault.g")
        fixtures = pong.REPO / "tests/fixtures/vault-account"
        shutil.copytree(fixtures, tree / "tests/accounttier")
        for op in range(7):
            (tree / f"tests/accounttier/quota{op}.g").write_text(f"fn main startup std.start.Grants = tests.accounttier.quota.run startup {op}\n")
        artifacts = pong.BUILD / tag
        artifacts.mkdir()

        def compile_client(binary):
            out = artifacts / binary
            if not out.exists():
                out.mkdir()
                with (out / "fixture.c").open("w") as source:
                    subprocess.run([pong.BUILD / "lang", "build", tree, "tests.accounttier." + binary + ".main"],
                                   stdout=source, check=True)
                subprocess.run([pong.BUILD / "app-backend", "--direct", pong.BUILD / "app.env",
                                out / "fixture.c", out], check=True)
            return (out / "app.bin").relative_to(pong.REPO)

        owner = subprocess.run(["./run.sh", "incognito=1", compile_client("owner")], cwd=pong.REPO,
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=120)
        assert owner.returncode == 0 and "other-account ciphertext passed" in owner.stdout and "cell 0: exit 0" in owner.stdout, owner.stdout[-4000:]
        # Stop at two exact durable boundaries in a private build of the real vault.
        # Use the same binary, disk and ordinary program label on every boot.
        stops = [(tree / "sys/vault.g", "  commit kept\n  if retirement.replacement.used", "commit kept", "identity committed"),
                 (tree / "sys/vault/tier.g", "    locator.phase = RETIRING\n    commit locator", "commit locator", "retiring committed")]
        for path, anchor, commit, marker in stops:
            source = path.read_text()
            assert source.count(anchor) == 1
            indent = re.search(r"^( *)" + commit, anchor, re.MULTILINE)[1]
            stop = f'{commit}\n{indent}if tests.accounttier.interrupted.cutting then {{ print "{marker}\\n"; exit 0 }}'
            path.write_text(source.replace(anchor, anchor.replace(commit, stop)))
        interrupted = compile_client("interrupted")
        for path, _, _, _ in stops:
            shutil.copyfile(pong.REPO / "src" / path.relative_to(tree), path)
        disk = private / "interrupted.img"
        with disk.open("xb") as image:
            image.truncate(16 * 1024**3)
        for marker in ("identity committed", "migrated account writable on vault-only reopen",
                       "retiring committed", "authorized reset finished on reopen"):
            guest = subprocess.run([pong.BUILD / "vzrun", pong.BUILD / "linux/Image", pong.BUILD / "initramfs.cpio",
                                    f"console=hvc0 share=garden driver_async_probe=virtio-pci -- /garden/{interrupted}",
                                    "2048", "4", f"share={pong.REPO}", f"disk={disk}"], cwd=pong.REPO, timeout=90,
                                   stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
            assert guest.returncode == 0 and marker in guest.stdout and "cell 0: exit 0" in guest.stdout, guest.stdout[-4000:]
        print("Vault-only boots recovered interrupted re-enrollment and reset", flush=True)
        relay, port = adapter.start_relay(private, host, "0")

        staged = None

        def boot(name):
            mac = bytearray(hashlib.sha256(name.encode()).digest()[:6])
            mac[0] = (mac[0] & 0xfc) | 2
            if name == a and staged:
                pong.garden("boot", name, "offscreen=1", "service=0", "mac=" + mac.hex(":"), "apsetup=1", "system=" + staged)
                live.append(name)
                return
            desktop = ["home=6", "gpu=7"] if name == a else []
            gui = ["_build/apps/home.g.bin", "_build/apps/gpu.g.bin"] if desktop else []
            vault = compile_client("recipient") if name == c else "_build/apps/vault.g.bin"
            pong.garden("boot", name, *desktop, "offscreen=1", "service=0", "gateway=0", "source=1",
                        "quic=2", "gardenap=3", "apsetup=1", "vault=4", "replicator=5",
                        "mac=" + mac.hex(":"), "_build/apps/gateway.g.bin", "_build/apps/source.bin",
                        "_build/apps/quicprovider.g.bin", "_build/apps/gardenap.g.bin", vault,
                        "_build/apps/replicator.g.bin", *gui)
            live.append(name)

        def halt(name):
            pong.garden("halt", name)
            live.remove(name)

        def home(op, *words):
            return pong.garden(op, a, *words).stdout

        def click(text):
            deadline = time.monotonic() + 20
            while time.monotonic() < deadline:
                match = re.search(r'glyph-run at (-?[\d.]+),(-?[\d.]+).* visible .* "' + re.escape(text) + '"', home("tree"))
                if match:
                    x, y = (round(float(v)) for v in match.groups())
                    home("input", f"move {x + 3} {y + 4}", "down left", "up left")
                    return
                time.sleep(.08)
            raise RuntimeError(f"Home did not draw {text}")

        def profile(name, actor=None):
            args = ["node", "host/macos/profile.mjs", pong.BUILD / (name + ".sock"), host,
                    port, "garden.test", private / "tls.crt", private / (name + ".unlock")]
            if actor:
                args += [(private / (actor + ".id")).read_text(), private / (actor + ".seed"),
                         actor + "@example.invalid"]
            marker = b"Garden AP enrolled" if actor else b"Garden AP profile unlocked"
            count = adapter.count_log(name, marker)
            subprocess.run(args, check=True, timeout=30)
            adapter.wait_log(name, marker, seconds=30, count=count + 1)

        def client(name, binary, marker, compartment="tier-test-client"):
            path = compile_client(binary)
            result = pong.garden("push", name, path)
            digest = re.search(r"\b[0-9a-f]{64}\b", result.stdout)[0]
            count = adapter.count_log(name, marker)
            pong.garden("start", name, digest, compartment, "vault")
            adapter.wait_log(name, marker, seconds=45, count=count + 1)

        def quota(guest, op):
            client(guest, f"quota{op}", b"tier fixture quota assertion passed", "tier-quota-client")

        try:
            print("Disposable guests", a, b, flush=True)
            boot(a)
            profile(a, "alice")
            client(a, "write", b"tier fixture wrote marked data and key")
            boot(b)
            profile(b, "alice")
            client(b, "read", b"tier fixture read and verified remote signature")
            witness = subprocess.check_output(["node", Path(__file__).with_name("check-vault-row.mjs"), private], text=True)
            assert re.fullmatch("[0-9a-f]+", witness)
            target = tree / "tests/accounttier/recipient.g"
            with target.open("a") as source:
                source.write('\nfn witness -> str = "' + witness + '"\n')
            boot(c)
            profile(c, "bob")
            adapter.wait_log(c, b"Bob refused Alice's captured row")
            client(c, "absent", b"tier fixture cannot read the earlier account")
            # The quota check counts every Join. Bob has finished and
            # could otherwise rejoin during Alice's recovery.
            halt(c)
            quota(a, 0)
            quota(b, 5)
            relay.terminate()
            relay.wait(timeout=10)
            quota(a, 1)
            quota(b, 2)
            client(a, "edit", b"tier fixture committed offline edit")
            client(b, "edit", b"tier fixture committed offline edit")
            result = pong.garden("stage", a, "bedrock=_build/bedrock", "init=_build/apps/init.bin",
                                 "gateway=_build/apps/gateway.g.bin", "source=_build/apps/source.bin",
                                 "gpu=_build/apps/gpu.g.bin", "home=_build/apps/home.g.bin",
                                 "quic=_build/apps/quicprovider.g.bin", "gardenap=_build/apps/gardenap.g.bin",
                                 "clipboard=_build/apps/clipboard.g.bin", "vault=_build/apps/vault.g.bin",
                                 "replicator=_build/apps/replicator.g.bin")
            staged = re.search(r"staged the root ([0-9a-f]{64})", result.stdout)[1]
            halt(a)
            halt(b)
            relay, port = adapter.start_relay(private, host, port)
            # Reuse A's disk with Vault and no AP role or account grant.
            pong.garden("boot", a, "offscreen=1", "service=0", "gateway=0", "source=1", "vault=2",
                        "_build/apps/gateway.g.bin", "_build/apps/source.bin", "_build/apps/vault.g.bin")
            live.append(a)
            cells = pong.garden("cells", a).stdout
            assert "vault" in cells and "gardenap" not in cells, cells
            with socket.socket(socket.AF_UNIX) as unlock:
                unlock.settimeout(10)
                unlock.connect(str(pong.BUILD / (a + ".vault")))
                tag = secrets.token_bytes(4)
                unlock.sendall(bytes([0, 37, 1]) + tag + (private / (a + ".unlock")).read_bytes())
                assert unlock.makefile("rb").read(8) == bytes([0, 6, 1, 0]) + tag
            quota(a, 6)
            halt(a)
            boot(a)
            profile(a)
            boot(b)
            profile(b)
            for guest in (a, b):
                client(guest, "winner", b"tier fixture read the later offline edit")
            adapter.wait_log(a, b"selected owner full", seconds=30)
            def admissions():
                peers = {line.split()[2] for line in (private / "routes").read_text().splitlines()
                         if line.startswith("alice ")}
                joins = [line for line in (private / "capture").read_text().splitlines()
                         if line.startswith("10") and len(line) == 66]
                return peers, joins

            peers, joins = admissions()
            assert peers and joins
            quota(a, 3)
            quota(a, 4)
            quota(b, 4)
            assert admissions() == (peers, joins), "quota recovery reopened a relay subscription"
            relay.terminate()
            relay.wait(timeout=10)
            select_window(home, "alice")
            click("Sign out")
            account(home, "Sign in")
            client(a, "absent", b"tier fixture cannot read the earlier account")
            halt(a)
            boot(a)
            profile(a)
            account(home, "Sign in")
            client(a, "absent", b"tier fixture cannot read the earlier account")
            client(b, "read", b"tier fixture read and verified remote signature")
            frames = [bytes.fromhex(line) for line in (private / "capture").read_text().splitlines()]
            sends = [f for f in frames if f and f[0] == 32]
            assert sends, "no relayed store traffic"
            for sentinel in (b"marked name", b"synced plaintext sentinel", b"marked signing key",
                             b"local name", b"local plaintext sentinel", bytes(range(1, 33))):
                assert all(sentinel not in f for f in sends)
            client(b, "winner", b"tier fixture read the later offline edit")
            client(a, "local", b"tier fixture retained the local-only value")
            relay, port = adapter.start_relay(private, host, port)
            profile(a, "alice")
            client(a, "winner", b"tier fixture read the later offline edit")
            print("Remote read and signing, local-only item, offline convergence, sign-out, reboot and capture passed")
        finally:
            for name in reversed(live):
                pong.garden("halt", name, check=False)
            relay.terminate()
            relay.wait(timeout=10)
            shutil.rmtree(artifacts)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True)
    run(parser.parse_args().host)
