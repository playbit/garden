#!/usr/bin/env python3
"""The vault under a headless Garden AP client (docs/vault.md).

A refused replacement and power cuts around the confirming put leave the
earlier credential or the new one, whole. A vault cell that ends loses no
item. The disk holds neither account key nor email, and the AP client's
binary links no signing code."""
import argparse
import importlib.util
import os
from pathlib import Path
import re
import secrets
import shutil
import signal
import socket
import ssl
import subprocess
import tempfile
import time

spec = importlib.util.spec_from_file_location("adapter", Path(__file__).with_name("test-ap.py"))
adapter = importlib.util.module_from_spec(spec)
spec.loader.exec_module(adapter)
pong = adapter.pong
BUILD = pong.BUILD


def scan(image, needles):
    """The needles found in the image's data, holes skipped."""
    found = set()
    with open(image, "rb") as f:
        fd = f.fileno()
        end = os.fstat(fd).st_size
        pos = 0
        while pos < end:
            try:
                data = os.lseek(fd, pos, os.SEEK_DATA)
            except OSError:
                break
            hole = os.lseek(fd, data, os.SEEK_HOLE)
            os.lseek(fd, data, os.SEEK_SET)
            tail = b""
            while data < hole:
                chunk = os.read(fd, min(1 << 24, hole - data))
                if not chunk:
                    break
                data += len(chunk)
                window = tail + chunk
                found.update(n for n in needles if n in window)
                tail = window[-64:]
            pos = hole
    return found


def signing_functions(program):
    """The signing, curve and SHA-512 functions the program reaches, by the compiler's own list."""
    listed = subprocess.run([BUILD / "lang", "check", "src", program], cwd=pong.REPO, capture_output=True,
                            text=True, check=True).stdout
    reached = re.findall(r"^fn (\S+)", listed, re.M)
    assert program in reached, f"the compiler listed no functions for {program}"
    return sorted(f for f in reached if re.search(r"\.sign\.|ed25519|x25519|sha512", f))


class Garden:
    """One named instance with the AP client, a QUIC provider and a vault."""

    def __init__(self, private, host, port, vault):
        self.name = "vt" + secrets.token_hex(3)
        self.private, self.host, self.port, self.vault = private, host, port, vault
        self.live = False
        self.root = None
        self.client = "_build/apps/gardenap.g.bin"

    def boot(self):
        cells = ["offscreen=1", "service=0", "gateway=0", "source=1", "quic=2", "quic_client=3", "peer=3", "vault=4"]
        binaries = ["_build/apps/gateway.bin", "_build/apps/source.bin", "_build/apps/quicprovider.g.bin",
                    self.client, self.vault]
        # VZ releases a killed VM's disk attachment asynchronously.
        for attempt in range(12):
            r = pong.garden("boot", self.name, *cells, *binaries, check=False)
            if r.returncode == 0:
                break
            if attempt == 11 or "attachment" not in r.stdout + r.stderr:
                raise RuntimeError(f"boot {self.name}: {r.stdout}{r.stderr}")
            time.sleep(.5)
        self.live = True

    def halt(self):
        pong.garden("halt", self.name)
        self.live = False

    def cut(self):
        """The power cut: the VM's process ends with no word to the guest."""
        pid = int((BUILD / (self.name + ".pid")).read_text())
        os.kill(pid, signal.SIGKILL)
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                break
            time.sleep(.02)
        self.live = False

    def tool(self):
        return ["node", "host/macos/profile.mjs", BUILD / (self.name + ".account"), self.host, self.port,
                "garden.test", self.private / "tls.crt", self.private / "device.secret"]

    def profile(self, actor=None, key=None, outcome=b"Garden AP enrolled", wait=True):
        """Unlock the vault, and enroll actor with key's account key when one is named."""
        command = self.tool()
        if actor:
            command += [(self.private / (actor + ".id")).read_text(), self.private / ((key or actor) + ".seed"),
                        actor + "@example.invalid"]
        seen = adapter.count_log(self.name, outcome)
        subprocess.run(command, cwd=pong.REPO, check=True, timeout=25)
        if actor and wait:
            adapter.wait_log(self.name, outcome, count=seen + 1)
        adapter.wait_log(self.name, b"Garden AP profile unlocked")

    def enrolling(self, actor):
        """Enroll as profile.mjs does, and say when the AP cell's record left this process.

        The vault is open already. A power cut is timed from that moment."""
        key = bytes.fromhex((self.private / (actor + ".seed")).read_text())
        slot = 0
        with socket.socket(socket.AF_UNIX) as vault:
            vault.settimeout(10)
            vault.connect(str(BUILD / (self.name + ".vault")))
            for candidate in (1, 2):
                name = f"account-key.{candidate}".encode()
                tag = secrets.token_bytes(4)
                body = bytes([len(name)]) + name + key
                vault.sendall((5 + len(body)).to_bytes(2, "big") + bytes([2]) + tag + body)
                answer = b""
                while len(answer) < 8:
                    answer += vault.recv(8 - len(answer))
                assert answer[:3] == bytes([0, 6, 2]) and answer[4:] == tag, answer.hex()
                if answer[3] == 0:
                    slot = candidate
                    break
                assert answer[3] == 3, f"the vault refused the deposit: {answer[3]}"
        assert slot, "both account key slots are in use"
        ca = ssl.PEM_cert_to_DER_cert((self.private / "tls.crt").read_text())
        tls = b"garden.test"
        record = (bytes([5]) + socket.inet_aton(self.host) + int(self.port).to_bytes(2, "big") + bytes([len(tls)])
                  + len(ca).to_bytes(2, "big") + tls + ca + bytes([slot])
                  + bytes.fromhex((self.private / (actor + ".id")).read_text()) + (actor + "@example.invalid").encode() + bytes(4))
        with socket.socket(socket.AF_UNIX) as account:
            account.connect(str(BUILD / (self.name + ".account")))
            account.sendall(len(record).to_bytes(2, "big") + record)
            return time.monotonic()

    def author(self):
        pong.src(self.name, "open", "main", "edit")
        pong.src(self.name, "put", "edit", "local", text="fn main = exit 19")
        pong.src(self.name, "commit", "edit", "A local edit")
        self.root = pong.src(self.name, "hash", "main", "local.main").split()[0]
        assert "installed locally" in pong.src(self.name, "add", self.root)

    def joined(self):
        """Publish, and say which account the relay admitted for it.

        A cold sign-in needs the signing seed and the account key the
        identity names: a join is a credential that is whole."""
        routes = self.private / "routes"
        before = len(routes.read_text().splitlines()) if routes.exists() else 0
        count = adapter.count_log(self.name, b"Garden AP joined")
        pong.src(self.name, "publish", self.root)
        adapter.wait_log(self.name, b"Garden AP joined", seconds=30, count=count + 1)
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            lines = routes.read_text().splitlines()[before:]
            if lines:
                return lines[-1].split()[0]
            time.sleep(.03)
        raise RuntimeError("the relay recorded no route for the join")

    def reopen(self):
        self.boot()
        self.profile()
        return self.joined()


def run(host, cuts):
    os.umask(0o077)
    private = Path(tempfile.mkdtemp(prefix="garden-vault-"))
    keys = {}
    for actor in ("alice", "bob"):
        keys[actor] = secrets.token_bytes(16)
        (private / (actor + ".seed")).write_text(keys[actor].hex())
        (private / (actor + ".id")).write_text(secrets.token_hex(16))
    subprocess.run([os.environ.get("OPENSSL", "openssl"), "req", "-x509", "-newkey", "ed25519", "-nodes",
                    "-days", "1", "-subj", "/CN=garden.test", "-addext", "subjectAltName=DNS:garden.test",
                    "-keyout", private / "tls.key", "-out", private / "tls.crt"], check=True,
                   stderr=subprocess.DEVNULL)
    linked = signing_functions("sys.ap.main")
    assert not linked, f"the AP client links signing code: {linked}"
    assert "sys.vault.sign.signature" in signing_functions("sys.vault.main"), "the check finds no signer in the vault either"
    print("The AP client reaches no signing, curve or SHA-512 function; the vault does", flush=True)
    relay, port = adapter.start_relay(private, host, "0")
    g = Garden(private, host, port, "_build/apps/vault.g.bin")
    ending = Garden(private, host, port, "_build/tests/vaultend.g.bin")
    spoiled = Garden(private, host, port, "_build/apps/vault.g.bin")
    # A compartment goes by its client's path: the stand-in and the AP client take turns at one.
    spoiled.client = "_build/" + spoiled.name + ".client.bin"
    hold = private / "hold-email"

    def held():
        deadline = time.monotonic() + 15
        while not (private / "hold-email.seen").exists():
            if time.monotonic() > deadline:
                raise RuntimeError("the relay did not receive the proof")
            time.sleep(.01)
        (private / "hold-email.seen").unlink()

    try:
        g.boot()
        g.profile("alice")
        g.author()
        assert g.joined() == "alice"
        # Bob's address with Alice's key: the relay refuses the proof.
        g.profile("bob", key="alice", outcome=b"Garden AP enrollment refused")
        assert g.joined() == "alice"
        g.halt()
        assert g.reopen() == "alice"
        print("A refused sign-in left the earlier credential in use, across a reboot too", flush=True)

        hold.touch()
        g.profile("bob", wait=False)
        held()
        g.cut()
        hold.unlink()
        assert g.reopen() == "alice"
        print("A power cut before the confirming put left the earlier credential, whole", flush=True)

        g.profile("bob")
        g.cut()
        assert g.reopen() == "bob"
        print("A power cut after the confirming put left the new credential, whole", flush=True)

        # An enrollment's put lands some 20 to 40 ms after its record is sent.
        current = "bob"
        outcomes = []
        for delay in cuts:
            other = "alice" if current == "bob" else "bob"
            sent = g.enrolling(other)
            while time.monotonic() < sent + delay:
                pass
            g.cut()
            found = g.reopen()
            assert found in (current, other), found
            outcomes.append(f"{delay * 1000:g} ms {'new' if found == other else 'old'}")
            current = found
        print("Power cuts after an enrollment's record: " + ", ".join(outcomes) + "; each credential whole",
              flush=True)
        # The next enrollment finds a free key slot: nothing of the cut attempts stayed.
        other = "alice" if current == "bob" else "bob"
        g.profile(other)
        assert g.joined() == other
        g.halt()
        image = BUILD / (g.name + ".store.img")
        needles = {b"exit 19": "the control"}
        for actor, key in keys.items():
            needles[key] = actor + "'s account key"
            needles[key.hex().encode()] = actor + "'s account key in hex"
            needles[(actor + "@example.invalid").encode()] = actor + "'s email"
        found = scan(image, list(needles))
        assert b"exit 19" in found, "the scan did not find the source text it must"
        leaked = [needles[n] for n in found if n != b"exit 19"]
        assert not leaked, f"{image} holds {leaked}"
        print(f"{image.name} holds neither account key nor email", flush=True)

        ending.boot()
        ending.profile("alice")
        ending.author()
        assert ending.joined() == "alice"
        with socket.socket(socket.AF_UNIX) as port9:
            port9.connect(str(BUILD / (ending.name + ".vault")))
            port9.sendall(bytes([0, 5, 255, 0, 0, 0, 0]))
        adapter.wait_log(ending.name, b"vaultend: ended on its unlock source's word")
        adapter.wait_log(ending.name, b"was the vault: its items stay sealed until the next boot")
        cells = pong.garden("cells", ending.name).stdout
        assert "gardenap" in cells and "vaultend" not in cells, cells
        assert ending.joined() == "alice"  # its resume token still admits it
        ending.halt()
        assert ending.reopen() == "alice"
        ending.halt()
        print("The vault's cell ended while the AP client ran on; the next boot found every item", flush=True)

        # The device secret's file is the one the enrollments above made.
        shutil.copy(BUILD / "tests/spoil.g.bin", pong.REPO / spoiled.client)
        spoiled.boot()
        subprocess.run(spoiled.tool(), cwd=pong.REPO, check=True, timeout=25)
        adapter.wait_log(spoiled.name, b"spoil: the identity does not read")
        spoiled.halt()
        shutil.copy(BUILD / "apps/gardenap.g.bin", pong.REPO / spoiled.client)
        spoiled.boot()
        # Both key names are taken. The boot's first record has the AP client forget them.
        subprocess.run(spoiled.tool(), cwd=pong.REPO, check=True, timeout=25)
        adapter.wait_log(spoiled.name, b"Garden AP profile locked")
        spoiled.profile("alice")
        spoiled.author()
        assert spoiled.joined() == "alice"
        spoiled.halt()
        assert spoiled.reopen() == "alice"
        spoiled.halt()
        print("An enrollment replaced an identity that did not read, beside two keys it did not name", flush=True)
    finally:
        relay.terminate()
        relay.wait(timeout=5)
        for garden in (g, ending, spoiled):
            if garden.live:
                pong.garden("halt", garden.name, check=False)
        (pong.REPO / spoiled.client).unlink(missing_ok=True)
        print("VM consoles", BUILD / (g.name + ".console"), BUILD / (ending.name + ".console"), flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True, help="Mac IPv4 address reachable through VZ NAT")
    parser.add_argument("--cuts", default="10,16,22,28,34,40,50",
                        help="milliseconds between an enrollment's record and each further power cut")
    args = parser.parse_args()
    run(args.host, [float(ms) / 1000 for ms in args.cuts.split(",") if ms])
