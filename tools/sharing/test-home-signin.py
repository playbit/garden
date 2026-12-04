#!/usr/bin/env python3
"""Exercise the Home dialog over a private guest Channel and a local QUIC relay."""
import argparse
import hashlib
from home_clipboard import Clipboard
import importlib.util
import os
from pathlib import Path
import re
import secrets
import socket
import subprocess
import tempfile
import time

spec = importlib.util.spec_from_file_location("adapter", Path(__file__).with_name("test-ap.py"))
adapter = importlib.util.module_from_spec(spec)
spec.loader.exec_module(adapter)
pong = adapter.pong

def run(host, native, dual):
    os.umask(0o077)
    # Short: the instance's sockets are paths, and a worktree's _build is deep.
    name = "hs" + secrets.token_hex(4)
    private = Path(tempfile.mkdtemp(prefix="garden-home-signin-"))
    clipboard = Clipboard(pong.BUILD, native)
    pong.CLI = clipboard.cli
    relay = None
    live = False
    alphabet = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"
    keys = {}
    for actor in ("alice", "bob"):
        if dual and actor == "bob":
            subprocess.run(["node", pong.REPO / "ap/testdata/account-proof-v1.mjs", private, actor], check=True)
            keys[actor] = (private / (actor + ".seed")).read_text().strip()
            continue
        seed = secrets.token_bytes(16)
        value = int.from_bytes(seed, "big")
        digits = ""
        for _ in range(22):
            value, digit = divmod(value, 58)
            digits = alphabet[digit] + digits
        keys[actor] = "a" + digits
        (private / (actor + ".seed")).write_text(seed.hex())
        (private / (actor + ".id")).write_text(secrets.token_hex(16))
    unlock = private / "profile.unlock"
    unlock.write_bytes(secrets.token_bytes(32))
    subprocess.run([os.environ.get("OPENSSL", "/opt/homebrew/opt/openssl@3/bin/openssl"), "req", "-x509",
                    "-newkey", "ed25519", "-nodes", "-days", "1", "-subj", "/CN=garden.test",
                    "-addext", "subjectAltName=DNS:garden.test", "-keyout", private / "tls.key",
                    "-out", private / "tls.crt"], check=True)

    def cli(op, *args):
        return pong.garden(op, name, *args).stdout

    staged = None
    discovery = None

    def boot(opens=True, vault_exit=False):
        """Boot, give the vault the device secret and the AP cell the relay.

        A secret that does not open the vault leaves it locked: the tool
        exits 2, the AP cell says so, and Home opens signed out."""
        nonlocal live
        if staged:
            cli("boot", *clipboard.options, "service=0", "system=" + staged)
        else:
            # Production gives the AP both blob and selected-store channels.
            # Keep them live during the dual proof and concurrent profile reload.
            storage = dual and not vault_exit
            cli("boot", *clipboard.options, "service=0", "home=0", "gateway=1", "source=2", "gpu=3",
                "quic=4", "quic_client=5", "peer=5", "clipboard=6", "vault=7",
                *(["fs=8", "replicator=9"] if storage else []), *["_build/apps/" + f + ".bin" for f in
                ("home.g", "gateway", "source", "gpu", "quicprovider.g", "gardenap.g", "clipboard.g")],
                "_build/tests/vaultend.g.bin" if vault_exit else "_build/apps/vault.g.bin",
                *(["_build/apps/fs.g.bin", "_build/apps/replicator.bin"] if storage else []))
        live = True
        with socket.socket(socket.AF_UNIX) as raw:
            raw.connect(str(pong.BUILD / (name + ".peer.sock")))
            ports = f"{port},{discovery.getsockname()[1]}" if discovery else port
            status = subprocess.run(["node", "host/macos/profile.mjs", pong.BUILD / (name + ".account"),
                                     host, ports, "garden.test", private / "tls.crt", unlock]).returncode
            if status != (0 if opens else 2):
                raise RuntimeError(f"profile.mjs exited {status}")
            adapter.wait_log(name, b"Garden AP profile unlocked" if opens else b"Garden AP profile locked")

    def halt():
        nonlocal live
        cli("halt")
        live = False

    def tree():
        s = cli("tree")
        if any(key in s for key in keys.values()):
            raise RuntimeError("account key in scene")
        return s

    def label(text, last=False, timeout=18, starts=False):
        """Where Home drew this text, or a line that starts with it."""
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            matches = re.findall(r'text at -?\d+,-?\d+.* visible (\d+),(\d+) .* "' + re.escape(text) + ('' if starts else '"'), tree())
            if matches:
                return tuple(map(int, matches[-1 if last else 0]))
            time.sleep(.08)
        failure = private / "last-tree.txt"
        failure.write_text(tree())
        raise RuntimeError(f"Home did not draw the expected label; tree in {failure}")

    def click(text, last=False):
        x, y = label(text, last)
        cli("input", f"move {x+3} {y+4}", "down left", "up left")
        time.sleep(.1)

    def key(code):
        cli("input", f"key {code} down", f"key {code} up")

    def paste(text=None):
        if text is None:
            cli("input", "key 125 down", "key 47 down", "key 47 up", "key 125 up")
        else:
            clipboard.paste(name, text)
        time.sleep(.12)

    def form(actor, key_owner=None):
        click("Sign in")
        label("Email")
        paste(actor + "@example.invalid")
        label(actor + "@example.invalid")
        key(15)
        entered = keys[key_owner or actor]
        paste(entered)
        label("*" * len(entered))

    def local():
        assert root == pong.src(name, "hash", "main", "local.main").split()[0]
        assert pong.src(name, "status", root).startswith("installed")

    try:
        relay, port = adapter.start_relay(private, host, "0")
        boot()
        pong.src(name, "open", "main", "edit")
        pong.src(name, "put", "edit", "local", text="fn main = exit 19")
        pong.src(name, "commit", "edit", "My local edit")
        root = pong.src(name, "hash", "main", "local.main").split()[0]
        assert "installed locally" in pong.src(name, "add", root)
        label("Sign in")
        paste()  # a Command-V outside an account field never requests the clipboard
        saved_root = re.search(r"staged the root ([0-9a-f]{64})", cli("stage", "sv=_build/sv",
            "init=_build/apps/init.bin", "gateway=_build/apps/gateway.bin",
            "source=_build/apps/source.bin", "gpu=_build/apps/gpu.bin", "home=_build/apps/home.g.bin",
            "quic=_build/apps/quicprovider.g.bin", "gardenap=_build/apps/gardenap.g.bin", "clipboard=_build/apps/clipboard.g.bin",
            "vault=_build/apps/vault.g.bin", *(["fs=_build/apps/fs.g.bin",
            "replicator=_build/apps/replicator.bin"] if dual else []))).group(1)
        cli("shot", "-f", str(private / "signed-out.png"))
        click("Sign in")
        label("Email")
        cli("shot", "-f", str(private / "dialog.png"))
        click("Cancel")
        local()
        form("alice")
        (private / "hold-email").touch()
        key(28)
        deadline = time.monotonic() + 15
        while not (private / "hold-email.seen").exists():
            if time.monotonic() > deadline: raise RuntimeError("fixture did not receive the proof")
            time.sleep(.05)
        key(1)
        (private / "hold-email").unlink()
        time.sleep(.4)
        assert '"alice"' not in tree()
        halt()
        if dual:
            # An unanswered UDP Initial keeps real blob discovery in flight.
            discovery = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            discovery.bind((host, 0))
        boot()
        label("Sign in")
        local()
        print("Cancel before submission and during verification preserved the local pin across reboot", flush=True)
        form("unknown", "alice")
        key(28)
        label("Email or account key was refused.")
        click("Cancel")
        retired = private / ((private / "alice.id").read_text() + ".retired")
        retired.touch()
        form("alice")
        key(28)
        label("Email or account key was refused.")
        click("Cancel")
        retired.unlink()
        form("alice", "bob")
        key(28)
        label("Email or account key was refused.")
        paste(keys["alice"])
        label("*" * 23)
        # A profile record while the relay holds the proof has the AP client
        # read the vault again. The attempt's key must still be there after.
        (private / "hold-email.seen").unlink(missing_ok=True)
        (private / "hold-email").touch()
        key(28)
        deadline = time.monotonic() + 15
        while not (private / "hold-email.seen").exists():
            if time.monotonic() > deadline: raise RuntimeError("fixture did not receive the proof")
            time.sleep(.05)
        if discovery:
            discovery.setblocking(False)
            try:
                while discovery.recv(65535):
                    pass
            except BlockingIOError:
                pass
            with socket.socket(socket.AF_UNIX) as port8:
                port8.connect(str(pong.BUILD / (name + ".account")))
                port8.sendall(bytes([0, 5, 2]) + socket.inet_aton(host))
            discovery.settimeout(5)
            assert len(discovery.recv(65535)) >= 1200
        subprocess.run(["node", "host/macos/profile.mjs", pong.BUILD / (name + ".account"),
                        host, port, "garden.test", private / "tls.crt", unlock], check=True, timeout=25)
        time.sleep(.5)
        (private / "hold-email").unlink()
        label("alice")
        if discovery:
            discovery.close()
            discovery = None
            print("Full AP grants admitted Home during discovery and profile reload", flush=True)
        capture = private / "capture"
        source_join = "10" + hashlib.sha256(b"garden.ap.source.topic.v1\0" + bytes.fromhex(root)).hexdigest()
        assert source_join not in capture.read_text().splitlines()
        if not dual:
            assert capture.stat().st_size == 0
        cli("shot", "-f", str(private / "signed-in.png"))
        print("Wrong key refused. Corrected key admitted with no source topic join, a profile record during its verification notwithstanding", flush=True)
        halt()
        boot()
        label("alice")
        halt()
        staged = saved_root
        boot()
        label("alice")
        print("The staged root retained the account enrolled on a direct boot", flush=True)
        pong.src(name, "publish", root)
        adapter.wait_log(name, b"Garden AP joined")
        relay.terminate()
        relay.wait(timeout=5)
        relay = None
        local()
        assert "exited with 19" in cli("run", "-w", "5", root)
        halt()
        boot()
        label("alice")
        local()
        assert "exited with 19" in cli("run", "-w", "5", root)
        click("alice")
        click("Sign out")
        label("Sign in")
        halt()
        boot()
        label("Sign in")
        local()
        print("Network loss, sign-out and reboot preserved the source and installed program", flush=True)
        form("bob")
        key(28)
        label("Sign-in service is unreachable.", timeout=45)
        relay, port = adapter.start_relay(private, host, port)
        click("Account key")
        paste(keys["bob"])
        key(28)
        label("bob")
        local()
        print("Second account admitted after reconnect in the same Home", flush=True)
        # Warm this profile, then sign out while its next connection waits for TLS.
        routes = private / "routes"
        before = capture.read_text().splitlines().count(source_join)
        pong.src(name, "publish", root)
        deadline = time.monotonic() + 12
        while capture.read_text().splitlines().count(source_join) == before:
            if time.monotonic() >= deadline:
                raise RuntimeError("Bob did not join before the sign-out test")
            time.sleep(.03)
        click("bob")
        gate = private / "hold-handshake"
        gate.touch()
        pong.src(name, "publish", root)
        deadline = time.monotonic() + 12
        while not (private / "hold-handshake.seen").exists():
            if time.monotonic() >= deadline:
                raise RuntimeError("warm handshake did not reach the fixture")
            time.sleep(.03)
        click("Sign out")
        label("Sign in")
        previous = routes.read_bytes()
        gate.unlink()
        deadline = time.monotonic() + 10
        while not (private / "hold-handshake.closed").exists():
            if time.monotonic() >= deadline:
                raise RuntimeError("old-account handshake did not retire")
            time.sleep(.03)
        assert routes.read_bytes() == previous, "old account joined after sign-out"
        print("Sign-out retired a pending warm reconnect without publishing presence", flush=True)
        form("bob")
        key(28)
        label("bob")
        # Another device secret does not open the vault. Home opens signed
        # out and asks before a reset. Until one, the first secret still
        # opens what the vault kept.
        saved_unlock = unlock.read_bytes()
        replacement = secrets.token_bytes(32)
        halt()
        unlock.write_bytes(replacement)
        boot(opens=False)
        label("Sign in")
        form("alice")
        key(28)
        label("This Garden cannot open its vault.", starts=True)
        cli("shot", "-f", str(private / "locked.png"))
        key(28)  # Enter never resets
        time.sleep(.3)
        label("This Garden cannot open its vault.", starts=True)
        click("Cancel")
        halt()
        unlock.write_bytes(saved_unlock)
        boot()
        label("bob")
        print("A wrong device secret left the vault locked; the right one found the earlier credential", flush=True)
        halt()
        unlock.write_bytes(replacement)
        boot(opens=False)
        click("Sign in")
        paste("xÁlïλce@example.invalid")
        key(102)  # Home, Delete x, move past Á, l and ï, Delete λ
        key(111)
        for _ in range(3): key(106)
        key(111)
        key(15)
        paste(keys["alice"])
        key(28)
        label("This Garden cannot open its vault.", starts=True)
        click("Reset vault")
        label("alice")
        local()
        halt()
        boot()
        label("alice")
        local()
        print("Staged root admitted a UTF-8 email; a reset the person asked for made a new vault, and the sign-in followed", flush=True)
        console = (pong.BUILD / (name + ".console")).read_bytes()
        assert not any(key.encode() in console for key in keys.values())
        halt()
        boot()
        label("alice")
        click("Add by hash...")
        paste()  # an injected shortcut in the field cannot read the native clipboard
        console = (pong.BUILD / (name + ".console")).read_bytes()
        assert re.search(rb"vport[0-9]+p6: the peer port", console)
        assert re.search(rb"vport[0-9]+p9: the vault port", console)
        print("Stored root received its profile on the account port and its device secret on the vault port", flush=True)
        assert not any(key.encode() in console for key in keys.values())
        halt()
        # Give the fixture its own stable role label and disk across both boots.
        staged = None
        name = "hf" + secrets.token_hex(4)
        boot(vault_exit=True)
        form("alice")
        key(28)
        label("alice")
        with socket.socket(socket.AF_UNIX) as port9:
            port9.connect(str(pong.BUILD / (name + ".vault")))
            port9.sendall(bytes([0, 5, 255, 0, 0, 0, 0]))
        adapter.wait_log(name, b"vaultend: ended on its unlock source's word")
        click("alice")
        click("Sign out")
        label("Reopen Garden to check your", starts=True)
        assert '"Sign in"' not in tree()
        cli("shot", "-f", str(private / "unconfirmed-sign-out.png"))
        halt()
        boot(vault_exit=True)
        label("alice")
        print("Home reported an unconfirmed sign-out; the same disk reopened as Alice", flush=True)
        print("Synthetic screenshots:", private, flush=True)
    finally:
        if discovery:
            discovery.close()
        clipboard.close()
        if live: pong.garden("halt", name, check=False)
        if relay:
            relay.terminate()
            relay.wait(timeout=5)

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True)
    parser.add_argument("--native-clipboard", action="store_true", help="use an unlocked Mac window and a named AppKit pasteboard")
    parser.add_argument("--dual", action="store_true", help="use a recovered dual credential for Bob and a classical key for Alice")
    args = parser.parse_args()
    run(args.host, args.native_clipboard, args.dual)
