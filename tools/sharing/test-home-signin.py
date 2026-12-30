#!/usr/bin/env python3
"""Exercise the Home dialog over a private guest Channel and a local QUIC relay."""
import argparse
import hashlib
from home_clipboard import Clipboard
import importlib.util
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import socket
import struct
import sys
import subprocess
import tempfile
import time

spec = importlib.util.spec_from_file_location("adapter", Path(__file__).with_name("test-ap.py"))
adapter = importlib.util.module_from_spec(spec)
spec.loader.exec_module(adapter)
pong = adapter.pong
sys.path.insert(0, str(pong.REPO / "tests"))
from desktop.recovery import select_window, wait, window_menu

BASE58 = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"


# A dot of a secret field (std.ui.latin): Home draws one for each character of an account key that is in view and says none of it.
DOT = re.compile(r"box at \S+ 5x5 [^\n]*radius 2\.5")
# The fewest dots the sign-in dialog's field shows of a secret that is
# wider than it: the field is 246 units, 7 of them its padding at each
# side, and a dot takes 8.
FIT = (246 - 2 * 7) // 8


def valid_account_key(text):
    if len(text) != 23:
        return bool(re.fullmatch(r"47414331(?!0{32})[0-9a-f]{128}", text))
    if text[0] != "a" or any(digit not in BASE58 for digit in text[1:]):
        return False
    value = 0
    for digit in text[1:]:
        value = value * 58 + BASE58.index(digit)
    return value.bit_length() <= 128


def run(host, native, network, public_account, dual):
    os.umask(0o077)
    # Short: the instance's sockets are paths, and a worktree's _build is deep.
    name = "hs" + secrets.token_hex(4)
    private = Path(tempfile.mkdtemp(prefix="garden-home-signin-"))
    clipboard = Clipboard(pong.BUILD, native)
    pong.CLI = clipboard.cli
    relay = None
    live = False
    keys = {}
    for actor in ("alice", "bob"):
        if dual and actor == ("alice" if network else "bob"):
            subprocess.run(["node", pong.REPO / "ap/testdata/account-proof-v1.mjs", private, actor], check=True)
            keys[actor] = (private / (actor + ".seed")).read_text().strip()
            continue
        seed = secrets.token_bytes(16)
        value = int.from_bytes(seed, "big")
        digits = ""
        for _ in range(22):
            value, digit = divmod(value, 58)
            digits = BASE58[digit] + digits
        keys[actor] = "a" + digits
        (private / (actor + ".seed")).write_text(seed.hex())
        (private / (actor + ".id")).write_text(secrets.token_hex(16))
    unlock = private / "profile.unlock"
    unlock.write_bytes(secrets.token_bytes(32))
    if public_account:
        keys["alice"] = public_account["account_key"]
    if network != "public":
        subprocess.run([os.environ.get("OPENSSL", "/opt/homebrew/opt/openssl@3/bin/openssl"), "req", "-x509",
                        "-newkey", "ed25519", "-nodes", "-days", "1", "-subj", "/CN=garden.test",
                        "-addext", "subjectAltName=DNS:garden.test", "-keyout", private / "tls.key",
                        "-out", private / "tls.crt"], check=True)

    def cli(op, *args):
        return pong.garden(op, name, *args).stdout

    staged = None
    vm = None

    checked_first_profile = False

    def boot(opens=True, vault_exit=False, builtin=False, headless=False):
        """Boot, give the vault the device secret and the AP cell the relay.

        A secret that does not open the vault leaves it locked: the tool
        exits 2, the AP cell says so, and Home opens signed out."""
        nonlocal live, vm
        nonlocal checked_first_profile
        roles = ["home=0", "gateway=1", "source=2", "gpu=3", "quic=4", "gardenap=5", "clipboard=6", "vault=7"]
        builtin = builtin or network == "public"
        setup = [] if builtin else ["apsetup=1"]
        roles += setup
        apps = ["_build/apps/" + f + ".bin" for f in
                ("home.g", "gateway.g", "source", "gpu.g", "quicprovider.g", "gardenap.g", "clipboard.g", "vault.g")]
        if network:
            # This image holds eth0 down until the test writes to the control socket.
            store = private / "store.img"
            with store.open("xb") as image:
                image.truncate(2 << 30)
            base = pong.BUILD / name
            line = ["console=hvc0", "share=garden", "driver_async_probe=virtio-pci", *roles, f"first={len(apps)}", "--",
                    *["/garden/" + app for app in [*apps, "_build/apps/init.bin"]]]
            with base.with_suffix(".console").open("xb") as console:
                vm = subprocess.Popen([pong.BUILD / "vzrun", "_build/linux/Image", "_build/offline-network.cpio",
                    " ".join(line), "2048", "4", "share=" + str(pong.REPO), "disk=" + str(store),
                    "agent=" + str(base) + ".sock", "peer=" + str(base) + ".peer.sock",
                    "vault=" + str(base) + ".vault", "network=1", "mac=" + adapter.guest_mac("home" + network),
                    "gpu=1"], stdout=console, stderr=subprocess.STDOUT)
            adapter.wait_log(name, b"is the vault:", seconds=30)
        elif headless:
            cli("boot", "offscreen=1", "service=0", "mac=" + adapter.guest_mac("home"),
                "gateway=0", "source=1", "quic=2", "gardenap=3", "vault=4",
                *[apps[i] for i in (1, 2, 4, 5, 7)])
        elif staged:
            cli("boot", *clipboard.options, "service=0", "mac=" + adapter.guest_mac("home"), *setup, "system=" + staged)
        else:
            if vault_exit:
                apps[-1] = "_build/tests/vault_end.g.bin"
            if dual and not vault_exit:
                roles += ["fs=8", "replicator=9"]
                apps += ["_build/apps/fs.g.bin", "_build/apps/replicator.g.bin"]
            cli("boot", *clipboard.options, "service=0", "mac=" + adapter.guest_mac("home"), *roles, *apps)
        live = True
        if builtin:
            profile = [pong.BUILD / (name + ".vault"), unlock]
        else:
            profile = [pong.BUILD / (name + ".sock"), host, port, "garden.test", private / "tls.crt", unlock]
        if dual and not builtin and not checked_first_profile:
            endpoint = pong.BUILD / (name + ".sock")
            command = ["node", "host/macos/profile.mjs", "--record", endpoint]
            def route(name, origin):
                ca = (private / "tls.crt").read_bytes()
                header = struct.pack("!B4sHBH", 6, socket.inet_aton(host), int(port), len(name), len(ca))
                return header + name + ca + bytes(2) + origin + struct.pack("!HH", len(origin), int(port))

            for record in (bytes([0, 3]) + bytes(16) + b"a@b", route(b"bad..test", b""),
                           route(b"garden.test", b"http://garden.test"), route(b"garden.test", b"https://garden.test/../objects")):
                bad = subprocess.run(command, input=record, capture_output=True, timeout=10)
                assert bad.returncode != 0 and b"AP setup refused" in bad.stderr, bad.stderr
            bad = subprocess.run(["node", "host/macos/profile.mjs", endpoint, host, port, "bad..test",
                                  private / "tls.crt", unlock], capture_output=True, timeout=10)
            assert bad.returncode != 0 and b"usage:" in bad.stderr, bad.stderr
            # Even a complete public profile is opaque inside a test command.
            subprocess.run(command, input=bytes([255, 0]), check=True, timeout=10)
            checked_first_profile = True
        status = subprocess.run(["node", "host/macos/profile.mjs", *profile], timeout=25).returncode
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

    def label(text, last=False, timeout=18, starts=False, menu=False):
        """Where Home drew this text, or a line that starts with it, anywhere or in the menu that is up."""
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            drawn = tree().partition(" surface at ")[2] if menu else tree()
            matches = re.findall(r'glyph-run at \S+.* visible (-?[\d.]+),(-?[\d.]+) .* "' + re.escape(text) + ('' if starts else '"'), drawn)
            if matches:
                return tuple(round(float(v)) for v in matches[-1 if last else 0])
            time.sleep(.08)
        failure = private / "last-tree.txt"
        failure.write_text(tree())
        raise RuntimeError(f"Home did not draw the expected label; tree in {failure}")

    def dots(count, timeout=18):
        """Wait until Home draws a secret of `count` characters: that many
        dots, or, when its field shows fewer (the kit puts the dots in
        view, std.ui.latin), no fewer than FIT and the same at two reads.
        A secret longer than its field is then known to be there, not
        how long it is."""
        deadline = time.monotonic() + timeout
        before = -1
        while time.monotonic() < deadline:
            seen = len(DOT.findall(tree()))
            if seen == count or FIT <= seen < count and seen == before:
                return
            before = seen
            time.sleep(.08)
        failure = private / "last-tree.txt"
        failure.write_text(tree())
        raise RuntimeError(f"Home did not draw the secret's {count} dots; tree in {failure}")

    def click(text, last=False):
        x, y = label(text, last)
        cli("input", f"move {x+3} {y+4}", "down left", "up left")
        time.sleep(.1)

    def key(code):
        cli("input", f"key {code} down", f"key {code} up")

    def paste(text=None):
        if text is None:
            cli("input", "key 125 down", "key 47 down", "key 47 up", "key 125 up")
        elif network:
            # Type directly into the image-only guest. Keep the input off the command line.
            strokes = importlib.import_module("test-home-restart").strokes(text)
            script = "".join(f"{i} {event}\n" for i, event in enumerate(strokes))
            with tempfile.NamedTemporaryFile(mode="w", dir=private) as events:
                events.write(script)
                events.flush()
                cli("input", "-f", events.name)
        else:
            clipboard.paste(name, text)
        time.sleep(.12)

    # Home names the account only in a window's + menu, in its last
    # entry: "Sign in" when signed out. That entry opens the dialog.
    def closed(timeout=18):
        """Wait until the sign-in dialog, which covers the + button, is gone."""
        words = ('"Cancel"', '"Signing in..."', '"Signing out..."')
        def gone():
            drawn = tree()  # one frame for all three words
            return not any(word in drawn for word in words)
        wait(gone, "the sign-in dialog to close", timeout)

    def account(text, timeout=18):
        """Wait until the account entry reads `text`."""
        closed(timeout)
        window_menu(cli)
        label(text, timeout=timeout, menu=True)
        key(1)
        wait(lambda: " surface at " not in tree(), "the + menu to close")

    def form(actor, key_owner=None):
        select_window(cli, "Sign in")
        label("Email")
        email = public_account["email"] if public_account else actor + "@example.invalid"
        if network == "public" and not public_account:
            email = "o'brien+" + email
        paste(email)
        label(email)
        key(15)
        entered = keys[key_owner or actor]
        # Account recovery writes a complete line. The network harness types
        # individual key presses, while the local harness uses the clipboard.
        if network:
            paste(entered)
        else:
            paste(entered + ("\n" if len(entered) == 136 else "\r\n"))
        dots(len(entered))

    def submit_held(deadline=None):
        seen = private / "hold-email.seen"
        seen.unlink(missing_ok=True)
        if deadline is None:
            deadline = time.monotonic() + 15
        key(28)
        while time.monotonic() < deadline:
            if seen.exists():
                return
            time.sleep(.05)
        raise RuntimeError("AP did not receive the sign-in request before the deadline")

    def local():
        assert root == pong.src(name, "hash", "main", "local.main").split()[0]
        assert pong.src(name, "status", root).startswith("installed")

    try:
        if network != "public":
            relay, port = adapter.start_relay(private, host, "0")
        if network:
            boot()
            if network == "public":
                # Both enrollment forms must be refused before either Home key slot is used.
                custom = ["ap.playbit.garden", "443", "ap.playbit.garden", "src/sys/ap/amazon-root-ca-4.der"]
                for actor, relay_args in (("alice", []), ("bob", custom)):
                    refused = subprocess.run(["node", "host/macos/profile.mjs", pong.BUILD / (name + ".sock"),
                        *relay_args, unlock, (private / (actor + ".id")).read_text(), private / (actor + ".seed"),
                        actor + "@example.invalid"], capture_output=True, timeout=10)
                    assert refused.returncode and b"AP setup refused (-6)" in refused.stderr
            form("alice")
            key(28)
            label("Sign-in service is unreachable.", timeout=45)
            route = b"DHCP: eth0 address and route ready"
            assert not adapter.count_log(name, route), "VM acquired a lease while offline"
            print("Home opened and reported offline sign-in before DHCP", flush=True)
            with socket.socket(socket.AF_UNIX) as control:
                control.connect(str(pong.BUILD / (name + ".peer.sock")))
                control.sendall(b"\x01")
            adapter.wait_log(name, route, seconds=60)
            click("Account key")
            paste(keys["alice"])
            dots(len(keys["alice"]))
            key(28)
            if public_account:
                # SignedIn closes the form. The account entry, whatever
                # name it now reads, then offers Sign out.
                closed(45)
                window_menu(cli)
                x, y = label("", last=True, starts=True, menu=True)
                cli("input", f"move {x + 3} {y + 4}", "down left", "up left")
                label("Sign out")
                click("Sign out")
                account("Sign in")
                print("The same Home signed in to the public AP and signed out", flush=True)
            elif network == "public":
                label("Email or account key was refused.", timeout=45)
                print("Guest resolved the public AP, verified its TLS chain and received an account refusal", flush=True)
            else:
                account("alice", timeout=45)
                print("The same Home signed in to the fixture after Ethernet came up", flush=True)
            assert vm.poll() is None
            return
        boot()
        pong.src(name, "open", "main", "edit")
        pong.src(name, "put", "edit", "local", text="fn main = exit 19")
        pong.src(name, "commit", "edit", "My local edit")
        root = pong.src(name, "hash", "main", "local.main").split()[0]
        assert "installed locally" in pong.src(name, "add", root)
        account("Sign in")
        paste()  # a Command-V outside an account field never requests the clipboard
        saved_root = re.search(r"staged the root ([0-9a-f]{64})", cli("stage", "bedrock=_build/bedrock",
            "init=_build/apps/init.bin", "gateway=_build/apps/gateway.g.bin",
            "source=_build/apps/source.bin", "gpu=_build/apps/gpu.g.bin", "home=_build/apps/home.g.bin",
            "quic=_build/apps/quicprovider.g.bin", "gardenap=_build/apps/gardenap.g.bin", "clipboard=_build/apps/clipboard.g.bin",
            "vault=_build/apps/vault.g.bin", *(["fs=_build/apps/fs.g.bin",
            "replicator=_build/apps/replicator.g.bin"] if dual else []))).group(1)
        cli("shot", "-f", str(private / "signed-out.png"))
        select_window(cli, "Sign in")
        label("Email")
        cli("shot", "-f", str(private / "dialog.png"))
        click("Cancel")
        local()
        form("alice")
        (private / "hold-email").touch()
        submit_held()
        key(1)
        (private / "hold-email").unlink()
        time.sleep(.4)
        account("Sign in")
        halt()
        boot()
        account("Sign in")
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
        if dual:
            halt()
            boot()
            form("alice")
        else:
            paste(keys["alice"])
            dots(len(keys["alice"]))
        # A profile record while the relay holds the proof has the AP client
        # read the vault again. The attempt's key must still be there after.
        (private / "hold-email").touch()
        submit_held()
        subprocess.run(["node", "host/macos/profile.mjs", pong.BUILD / (name + ".sock"),
                        host, port, "garden.test", private / "tls.crt", unlock], check=True, timeout=25)
        if dual:
            # A different TLS pin must be refused before attempting to unlock
            # or enroll on the already configured connection.
            openssl = os.environ.get("OPENSSL", "/opt/homebrew/opt/openssl@3/bin/openssl")
            pins = [private / "relay.pub", private / "read.pub"]
            for pin in pins:
                subprocess.run([openssl, "genpkey", "-algorithm", "ML-DSA-65", "-out", os.devnull,
                                "-outpubkey", pin], check=True)
            # Both independent pins and the enrollment must reach the boot's
            # route check within the existing provisioning message limit.
            refused = subprocess.run(["node", "host/macos/profile.mjs", pong.BUILD / (name + ".sock"),
                                     host, port, "garden.test", pins[0], unlock, (private / "alice.id").read_text(),
                                     private / "alice.seed", "alice@example.invalid"], capture_output=True, timeout=25,
                                     env={**os.environ, "GARDEN_BLOB_CA": str(pins[1]),
                                          "GARDEN_BLOB_READ_BASE": "https://garden.test/objects"})
            assert refused.returncode != 0 and b"restart this Garden instance" in refused.stderr, refused.stderr
        time.sleep(.5)
        (private / "hold-email").unlink()
        account("alice")
        capture = private / "capture"
        source_join = "10" + hashlib.sha256(b"garden.ap.source.topic.v1\0" + bytes.fromhex(root)).hexdigest()
        assert source_join not in capture.read_text().splitlines()
        if not dual:
            # No selected store. Before Publish only discovery should join.
            adapter.wait_log(name, b"Garden instances online=1 count=1")
            assert capture.read_text().splitlines() == ["10" + adapter.instance_topic(private, "alice").hex()]
        cli("shot", "-f", str(private / "signed-in.png"))
        print("Wrong key refused. Corrected key admitted with no source topic join, a profile record during its verification notwithstanding", flush=True)
        halt()
        boot()
        account("alice")
        halt()
        staged = saved_root
        boot()
        account("alice")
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
        account("alice")
        local()
        assert "exited with 19" in cli("run", "-w", "5", root)
        select_window(cli, "alice")
        click("Sign out")
        account("Sign in")
        halt()
        boot()
        account("Sign in")
        local()
        print("Network loss, sign-out and reboot preserved the source and installed program", flush=True)
        form("bob")
        key(28)
        label("Sign-in service is unreachable.", timeout=45)
        relay, port = adapter.start_relay(private, host, port)
        click("Account key")
        paste(keys["bob"])
        key(28)
        account("bob")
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
        previous = routes.read_bytes()
        select_window(cli, "bob")
        gate = private / "hold-handshake"
        gate.touch()
        # Publishing again reuses the admitted connection. Drop it while
        # Bob is serving so its replacement reaches the TLS gate.
        (private / "disconnect").touch()
        deadline = time.monotonic() + 12
        while not (private / "hold-handshake.seen").exists():
            if time.monotonic() >= deadline:
                raise RuntimeError("warm handshake did not reach the fixture")
            time.sleep(.03)
        click("Sign out")
        # The local commit must finish while the peer still holds TLS.
        closed(timeout=2)
        account("Sign in")
        gate.unlink()
        deadline = time.monotonic() + 10
        while not (private / "hold-handshake.closed").exists():
            if time.monotonic() >= deadline:
                raise RuntimeError("old-account handshake did not retire")
            time.sleep(.03)
        assert routes.read_bytes() == previous, "old account joined after sign-out"
        print("Local sign-out completed with TLS held. The old account did not rejoin", flush=True)
        form("alice")
        (private / "hold-email").touch()
        submit_held()
        deadline = time.monotonic() + 5  # Alice's admission times out after ten seconds.
        click("Cancel")
        form("bob")
        submit_held(deadline)
        (private / "hold-email").unlink()
        account("bob")
        print("Bob reached the AP while Alice’s canceled response was held and completed sign-in", flush=True)
        # Another device secret does not open the vault. Home opens signed
        # out and asks before a reset. Until one, the first secret still
        # opens what the vault kept.
        saved_unlock = unlock.read_bytes()
        replacement = secrets.token_bytes(32)
        halt()
        unlock.write_bytes(replacement)
        boot(opens=False, builtin=True)
        account("Sign in")
        form("alice")
        key(28)
        label("This Garden cannot open its vault.", starts=True)
        cli("shot", "-f", str(private / "locked.png"))
        key(28)  # Enter never resets
        time.sleep(.3)
        label("This Garden cannot open its vault.", starts=True)
        click("Cancel")

        def retry_unlock():
            unlock.write_bytes(saved_unlock)
            subprocess.run(["node", "host/macos/profile.mjs", pong.BUILD / (name + ".vault"), unlock],
                           check=True, timeout=25)
            adapter.wait_log(name, b"Garden AP profile unlocked")

        retry_unlock()
        account("bob")
        halt()
        unlock.write_bytes(replacement)
        boot(opens=False, builtin=True, headless=True)
        retry_unlock()
        print("A later correct device secret unlocked the built-in AP in both Home and headless boots", flush=True)
        halt()
        unlock.write_bytes(replacement)
        boot(opens=False)
        select_window(cli, "Sign in")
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
        account("alice")
        local()
        halt()
        boot()
        account("alice")
        local()
        print("Staged root admitted a UTF-8 email; a reset the person asked for made a new vault, and the sign-in followed", flush=True)
        console = (pong.BUILD / (name + ".console")).read_bytes()
        assert not any(key.encode() in console for key in keys.values())
        halt()
        boot()
        account("alice")
        click("Add by hash...")
        paste()  # an injected shortcut in the field cannot read the native clipboard
        console = (pong.BUILD / (name + ".console")).read_bytes()
        assert not re.search(rb"vport[0-9]+p6:", console)
        assert re.search(rb"vport[0-9]+p9: the vault port", console)
        print("Stored root used the development agent to provision its AP and the vault port to unlock", flush=True)
        assert not any(key.encode() in console for key in keys.values())
        halt()
        # Give the fixture its own stable role label and disk across both boots.
        staged = None
        name = "hf" + secrets.token_hex(4)
        boot(vault_exit=True)
        form("alice")
        key(28)
        account("alice")
        with socket.socket(socket.AF_UNIX) as port9:
            port9.connect(str(pong.BUILD / (name + ".vault")))
            port9.sendall(bytes([0, 5, 255, 0, 0, 0, 0]))
        adapter.wait_log(name, b"vault_end: ended on its unlock source's word")
        select_window(cli, "alice")
        click("Sign out")
        label("Reopen Garden to check your", starts=True)
        assert '"Sign in"' not in tree()
        cli("shot", "-f", str(private / "unconfirmed-sign-out.png"))
        click("Cancel")
        account("alice")
        halt()
        boot(vault_exit=True)
        account("alice")
        print("Home reported an unconfirmed sign-out; the same disk reopened as Alice", flush=True)
        print("Synthetic screenshots:", private, flush=True)
    finally:
        clipboard.close()
        if live: pong.garden("halt", name, check=False)
        if vm:
            try:
                vm.wait(timeout=5)
            except subprocess.TimeoutExpired:
                vm.terminate()
                vm.wait(timeout=5)
        if relay:
            relay.terminate()
            relay.wait(timeout=5)
        if network:
            shutil.rmtree(private)

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", help="fixture address reachable from the VM")
    parser.add_argument("--public-account-stdin", action="store_true", help="use a dedicated test account from JSON on stdin (printable ASCII email and account_key)")
    parser.add_argument("--network", choices=["fixture", "public"], help="boot without a link and reconnect the running VM")
    parser.add_argument("--native-clipboard", action="store_true", help="use an unlocked Mac window and a named AppKit pasteboard")
    parser.add_argument("--dual", action="store_true", help="use a recovered dual credential for Bob in the dialog test or Alice in the network test")
    args = parser.parse_args()
    if args.network != "public" and not args.host:
        parser.error("--host is required for the fixture")
    if args.network and args.native_clipboard:
        parser.error("the network test uses an offscreen Home")
    if args.public_account_stdin and args.network != "public":
        parser.error("--public-account-stdin requires --network public")
    account = json.load(sys.stdin) if args.public_account_stdin else None
    if args.public_account_stdin:
        if not isinstance(account, dict) or not isinstance(account.get("email"), str) or not isinstance(account.get("account_key"), str):
            parser.error("expected email and a Playbit account key")
        account["account_key"] = re.sub(r"\r?\n\Z", "", account["account_key"])
        if not valid_account_key(account["account_key"]):
            parser.error("expected a classical or recovered GAC1 account key")
    if account and (not re.fullmatch(r"[!-~]{1,254}", account["email"]) or "@" not in account["email"]):
        parser.error("the image-only input test needs a printable ASCII email address (US keyboard)")
    run(args.host, args.native_clipboard, args.network, account, args.dual)
