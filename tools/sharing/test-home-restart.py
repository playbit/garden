#!/usr/bin/env python3
"""A Home that restarts still reaches the vault, and typing leaves no key on the disk.

Home owns the display and faults on F12. Init restarts it and gives the new
Home a new control Channel to the vault. The AP keeps one account worker,
releases each old binding and reports the account status to its replacement.
After repeated restarts the test types the email and account key and scans
the store image for both."""
import argparse
import importlib.util
import os
from pathlib import Path
import re
import secrets
import subprocess
import tempfile
import time

here = Path(__file__).parent
spec = importlib.util.spec_from_file_location("vault", here / "test-vault.py")
vault = importlib.util.module_from_spec(spec)
spec.loader.exec_module(vault)
adapter, pong, BUILD = vault.adapter, vault.pong, vault.BUILD

# Linux input codes of the US layout (linux/input-event-codes.h).
KEYS = {}
for first, plain, shifted in (
    (2, "1234567890-=", "!@#$%^&*()_+"),
    (16, "qwertyuiop[]", "QWERTYUIOP{}"),
    (30, "asdfghjkl;'`", 'ASDFGHJKL:"~'),
    (43, "\\zxcvbnm,./", "|ZXCVBNM<>?"),
):
    for offset, (lower, upper) in enumerate(zip(plain, shifted)):
        KEYS[lower] = (first + offset, False)
        KEYS[upper] = (first + offset, True)
SHIFT, TAB, ENTER, F12 = 42, 15, 28, 88
RESTARTS = 9


def strokes(text):
    events = []
    for c in text:
        code, shifted = KEYS[c]
        events += ([f"key {SHIFT} down"] if shifted else []) + [f"key {code} down", f"key {code} up"]
        events += [f"key {SHIFT} up"] if shifted else []
    return events


def faulting_home(private):
    """Home with the display owner's fault injector of tests/desktop linked in."""
    subprocess.run(["sh", "-ec", '''
        . ./_build/app.env
        $APP_CC -c tests/desktop/fault.c -o "$1/fault.o"
        tools/build-app.sh --emit "$APP_LANG" src sys.home.main > "$1/home.c"
        $APP_CC -c "$1/home.c" -o "$1/home.o"
        $APP_LD -Wl,--wrap=cell_event_next $APP_OBJS "$1/home.o" "$1/fault.o" -o "$1/home.elf"
        $APP_OBJCOPY -O binary "$1/home.elf" "$1/home.bin"
    ''', "build", str(private)], cwd=pong.REPO, check=True)
    return str((private / "home.bin").relative_to(pong.REPO))


def run(host):
    os.umask(0o077)
    name = "hr" + secrets.token_hex(3)
    private = Path(tempfile.mkdtemp(prefix="garden-home-restart-"))
    work = tempfile.TemporaryDirectory(dir=BUILD, prefix="home-restart-")
    alphabet = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"
    seed = secrets.token_bytes(16)
    value, digits = int.from_bytes(seed, "big"), ""
    for _ in range(22):
        value, digit = divmod(value, 58)
        digits = alphabet[digit] + digits
    typed = "a" + digits
    (private / "alice.seed").write_text(seed.hex())
    (private / "alice.id").write_text(secrets.token_hex(16))
    for file in ("bob.seed", "bob.id"):
        (private / file).write_text(secrets.token_hex(16))
    subprocess.run([os.environ.get("OPENSSL", "openssl"), "req", "-x509", "-newkey", "ed25519", "-nodes",
                    "-days", "1", "-subj", "/CN=garden.test", "-addext", "subjectAltName=DNS:garden.test",
                    "-keyout", private / "tls.key", "-out", private / "tls.crt"], check=True,
                   stderr=subprocess.DEVNULL)
    home = faulting_home(Path(work.name))
    relay, port = adapter.start_relay(private, host, "0")
    live = False

    def cli(op, *words):
        return pong.garden(op, name, *words).stdout

    def boot():
        nonlocal live
        # fs= with Home and the AP client: the line whose grants to the AP client take two messages.
        cli("boot", "offscreen=1", "service=0", "home=0", "gateway=1", "source=2", "gpu=3", "quic=4",
            "gardenap=5", "apsetup=1", "vault=6", "fs=7", home, "_build/apps/gateway.g.bin", "_build/apps/source.bin",
            "_build/apps/gpu.g.bin", "_build/apps/quicprovider.g.bin", "_build/apps/gardenap.g.bin",
            "_build/apps/vault.g.bin", "_build/apps/fs.g.bin")
        live = True
        subprocess.run(["node", "host/macos/profile.mjs", BUILD / (name + ".sock"), host, port, "garden.test",
                        private / "tls.crt", private / "device.secret"], cwd=pong.REPO, check=True, timeout=25)
        adapter.wait_log(name, b"Garden AP profile unlocked")

    def press(events):
        # INPUT_WRITE takes 64 events.
        for i in range(0, len(events), 60):
            cli("input", *events[i:i + 60])

    def label(text, timeout=30):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            tree = cli("tree")
            assert typed not in tree, "account key in the scene"
            found = re.findall(r'(?:text|glyph-run) at (-?[\d.]+),(-?[\d.]+).* visible .* "' + re.escape(text) + '"', tree)
            if found:
                return tuple(round(float(v)) for v in found[0])
            time.sleep(.1)
        raise RuntimeError(f"Home did not draw {text!r}")

    def dots(count, timeout=30):
        """Wait until Home draws a secret of `count` characters as that many dots (std.ui.latin), none of it said."""
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            tree = cli("tree")
            assert typed not in tree, "account key in the scene"
            if len(re.findall(r"box at \S+ 5x5 [^\n]*radius 2\.5", tree)) == count:
                return
            time.sleep(.1)
        raise RuntimeError(f"Home did not draw the secret's {count} dots")

    try:
        (private / "device.secret").write_bytes(secrets.token_bytes(32))
        boot()
        for restart in range(RESTARTS):
            label("Sign in")
            cli("input", f"key {F12} down")
            adapter.wait_log(name, b"home: on screen", seconds=30, count=restart + 2)
        console = (BUILD / (name + ".console")).read_bytes()
        assert console.count(b"vault.g.bin") == 1, "the vault's cell did not outlive Home"
        assert console.count(b"gardenap.g.bin") == 1, "the AP client's cell did not outlive Home"
        x, y = label("Sign in")
        cli("input", f"move {x + 3} {y + 4}", "down left", "up left")
        label("Email")
        press(strokes("alice@example.invalid"))
        label("alice@example.invalid")
        press([f"key {TAB} down", f"key {TAB} up"] + strokes(typed))
        dots(23)
        cli("input", f"key {ENTER} down", f"key {ENTER} up")
        label("alice")
        print("A restarted Home deposited the typed key with the vault and signed in", flush=True)
        cli("halt")
        live = False
        image = BUILD / (name + ".store.img")
        needles = {seed: "the account key", seed.hex().encode(): "the account key in hex",
                   typed.encode(): "the account key as typed", b"alice@example.invalid": "the email"}
        found = vault.scan(image, list(needles) + [b"GRDNSTOR"])
        assert b"GRDNSTOR" in found, "the scan did not find the superblock it must"
        leaked = [needles[n] for n in found if n in needles]
        assert not leaked, f"{image} holds {leaked}"
        console = (BUILD / (name + ".console")).read_bytes()
        assert typed.encode() not in console and seed.hex().encode() not in console
        print(f"{image.name} and the console hold neither the typed key nor the email", flush=True)
        boot()
        label("alice")
        print("The next boot opened signed in", flush=True)
    finally:
        relay.terminate()
        relay.wait(timeout=5)
        if live:
            pong.garden("halt", name, check=False)
        work.cleanup()
        print("VM console", BUILD / (name + ".console"), flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True, help="Mac IPv4 address reachable through VZ NAT")
    run(parser.parse_args().host)
