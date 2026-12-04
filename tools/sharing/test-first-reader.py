#!/usr/bin/env python3
"""Deliver a signed namespace and its encrypted note between two independent Gardens."""
import argparse
from contextlib import ExitStack
import importlib.util
import os
from pathlib import Path
import re
import secrets
import shutil
import subprocess
import tempfile


def module(path):
    spec = importlib.util.spec_from_file_location(path.stem, path)
    loaded = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(loaded)
    return loaded


fetch = module(Path(__file__).with_name("test-fs-fetch.py"))
ap, blob, pong = fetch.ap, fetch.blob, fetch.pong
fixture = pong.REPO / "tests/fixtures/fs-invitation"
driver = Path(__file__).with_name("fs-invitation.py")


def build_guests(private, output):
    tree = private / "src"
    shutil.copytree(pong.REPO / "src", tree, ignore=shutil.ignore_patterns("tests", ".base"))
    (tree / "tests").mkdir()
    for name in ("reader", "afterremoval", "exclusion"):
        shutil.copy2(fixture / (name + ".g"), tree / "tests" / (name + ".g"))
    shutil.copy2(pong.REPO / "src/tests/fsclient.g", tree / "tests/fsclient.g")
    consent = tree / "sys/fs/membership/consent.g"
    issuer = (private / "issuer.hex").read_text().strip()
    assert re.fullmatch(r"[0-9a-f]{64}", issuer)
    text, count = re.subn(r'^const ISSUER str = "[0-9a-f]{64}"$', f'const ISSUER str = "{issuer}"',
                          consent.read_text(), flags=re.MULTILINE)
    assert count == 1
    consent.write_text(text)
    programs = {}
    for name, entry in (("invite", "sys.fs.invite.main"), ("delivery", "sys.fs.invite.delivery.main"),
                        ("remove", "sys.fs.invite.removal.main"), ("read", "tests.reader.main"),
                        ("write", "tests.afterremoval.main"), ("exclusion", "tests.exclusion.main")):
        out = output / name
        out.mkdir()
        source = out / "program.c"
        with source.open("wb") as stream:
            subprocess.run([pong.BUILD / "lang", "build", tree, entry], stdout=stream, check=True)
        subprocess.run([pong.BUILD / "app-backend", "--direct", pong.BUILD / "app.env",
                        source, out], check=True)
        programs[name] = str((out / "app.bin").relative_to(pong.REPO))
    return programs


def run(host, private, programs, accept):
    ids = {actor: blob.blob_key(bytes.fromhex((private / (actor + ".id")).read_text()))
           for actor in ("alice", "bob")}
    guests = {actor: "fr" + secrets.token_hex(4) for actor in ids}
    live = []
    relay, relay_port = ap.start_relay(private, host, "0")
    with ExitStack() as services:
        services.callback(relay.wait, 5)
        services.callback(relay.terminate)
        publication = services.enter_context(blob.origin(private, host, argparse.Namespace(s3_bucket=None)))
        blob_port, _ = services.enter_context(blob.provider(private, host, "0", publication, []))
        services.enter_context(ap.guest_nics(*guests.values()))

        def boot(actor, fs=None, options=(), client=None, online=False, enroll=False):
            name = guests[actor]
            roles = ["offscreen=1", "service=0", "gateway=0", "source=1"]
            cells = ["_build/apps/gateway.bin", "_build/apps/source.bin"]
            if fs:
                roles.append(f"fs={len(cells)}")
                cells.append(fs)
            if online:
                roles.extend([f"quic={len(cells)}", f"gardenap={len(cells) + 1}", "apsetup=1",
                              "mac=" + ap.guest_mac("owner" if actor == "alice" else "recipient")])
                cells.extend(["_build/apps/quicprovider.g.bin", "_build/apps/gardenap.g.bin"])
            roles.append(f"vault={len(cells)}")
            cells.append("_build/apps/vault.g.bin")
            if client:
                roles.append(f"fsclient={len(cells)}")
                cells.append(client)
            ap.boot_guest(live, name, *roles, *options, *cells)
            path = pong.BUILD / (name + (".sock" if online else ".vault"))
            profile = ["node", pong.REPO / "host/macos/profile.mjs", path]
            if online:
                profile.extend([host, relay_port + "," + blob_port, "garden.test", private / "tls.crt"])
            profile.append(private / "reader.unlock")
            if enroll:
                profile.extend([(private / (actor + ".id")).read_text(), private / (actor + ".seed"),
                                actor + "@example.invalid"])
            subprocess.run(profile, check=True, timeout=35)
            if online:
                marker = b"Garden AP enrolled" if enroll else b"Garden AP profile unlocked"
                ap.wait_log(name, marker, seconds=40)

        def halt(actor):
            name = guests[actor]
            pong.garden("halt", name)
            live.remove(name)

        def phase(actor, op, *args, expected=True):
            port = pong.BUILD / (guests[actor] + ".peer.sock")
            result = subprocess.run(["python3", driver, op, port, *args], capture_output=True, timeout=150)
            if expected:
                if result.returncode:
                    raise RuntimeError(f"{op} failed: {result.stderr.decode(errors='replace')}")
                return result.stdout.decode().strip()
            else:
                assert result.returncode and b"filesystem refused" in result.stderr, result.stderr

        def instruction(*args):
            return subprocess.check_output(["python3", driver, "join-option", ids["alice"],
                                            packet, *args], text=True).strip()

        try:
            for actor in ids:
                boot(actor, online=True, enroll=True)
                halt(actor)
            boot("alice", "_build/apps/fscreate.g.bin", ["fsids=1000-1999"])
            ap.wait_log(guests["alice"], b"fs: private filesystem ready")
            halt("alice")
            boot("alice", "_build/apps/fs.g.bin", ["fsids=1000-1015"], "_build/tests/fsfounder.g.bin")
            ap.wait_log(guests["alice"], b"founder: encrypted note saved")
            halt("alice")
            boot("alice", programs["invite"], ["fsids=2000-2999", "fsconsent=share." + ids["bob"]])
            packet, receipt, device, challenge, answer, package = [
                private / path for path in ("packet", "receipt", "device", "challenge", "answer", "delivery")]
            phase("alice", "offer", ids["bob"], packet)
            accept(private)
            boot("bob", programs["invite"], [instruction()])
            phase("bob", "join", ids["alice"], packet, receipt, device)
            phase("alice", "challenge", receipt, device, challenge)
            phase("bob", "answer", challenge, answer)
            previous = phase("alice", "publish", answer).split()[-1]
            halt("alice")
            halt("bob")
            boot("alice", programs["delivery"], ["fsconsent=deliver." + ids["bob"]], online=True)
            phase("alice", "deliver", ids["bob"], package)
            halt("alice")
            objects = list(Path(publication["GARDEN_TEST_PUBLIC_DIR"]).iterdir())
            assert objects and all(b"Retained bytes from the owner" not in p.read_bytes() for p in objects)
            altered = private / "altered"
            raw = bytearray(package.read_bytes())
            raw[-1] ^= 1
            altered.write_bytes(raw)
            for path in (altered, package, package):
                boot("bob", programs["delivery"], [instruction("--install")])
                phase("bob", "install", ids["alice"], packet, receipt, path, expected=(path == package))
                halt("bob")
            for online, marker in ((False, b"bytes unavailable offline"),
                                   (True, b"verified founder's note, writes denied"),
                                   (False, b"verified founder's note, writes denied")):
                boot("bob", "_build/apps/fs.g.bin", client=programs["read"], online=online)
                ap.wait_log(guests["bob"], marker, seconds=60)
                halt("bob")
            print("First reader fetched the encrypted note and reopened it offline after restart.", flush=True)
            notice = private / "removal"
            retry = private / "removal-retry"
            removing = "fsconsent=remove." + ids["bob"] + "." + previous
            boot("alice", programs["invite"], ["fsconsent=offer." + ids["bob"]])
            recovered = phase("alice", "offer", ids["bob"], private / "current.packet").split()[-1]
            assert recovered == previous
            halt("alice")
            for output in (notice, retry):
                boot("alice", programs["remove"], ["fsids=3000-3999", removing])
                phase("alice", "remove", ids["bob"], previous, output)
                halt("alice")
            for _ in range(2):
                boot("alice", "_build/apps/fs.g.bin", ["fsids=3000-3999"], programs["write"])
                ap.wait_log(guests["alice"], b"founder: new epoch note ready")
                halt("alice")
            carrier = module(driver)
            boot("alice", programs["exclusion"], ["fsconsent=offer." + ids["bob"]])
            sealed = carrier.exchange(str(pong.BUILD / (guests["alice"] + ".peer.sock")), carrier.account(ids["bob"]), None)
            halt("alice")
            advancing = "fsconsent=advance." + ids["alice"] + "." + previous
            tampered = private / "altered-removal"
            contents = bytearray(notice.read_bytes())
            contents[-1] ^= 1
            tampered.write_bytes(contents)
            for path in (tampered, notice, retry):
                boot("bob", programs["remove"], [advancing])
                phase("bob", "advance", ids["alice"], previous, path, expected=(path != tampered))
                halt("bob")
            boot("bob", programs["exclusion"], [advancing])
            assert carrier.exchange(str(pong.BUILD / (guests["bob"] + ".peer.sock")), carrier.account(ids["alice"]) + sealed, 8) == b"EXCLUDED"
            halt("bob")
            boot("bob", "_build/apps/fs.g.bin", client="_build/tests/fsfounder.g.bin")
            ap.wait_log(guests["bob"], b"founder: session denied")
            halt("bob")
            print("Founder reopened the new file. Both old epoch keys refused its encrypted descriptor and payload on the removed reader.", flush=True)
        finally:
            ap.halt_guests(live)
            live.clear()
            for name in guests.values():
                (pong.BUILD / (name + ".store.img")).unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True, help="Mac IPv4 address reachable through VZ NAT")
    args = parser.parse_args()
    os.umask(0o077)
    with tempfile.TemporaryDirectory(prefix="garden-reader-") as directory, \
         tempfile.TemporaryDirectory(prefix="first-reader-", dir=pong.BUILD) as binaries:
        private = Path(directory)
        blob.profiles(private, dual=True)

        def authority(action):
            subprocess.run(["node", fixture / "authority.mjs", action, private], check=True)

        authority("create")
        run(args.host, private, build_guests(private, Path(binaries)), lambda _: authority("accept"))


if __name__ == "__main__":
    main()
