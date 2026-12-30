"""M13 instance discovery with two Homes and three headless instances on one Mac."""
import argparse
import importlib
import os
from pathlib import Path
import re
import secrets
import subprocess
import tempfile
import time

from home_account import account, select_window

ap = importlib.import_module("test-ap")
garden = ap.pong.garden
store = importlib.import_module("test-account-store")


def wait(check, seconds=30):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        value = check()
        if value:
            return value
        time.sleep(.05)
    raise RuntimeError(f"timeout waiting for {check}")


def cli(name):
    return lambda op, *words: garden(op, name, *words).stdout


def tree(name):
    return cli(name)("tree")


def click(name, text):
    pattern = r'glyph-run at \S+.* visible (-?[\d.]+),(-?[\d.]+) .* "' + re.escape(text) + '"'
    match = wait(lambda: re.search(pattern, tree(name)))
    x, y = (round(float(v)) for v in match.groups())
    garden("input", name, f"move {x+3} {y+4}", "down left", "up left")


def run(host, private):
    tag = secrets.token_hex(3)
    names = ["i" + tag + letter for letter in "abcde"]
    a, b, c, d, e = names
    live = []
    stores = [ap.BUILD / (name + ".store.img") for name in names]
    if any(p.exists() for p in stores):
        raise RuntimeError("fixture name in use")
    for actor in ("alice", "bob"):
        for suffix in (".id", ".seed"):
            (private / (actor + suffix)).write_text(secrets.token_hex(16))
    # The selected-store fixture uses the canonical Alice ID in the AP vectors.
    actor = bytes(range(16, 32))
    (private / "alice.id").write_text(actor.hex())
    room = ap.instance_topic(private, "alice").hex().encode()
    (private / "objects").mkdir()
    subprocess.run([os.environ.get("OPENSSL", "/opt/homebrew/opt/openssl@3/bin/openssl"),
                    "req", "-x509", "-newkey", "ed25519", "-nodes", "-days", "1",
                    "-subj", "/CN=garden.test", "-addext", "subjectAltName=DNS:garden.test",
                    "-keyout", private / "tls.key", "-out", private / "tls.crt"], check=True)
    relay, port = ap.start_relay(private, host, "0", blob_dir=private / "objects")

    def profile(name, actor):
        args = ["node", "host/macos/profile.mjs", ap.BUILD / (name + ".sock"),
                host, port, "garden.test", private / "tls.crt", private / (name + ".unlock")]
        if actor:
            args += [(private / (actor + ".id")).read_text(), private / (actor + ".seed"),
                     actor + "@example.invalid"]
        subprocess.run(args, check=True, timeout=30)

    def boot(name, actor="alice"):
        print("Boot", name, flush=True)
        apps = ["gateway.g", "source", "quicprovider.g", "gardenap.g", "vault.g"]
        roles = ["gateway=0", "source=1", "quic=2", "gardenap=3", "vault=4", "apsetup=1"]
        if name in (a, b):
            apps += ["home.g", "gpu.g", "replicator.g"]
            if name == b:
                apps[3] = "ap_instances.g"
            apps += ["accountstore"]
            roles += ["home=5", "gpu=6", "replicator=7", "storeowner=8"]
        ap.boot_guest(live, name, "offscreen=1", "service=0", "mac=" + ap.guest_mac(name),
                      *roles, *[("_build/tests/" if app in ("accountstore", "ap_instances.g") else "_build/apps/") + app + ".bin" for app in apps])
        ap.wait_log(name, b"DHCP: eth0 address and route ready", seconds=60)
        if name in (a, b):
            ap.wait_log(name, b"accountstore selection sent")
            garden("pause", name, "8")
        profile(name, actor)

    def signal():
        subprocess.run(["node", "host/macos/profile.mjs", "--record", ap.BUILD / (b + ".sock")],
                       input=bytes([255, 254]), check=True, timeout=15)

    def state(name):
        console = store.console(name)
        matches = re.findall(r"Garden instances online=(\d+) count=(\d+)", console)
        return matches[-1] if matches else None

    def rows(name):
        scene = tree(name)
        if '"This instance"' not in scene:
            return None
        return set(re.findall(r'"Instance ([0-9a-f]{8})"', scene))

    def agree(guests):
        count = len(guests)
        wait(lambda: all(state(g) == ("1", str(count)) for g in guests), 75)
        views = []
        for name in (a, b):
            if name in guests:
                def visible():
                    ids = rows(name)
                    return ids is not None and len(ids) == count - 1
                wait(visible)
                views.append(rows(name))
        if len(views) == 2:
            assert len(views[0] | views[1]) == count
        print(count, "members", views, flush=True)
        return views

    def routes():
        return {row.split()[2] for row in (private / "routes").read_text().splitlines()}

    try:
        boot(a)
        boot(b)
        agree([a, b])
        for name in (c, d, e):
            boot(name)
            views = agree(live)
            if name == d:
                four = views
        frames = store.store_frames(private / "capture", room)
        print("Join, Send, total client AP bytes including prefixes:",
              sum(f[0] == 16 for f in frames), sum(f[0] == 32 for f in frames),
              sum(4 + len(f) for f in frames), flush=True)
        assert sum(f[0] == store.JOIN for f in frames) == 5
        # Both replicators have exchanged HELLO. Release the store owners
        # during Add with PUT paused, then require both rows on both disks.
        for name in (a, b):
            store.wait(name, store.ELECT.search, "replication HELLO")
        signal()
        ap.wait_log(b, b"fixture PUT waiting at offset zero")
        ap.pong.author(a)
        root = ap.pong.ROOTS[-1]
        ap.pong.src(b, "add", root)
        for name in (a, b):
            garden("resume", name, "8")
        print(ap.pong.status(b, root, "installed", 10, 776, timeout=60))
        left, right = (store.report(name, "flushed") for name in (a, b))
        assert left[1] != right[1] and left[2] == right[2]
        assert sorted(left[3].split()) == sorted(right[3].split()) == sorted([left[1], right[1]])
        print("Replicated", left[2], flush=True)
        for guest in (a, b):
            print(guest, [line for line in garden("cells", guest).stdout.splitlines()
                          if line.startswith(("cell 2:", "cell 3:"))])
            print("Visible", rows(guest))
        print("Relay RSS KiB", int(subprocess.check_output(["/bin/ps", "-o", "rss=", "-p", str(relay.pid)])))
        sessions = {row.split()[5] for row in (private / "routes").read_text().splitlines()}
        print("Connections", sessions)
        garden("shot", a, "-f", str(ap.BUILD / "five-instances.png"))
        assert agree(live) == views
        signal()
        ap.wait_log(b, b"fixture PUT reset")
        time.sleep(5)
        assert store.store_frames(private / "capture", room) == frames
        print("Five quiet seconds without another topic frame")
        assert len(sessions) == 5
        assert {row.split()[5] for row in (private / "routes").read_text().splitlines()} == sessions
        before = routes()
        start = time.monotonic()
        (private / "hold-handshake").touch()
        (private / "disconnect").touch()
        wait(lambda: all(state(g) == ("0", "1") for g in live))
        for name in (a, b):
            wait(lambda: '"Local (offline)"' in tree(name) and '"Instance ' not in tree(name))
        garden("shot", a, "-f", str(ap.BUILD / "offline-instances.png"))
        print("Offline observed in both Homes, ms", round(1000 * (time.monotonic() - start)))
        start = time.monotonic()
        (private / "hold-handshake").unlink()
        assert agree(live) == views
        assert len(routes() - before) >= 5
        print("Same boots on fresh routes, ms", round(1000 * (time.monotonic() - start)))
        # The sidebar names each instance once. A selected one is named by
        # the breadcrumb and its page's title too. With the selection gone,
        # Home shows the Instances page, which lists each one once.
        old, = views[0] - four[0]
        click(a, "Instance " + old)
        wait(lambda: tree(a).count('"Instance ' + old + '"') == 3)
        start = time.monotonic()
        ap.halt_guests([e])
        live.remove(e)
        assert agree(live) == four
        print("Halt to disappearance, ms", round(1000 * (time.monotonic() - start)))
        boot(e, None)
        fresh = agree(live)
        for i in range(2):
            assert fresh[i] & views[i] == four[i]
        new, = fresh[0] - four[0]
        assert tree(a).count('"Instance ' + new + '"') == 2
        print("Reboot", old, "->", new, "with selection cleared", flush=True)
        profile(e, "bob")
        assert agree([a, b, c, d]) == four
        agree([e])
        profile(e, "alice")
        assert agree(live) == fresh
        select_window(cli(b), "alice")
        start = time.monotonic()
        click(b, "Sign out")
        wait(lambda: rows(b) == set())
        agree([a, c, d, e])
        print("Sign-out to four rows, ms", round(1000 * (time.monotonic() - start)))
        account(cli(b), "Sign in")
        print("Account switch, return and Home sign-out passed", flush=True)
    finally:
        relay.terminate()
        relay.wait(timeout=5)
        ap.halt_guests(live)
        for p in stores:
            p.unlink(missing_ok=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True)
    os.umask(0o077)
    with tempfile.TemporaryDirectory(prefix="garden-instances-") as directory:
        run(parser.parse_args().host, Path(directory))
