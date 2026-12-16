#!/usr/bin/env python3
"""Exercise Clicker sharing in two disposable Home profiles using the guest compiler and test AP."""
import argparse
from home_clipboard import Clipboard
from contextlib import contextmanager
import importlib.util
import os
from pathlib import Path
import re
import secrets
import signal
import shutil
import struct
import subprocess
import tempfile
import time

spec = importlib.util.spec_from_file_location("adapter", Path(__file__).with_name("test-ap.py"))
adapter = importlib.util.module_from_spec(spec)
spec.loader.exec_module(adapter)
pong = adapter.pong
ALPHABET = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"


def base58(data):
    number = int.from_bytes(data, "big")
    digits = ""
    while number:
        number, digit = divmod(number, 58)
        digits = ALPHABET[digit] + digits
    return "1" * (len(data) - len(data.lstrip(b"\0"))) + digits


def run(host, native, first_action):
    os.umask(0o077)
    tag = secrets.token_hex(3)
    # Short: an instance's sockets are paths, and a worktree's _build is deep.
    author, friend = "sha" + tag, "shf" + tag
    private = Path(tempfile.mkdtemp(prefix="garden-home-share-"))
    clipboard = Clipboard(pong.BUILD, native)
    pong.CLI = clipboard.cli
    live = []
    relay = None

    def cli(instance, op, *args):
        return pong.garden(op, instance, *args).stdout

    def boot(instance, online):
        roles = ["compositor=0", "gateway=1", "source=2", "home=3", "gpu=4"]
        cells = ["compositor.g", "gateway.g", "source", "home.g", "gpu.g"]
        if online:
            mac = bytes.fromhex("024a" + tag + ("01" if instance == author else "02"))
            roles += ["quic=5", "gardenap=6", "apsetup=1", "vault=7", "mac=" + mac.hex(":")]
            cells += ["quicprovider.g", "gardenap.g", "vault.g"]
        roles += [f"clipboard={len(cells)}"]
        cells += ["clipboard.g"]
        live.append(instance)
        cli(instance, "boot", *clipboard.options, *roles, *[f"_build/apps/{cell}.bin" for cell in cells])

    def halt(instance):
        cli(instance, "halt")
        live.remove(instance)

    @contextmanager
    def paused_runner():
        # Hold RUN_ASKED at the recipient's agent while Home stays interactive.
        parent = (pong.BUILD / (friend + ".pid")).read_text().strip()
        pid = int(subprocess.check_output(["pgrep", "-P", parent, "-f", f"/garden agent -n {friend}$"]))
        os.kill(pid, signal.SIGSTOP)
        try:
            yield
        finally:
            os.kill(pid, signal.SIGCONT)

    def profile(instance, actor):
        args = ["node", "host/macos/profile.mjs", pong.BUILD / (instance + ".sock"),
                host, port, "garden.test", private / "tls.crt", private / (actor + ".unlock")]
        subprocess.run(args, check=True)
        adapter.wait_log(instance, b"Garden AP profile unlocked")

    def find(instance, pattern, timeout=20):
        end = time.monotonic() + timeout
        while time.monotonic() < end:
            snapshot = pong.garden("tree", instance, check=False)
            # The compositor can present during all three snapshot attempts.
            if snapshot.returncode and "Bedrock refused: -5" not in snapshot.stderr:
                raise RuntimeError(snapshot.stderr)
            matches = re.findall(pattern, snapshot.stdout) if snapshot.returncode == 0 else []
            if matches:
                x, y, w, h = map(float, matches[-1])
                return round(x + w / 2), round(y + h / 2)
            time.sleep(.05)
        failure = private / (instance + "-tree.txt")
        failure.write_text(snapshot.stdout)
        raise RuntimeError(f"{instance}: no visible match for {pattern}; tree in {failure}")

    visible = r' visible (-?[\d.]+),(-?[\d.]+) ([\d.]+)x([\d.]+) color '
    def label(instance, text):
        return find(instance, r'glyph-run at [^\n]*?' + visible + r'\w+ "' + re.escape(text) + '"')

    def dots(instance, count, timeout=20):
        """Wait until Home draws a secret of `count` characters as that many dots (std.ui.latin), none of it said."""
        end = time.monotonic() + timeout
        while time.monotonic() < end:
            snapshot = pong.garden("tree", instance, check=False)
            if snapshot.returncode == 0 and len(re.findall(r"box at \S+ 5x5 [^\n]*radius 2\.5", snapshot.stdout)) == count:
                return
            time.sleep(.05)
        raise RuntimeError(f"{instance}: Home did not draw the secret's {count} dots")

    def click(instance, text):
        x, y = label(instance, text)
        cli(instance, "input", f"move {x} {y}", "down left", "up left")
        time.sleep(.08)

    def paste(instance, value):
        clipboard.paste(instance, value)

    def signin(instance, actor):
        label(instance, "Email")
        paste(instance, actor + "@example.invalid")
        label(instance, actor + "@example.invalid")
        cli(instance, "input", "key 15 down", "key 15 up")
        number = int((private / (actor + ".seed")).read_text(), 16)
        digits = ""
        for _ in range(22):
            number, digit = divmod(number, 58)
            digits = ALPHABET[digit] + digits
        paste(instance, "a" + digits)
        dots(instance, 23)
        click(instance, "Sign in")

    def play(shot):
        x, y = find(friend, r'node/10 box at [^\n]*?' + visible + r'3c002f5b2e352d55', timeout=120)
        cli(friend, "input", f"move {x} {y}")
        time.sleep(.2)
        cli(friend, "input", "down left", "up left")
        find(friend, r'glyph-run at [^\n]*?' + visible + r'\w+ "clicked: 10 at \+\d+ ms"', timeout=3)
        tree = cli(friend, "tree")
        assert f"color {colour.lower()}" in tree
        assert f'"source-{short_hash}"' in tree
        # Hold the clicked frame still for the full-desktop capture.
        cell = re.search(r'cell/(\d+)/node/2 glyph-run [^\n]*"clicked: 10 at ', tree)[1]
        cli(friend, "pause", cell)
        try:
            cli(friend, "shot", "-f", str(private / shot))
        finally:
            cli(friend, "resume", cell)
        print(f"{shot}: rectangle 10 has linear P3 color {colour}", flush=True)

    try:
        for actor in ("alice", "bob"):
            (private / (actor + ".id")).write_text(secrets.token_hex(16))
            (private / (actor + ".seed")).write_text(secrets.token_hex(16))
            (private / (actor + ".unlock")).write_bytes(secrets.token_bytes(32))
        subprocess.run([os.environ.get("OPENSSL", "/opt/homebrew/opt/openssl@3/bin/openssl"), "req",
                        "-x509", "-newkey", "ed25519", "-nodes", "-days", "1", "-subj", "/CN=garden.test",
                        "-addext", "subjectAltName=DNS:garden.test", "-keyout", private / "tls.key",
                        "-out", private / "tls.crt"], check=True)
        relay, port = adapter.start_relay(private, host, "0")
        for instance, actor in ((author, "alice"), (friend, "bob")):
            boot(instance, True)
            profile(instance, actor)
            tree = private / instance
            for file in ("prelude.g", "sys.g", "std.g", "std/scene.g", "std/start.g", "tests/clicker.g"):
                (tree / file).parent.mkdir(parents=True, exist_ok=True)
                shutil.copy(pong.REPO / "src" / file, tree / file)
            pong.src(instance, "import", str(tree))
        original = pong.src(friend, "log", "main")
        rgb = ((192 + secrets.randbelow(64)) / 255, (32 + secrets.randbelow(64)) / 255,
               (96 + secrets.randbelow(80)) / 255)
        colour = f"{int.from_bytes(struct.pack('<4e', *rgb, 1.0), 'little'):016X}"
        pong.src(author, "open", "main", "edit")
        pong.src(author, "put", "edit", "tests.clicker", text=f"const ON u64 = 0x{colour}\n")
        pong.src(author, "commit", "edit", "Change clicked rectangles")
        root = pong.src(author, "hash", "main", "tests.clicker.main").split()[0]
        binary = pong.BUILD / "pins" / root / "program.g.bin"
        assert not binary.exists()
        # The commit notification reloads the browser at the root.
        # Let it finish before selecting a namespace.
        time.sleep(.5)
        click(author, "tests")
        click(author, "clicker")
        # Wait for Clicker's definitions. The branch selector also says "main".
        label(author, "CLICKER")
        click(author, "main")
        click(author, "Share")
        # Move main after the Share click, while its hash is waiting for sign-in.
        label(author, "Email")
        pong.src(author, "open", "main", "later")
        pong.src(author, "put", "later", "tests.clicker", text="const ON u64 = 0x3C00000000000000\n")
        pong.src(author, "commit", "later", "Change the author branch again")
        signin(author, "alice")
        find(author, r'glyph-run at [^\n]*?' + visible + r'\w+ "Hash copied\. Keep Garden online')
        share_hash = base58(bytes.fromhex(root))
        short_hash = share_hash[:6] + "..."
        label(author, share_hash)
        time.sleep(.3)
        frame = cli(author, "tree").splitlines()[0]
        time.sleep(1.6)
        assert frame.startswith("frame ") and cli(author, "tree").splitlines()[0] == frame
        print("Idle Share stayed on " + frame.split(":")[0], flush=True)
        cli(author, "shot", "-f", str(private / "author.png"))
        raw = clipboard.read_hash(author)
        assert raw == share_hash
        # A leading '1' represents a whole zero byte, including in the all-zero hash.
        for data in (bytes(32), bytes(range(32))):
            value = base58(data)
            click(friend, "Add by hash...")
            paste(friend, value)
            label(friend, "Add installs this revision for offline use, then opens it.")
            label(friend, value)
            click(friend, "Cancel")
        explanation = ("Run this revision and fetch data as needed." if first_action == "Run"
                       else "Add installs this revision for offline use, then opens it.")
        for button in ("Cancel", first_action):
            assert pong.src(friend, "status", root).startswith("absent ")
            click(friend, first_action + " by hash...")
            if button == "Cancel":
                for invalid in ("", root, short_hash, "0" + raw[1:], "1" * 33, "2" * 32, "z" * 44):
                    paste(friend, invalid)
                    label(friend, "Enter the full base58 source hash.")
                assert pong.src(friend, "status", root).startswith("absent ")
            paste(friend, raw)
            label(friend, explanation)
            label(friend, raw)
            cli(friend, "shot", "-f", str(private / "confirm.png"))
            click(friend, button)
        signin(friend, "bob")
        play("friend.png")
        status = pong.src(friend, "status", root)
        state = "on-demand" if first_action == "Run" else "installed"
        assert re.match(state + r' [1-9]\d* objects [1-9]\d* bytes', status)
        assert not binary.exists()
        print(f"{root}: {status}", flush=True)
        assert pong.src(friend, "log", "main") == original
        # An Add upgrades an on-demand pin or reuses an existing offline installation.
        deadline = time.monotonic() + 15
        while '"clicked: 10 at ' in cli(friend, "tree"):
            if time.monotonic() >= deadline:
                raise RuntimeError("Clicker did not finish its four-second run")
            time.sleep(.1)
        click(friend, "Source")
        click(friend, "Add by hash...")
        label(friend, "Review")
        if first_action == "Run":
            assert raw not in cli(friend, "tree")
        else:
            label(friend, raw)
        paste(friend, raw)
        label(friend, "tests.clicker.main")
        label(friend, "Add installs this revision for offline use, then opens it.")
        cli(friend, "shot", "-f", str(private / "add-offline.png"))
        # Keep the build pending while the person dismisses it and uses Home again.
        with paused_runner():
            click(friend, "Add")
            label(friend, "Building and opening the program...")
            cli(friend, "shot", "-f", str(private / "building.png"))
            click(friend, "Close")
            click(friend, "Add by hash...")
            # Loading the installed pin moves the dialog's buttons.
            label(friend, "tests.clicker.main")
            click(friend, "Cancel")
        play("added.png")
        assert pong.src(friend, "status", root).startswith("installed ")
        # Retired ordinary-account fixtures make the publisher exhaust admission.
        # Restore it and retry from Home without touching the recipient's pin.
        retired = private / ((private / "alice.id").read_text() + ".retired")
        retired.touch()
        relay.terminate()
        relay.wait(timeout=5)
        relay, port = adapter.start_relay(private, host, port)
        end = time.monotonic() + 90
        while len(retired.read_text().splitlines()) < 3 and time.monotonic() < end:
            time.sleep(.25)
        find(author, r'glyph-run at [^\n]*?' + visible + r'\w+ "Hash copied\. Unable to serve')
        # The first admission can try a saved token and then the account key.
        assert retired.read_text().splitlines() in (["denied"] * 3, ["denied"] * 4)
        retired.unlink()
        click(author, "Retry")
        find(author, r'glyph-run at [^\n]*?' + visible + r'\w+ "Hash copied\. Keep Garden online', timeout=30)
        print("Home reported publisher admission failure and recovered on Retry", flush=True)
        halt(author)
        halt(friend)
        boot(friend, False)
        click(friend, "Add by hash...")
        label(friend, raw)
        assert cli(friend, "tree").count('"tests.clicker.main"') == 1
        with paused_runner():
            click(friend, "tests.clicker.main")
            label(friend, "Building and opening the program...")
            cli(friend, "input", "key 1 down", "key 1 up")
            # The underlying Add button is in the tree even while the
            # dialog still owns input. Wait for Escape to dismiss it.
            deadline = time.monotonic() + 5
            while '"Building and opening the program..."' in cli(friend, "tree"):
                if time.monotonic() >= deadline:
                    raise RuntimeError("Escape did not dismiss the build dialog")
                time.sleep(.05)
            click(friend, "Add by hash...")
            label(friend, "tests.clicker.main")
            click(friend, "Cancel")
        play("offline.png")
        assert pong.src(friend, "log", "main") == original
        print("Synthetic screenshots:", private)
    finally:
        clipboard.close()
        for instance in live:
            pong.garden("halt", instance, check=False)
        if relay:
            relay.terminate()
            relay.wait(timeout=5)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True, help="Mac IPv4 address reachable through VZ NAT")
    parser.add_argument("--native-clipboard", action="store_true", help="use an unlocked Mac window and a named AppKit pasteboard")
    args = parser.parse_args()
    for first_action in ("Run", "Add"):
        run(args.host, args.native_clipboard, first_action)
