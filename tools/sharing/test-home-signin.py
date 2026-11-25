#!/usr/bin/env python3
"""Exercise the Home dialog over a private guest Channel and a local QUIC relay."""
import argparse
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

def run(host):
    os.umask(0o077)
    name = "homeauth" + secrets.token_hex(4)
    private = Path(tempfile.mkdtemp(prefix="garden-home-signin-"))
    relay = None
    live = False
    alphabet = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"
    keys = {}
    for actor in ("alice", "bob"):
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
    subprocess.run(["go", "-C", "ap", "test", "-c", "-o", "../_build/adapter-relay", "."], check=True)
    subprocess.run([os.environ.get("OPENSSL", "/opt/homebrew/opt/openssl@3/bin/openssl"), "req", "-x509",
                    "-newkey", "ed25519", "-nodes", "-days", "1", "-subj", "/CN=garden.test",
                    "-addext", "subjectAltName=DNS:garden.test", "-keyout", private / "tls.key",
                    "-out", private / "tls.crt"], check=True)

    def cli(op, *args):
        return pong.garden(op, name, *args).stdout

    staged = None

    def boot(windowed=False):
        nonlocal live
        if staged:
            cli("boot", "background=1" if windowed else "offscreen=1", "service=0", "system=" + staged)
        else:
            cli("boot", "offscreen=1", "service=0", "compositor=0", "gateway=1", "source=2", "home=3", "gpu=4",
                "quic=5", "quic_client=6", "peer=6", *["_build/apps/" + f + ".bin" for f in
                ("compositor.g", "gateway", "source", "home.g", "gpu", "quicprovider.g", "gardenap.g")])
        live = True
        with socket.socket(socket.AF_UNIX) as raw:
            if windowed:
                raw.connect(str(pong.BUILD / (name + ".peer.sock")))
            subprocess.run(["node", "host/macos/profile.mjs", pong.BUILD / (name + ".account"),
                            host, port, "garden.test", private / "tls.crt", unlock], check=True)
            adapter.wait_log(name, b"Garden AP profile unlocked")

    def halt():
        nonlocal live
        cli("halt")
        live = False

    def tree():
        s = cli("tree")
        if any(key in s for key in keys.values()):
            raise RuntimeError("account key in scene")
        return s

    def label(text, last=False, timeout=18):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            matches = re.findall(r'text at (\d+),(\d+).* visible .* "' + re.escape(text) + '"', tree())
            if matches:
                return tuple(map(int, matches[-1 if last else 0]))
            time.sleep(.08)
        raise RuntimeError("Home did not draw " + text)

    def click(text, last=False):
        x, y = label(text, last)
        cli("input", f"move {x+3} {y+4}", "down left", "up left")
        time.sleep(.1)

    def key(code):
        cli("input", f"key {code} down", f"key {code} up")

    def paste(text=None):
        # Only the focused guest field can request this physical shortcut.
        with socket.socket(socket.AF_UNIX) as s:
            s.connect(str(pong.BUILD / (name + ".account")))
            s.settimeout(2 if text is not None else .3)
            cli("input", "key 125 down", "key 47 down", "key 47 up", "key 125 up")
            try:
                request = s.recv(8, socket.MSG_WAITALL)
            except socket.timeout:
                if text is None: return
                raise
            assert text is not None and len(request) == 8
            data = b'\x03' + request + text.encode()
            s.sendall(len(data).to_bytes(2, "big") + data)
        time.sleep(.12)

    def form(actor, key_owner=None):
        click("Sign in")
        label("Email")
        paste(actor + "@example.invalid")
        label(actor + "@example.invalid")
        key(15)
        paste(keys[key_owner or actor])
        label("*" * 23)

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
        staged = re.search(r"staged the root ([0-9a-f]{64})", cli("stage", "sv=_build/sv",
            "init=_build/apps/init.bin", "compositor=_build/apps/compositor.g.bin", "gateway=_build/apps/gateway.bin",
            "source=_build/apps/source.bin", "gpu=_build/apps/gpu.bin", "home=_build/apps/home.g.bin",
            "quic=_build/apps/quicprovider.g.bin", "gardenap=_build/apps/gardenap.g.bin")).group(1)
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
        key(28)
        label("alice")
        assert (private / "capture").stat().st_size == 0
        cli("shot", "-f", str(private / "signed-in.png"))
        print("Wrong key refused. Corrected key admitted with no topic join", flush=True)
        halt()
        boot()
        label("alice")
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
        saved_unlock = unlock.read_bytes()
        replacement = secrets.token_bytes(32)
        halt()
        unlock.write_bytes(replacement)
        boot()
        label("Sign in")
        form("alice", "bob")
        key(28)
        label("Email or account key was refused.")
        click("Cancel")
        halt()
        unlock.write_bytes(saved_unlock)
        boot()
        label("bob")  # a canceled or refused recovery preserved the old ciphertext
        halt()
        unlock.write_bytes(replacement)
        boot()
        click("Sign in")
        paste("xÁlïλce@example.invalid")
        key(102)  # Home, Delete x, move past Á, l and ï, Delete λ
        key(111)
        for _ in range(3): key(106)
        key(111)
        key(15)
        paste(keys["alice"])
        key(28)
        label("alice")
        local()
        halt()
        boot()
        label("alice")
        local()
        print("Staged root admitted a UTF-8 email; confirmed recovery alone replaced the previous credential", flush=True)
        console = (pong.BUILD / (name + ".console")).read_bytes()
        assert not any(key.encode() in console for key in keys.values())
        halt()
        boot(windowed=True)
        label("alice")
        click("Add by hash...")
        paste()  # an injected shortcut in the field cannot read the native clipboard
        console = (pong.BUILD / (name + ".console")).read_bytes()
        assert re.search(rb"vport[0-9]+p6: the peer port", console)
        print("Windowed stored root received its profile on the dedicated account port", flush=True)
        assert not any(key.encode() in console for key in keys.values())
        print("Synthetic screenshots:", private, flush=True)
    finally:
        if live: pong.garden("halt", name, check=False)
        if relay:
            relay.terminate()
            relay.wait(timeout=5)

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True)
    run(parser.parse_args().host)
