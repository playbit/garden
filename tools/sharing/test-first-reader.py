#!/usr/bin/env python3
"""Share, replace a lost reader and remove its account across three independent Gardens."""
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
    for name in ("reader", "after_removal", "exclusion"):
        shutil.copy2(fixture / (name + ".g"), tree / "tests" / (name + ".g"))
    shutil.copy2(pong.REPO / "src/tests/fs_client.g", tree / "tests/fs_client.g")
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
                        ("copy", "tests.reader.copyfolder"),
                        ("history", "tests.after_removal.history"), ("write", "tests.after_removal.main"),
                        ("shared", "tests.after_removal.shared"),
                        ("replaced", "tests.after_removal.replaced"), ("recovered", "tests.reader.recovered"),
                        ("exclusion", "tests.exclusion.main")):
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
    guests = {actor: "fr" + secrets.token_hex(4) for actor in ("alice", "bob", "fresh")}
    live = []
    with ExitStack() as services:
        publication = services.enter_context(blob.origin(private, host, argparse.Namespace(s3_bucket=None)))
        blob_port, _ = services.enter_context(blob.provider(private, host, "0", publication, []))
        services.enter_context(ap.guest_nics(*guests.values()))

        selected_ports = {}

        def boot(actor, fs=None, options=(), client=None, online=False, enroll=False, profile_dir=None):
            profile_dir = profile_dir or private
            name = guests[actor]
            account = "bob" if actor == "fresh" else actor
            roles = ["offscreen=1", "service=0", "gateway=0", "source=1"]
            cells = ["_build/apps/gateway.g.bin", "_build/apps/source.bin"]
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
                profile.extend([host, selected_ports.get(actor, blob_port), "garden.test", private / "tls.crt"])
            profile.append(private / ("fresh.unlock" if actor == "fresh" else "reader.unlock"))
            if enroll:
                profile.extend([(profile_dir / (account + ".id")).read_text(), profile_dir / (account + ".seed"),
                                account + "@example.invalid"])
            subprocess.run(profile, check=True, timeout=35, env={**os.environ, "GARDEN_BLOB_READ_BASE": publication["GARDEN_TEST_READ_BASE"]})
            if online:
                marker = b"Garden AP enrolled" if enroll else b"Garden AP profile unlocked"
                ap.wait_log(name, marker, seconds=40)

        def halt(actor):
            name = guests[actor]
            pong.garden("halt", name)
            live.remove(name)

        def enroll_alternate(actor, account, directory):
            alternate = private / directory
            alternate.mkdir()
            (alternate / "objects").mkdir()
            other = "bob" if account == "alice" else "alice"
            for name in ("tls.crt", "tls.key", other + ".id", other + ".seed"):
                shutil.copyfile(private / name, alternate / name)
            if (private / (other + ".verifier")).exists():
                shutil.copyfile(private / (other + ".verifier"), alternate / (other + ".verifier"))
            # The account keeps its identity across rotation. The isolated AP
            # admits only a proof from both freshly generated signing keys.
            account_id = (private / (account + ".id")).read_text().strip()
            subprocess.run(["node", pong.REPO / "ap/testdata/account-proof-v1.mjs",
                            alternate, account, account_id], check=True)
            selected_ports[actor], _ = services.enter_context(blob.provider(alternate, host, "0", publication, []))
            boot(actor, online=True, enroll=True, profile_dir=alternate)
            halt(actor)
            print(f"{directory}: Garden enrolled with a fresh dual credential", flush=True)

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

        def exclude(actor, parent):
            carrier = module(driver)
            boot("alice", programs["exclusion"], ["fsconsent=offer." + ids["bob"]])
            sealed = carrier.exchange(str(pong.BUILD / (guests["alice"] + ".peer.sock")), carrier.account(ids["bob"]), None)
            halt("alice")
            boot(actor, programs["exclusion"], ["fsconsent=advance." + ids["alice"] + "." + parent])
            reply = carrier.exchange(str(pong.BUILD / (guests[actor] + ".peer.sock")), carrier.account(ids["alice"]) + sealed, 8)
            assert reply == b"EXCLUDED"
            halt(actor)

        try:
            enroll_alternate("alice", "alice", "founding-account")
            for actor in ("bob", "fresh"):
                boot(actor, online=True, enroll=True)
                halt(actor)
            boot("alice", "_build/apps/fscreate.g.bin", ["fsids=1000-1999"])
            ap.wait_log(guests["alice"], b"fs: private filesystem ready")
            halt("alice")
            boot("alice", "_build/apps/fs.g.bin", ["fsids=1000-1015"], "_build/tests/fs_founder.g.bin")
            ap.wait_log(guests["alice"], b"founder: encrypted note saved")
            halt("alice")
            boot("alice", "_build/apps/fs.g.bin", ["fsids=1016-1031"], programs["history"])
            ap.wait_log(guests["alice"], b"founder: four separate publications ready")
            halt("alice")
            # The filesystem and its four publications predate the signing key
            # that Playbit will attest when the first reader accepts.
            del selected_ports["alice"]
            boot("alice", online=True, enroll=True)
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
            boot("bob", "_build/apps/fs.g.bin", client=programs["read"])
            ap.wait_log(guests["bob"], b"bytes unavailable offline", seconds=60)
            halt("bob")
            for online, marker in ((False, b"unavailable source preserved the destination"),
                                   (True, b"opened previously cold descendants on the destination")):
                boot("bob", "_build/tests/fs_copy_mounts.g.bin", ["fsids=6000-6999"],
                     client=programs["copy"], online=online)
                ap.wait_log(guests["bob"], marker, seconds=60)
                halt("bob")
            print("An offline copy preserved the destination. An online retry fetched its cold descendants.", flush=True)
            for online, marker in ((True, b"verified founder's note, writes denied"),
                                   (False, b"verified founder's note, writes denied")):
                boot("bob", "_build/apps/fs.g.bin", client=programs["read"], online=online)
                ap.wait_log(guests["bob"], marker, seconds=60)
                halt("bob")
            print("First reader fetched the encrypted note and reopened it offline after restart.", flush=True)
            boot("alice", "_build/apps/fs.g.bin", ["fsids=2000-2015"], programs["shared"])
            ap.wait_log(guests["alice"], b"founder: new epoch note ready")
            halt("alice")
            update = private / "same-head.delivery"
            boot("alice", programs["delivery"], ["fsconsent=deliver." + ids["bob"]], online=True)
            phase("alice", "deliver", ids["bob"], update)
            halt("alice")
            # A saved transfer can end cleanly between groups or contain
            # complete frames out of order. Keep the original signed inventory.
            encoded = update.read_bytes()
            prefix = 8 + 1169 + 4  # Package magic, addressed wrap and metadata length.
            offset = prefix + int.from_bytes(encoded[prefix - 4:prefix], "little")
            frames = []
            while offset < len(encoded):
                frames.append(offset)
                assert encoded[offset + 4:offset + 12] == b"GRDNBOX1"
                offset += 4 + int.from_bytes(encoded[offset:offset + 4], "little")
            assert offset == len(encoded) and len(frames) >= 2
            previous_frame, last_frame = frames[-2:]
            incomplete = private / "missing-last-group.delivery"
            incomplete.write_bytes(encoded[:last_frame])
            reordered = private / "swapped-groups.delivery"
            reordered.write_bytes(encoded[:previous_frame] + encoded[last_frame:] + encoded[previous_frame:last_frame])
            for delivery in (incomplete, reordered, update):
                boot("bob", programs["delivery"], [instruction("--install")])
                phase("bob", "install", ids["alice"], packet, receipt, delivery, expected=(delivery == update))
                halt("bob")
            for online in (True, False):
                boot("bob", "_build/apps/fs.g.bin", client=programs["recovered"], online=online)
                ap.wait_log(guests["bob"], b"verified files from both", seconds=60)
                halt("bob")
            print("The reader refused missing and reordered groups, synced the complete delivery and reopened the new file offline.", flush=True)
            lost = subprocess.check_output(["python3", driver, "device-id", packet, device], text=True).strip()
            for path in (packet, receipt, device, challenge, answer, package):
                path.rename(private / ("original-" + path.name))
            old_head = previous
            boot("alice", programs["invite"], ["fsids=4000-4999", "fsconsent=replace." + ids["bob"] + "." + lost])
            assert phase("alice", "replace-offer", ids["bob"], lost, packet).split()[-1] == old_head
            accept(private)
            boot("fresh", programs["invite"], [instruction()])
            phase("fresh", "join", ids["alice"], packet, receipt, device)
            new_id = subprocess.check_output(["python3", driver, "device-id", packet, device], text=True).strip()
            assert new_id != lost
            phase("alice", "challenge", receipt, device, challenge)
            phase("fresh", "answer", challenge, answer)
            previous = phase("alice", "publish", answer).split()[-1]
            assert previous != old_head
            halt("alice")
            halt("fresh")
            boot("alice", programs["delivery"], ["fsconsent=deliver." + ids["bob"]], online=True)
            phase("alice", "deliver", ids["bob"], package)
            halt("alice")
            # The first successor retains B's certificate even after the
            # founder signs into the same account with C on this disk.
            enroll_alternate("alice", "alice", "later-founder")
            boot("alice", programs["delivery"], ["fsconsent=deliver." + ids["bob"]])
            package = private / "regenerated.keys"
            phase("alice", "deliver", ids["bob"], package)
            halt("alice")
            print("Founder regenerated the accepted delivery offline after a second signing-key rotation.", flush=True)
            # Rotate only the admitted recipient's sign-in credential. The saved
            # receipt and the device's existing writer and unwrap keys stay on its disk.
            enroll_alternate("fresh", "bob", "rotated-recipient")
            interrupted = private / "partial-delivery"
            interrupted.write_bytes(package.read_bytes()[:-1])
            for path, success in ((private / "original-delivery", False), (interrupted, False), (package, True)):
                boot("fresh", programs["delivery"], [instruction("--install")])
                phase("fresh", "install", ids["alice"], packet, receipt, path, expected=success)
                halt("fresh")
            for online in (True, False):
                boot("fresh", "_build/apps/fs.g.bin", client=programs["recovered"], online=online)
                ap.wait_log(guests["fresh"], b"replacement: verified files from both earlier epochs", seconds=60)
                halt("fresh")
            replaced = private / "replacement.notice"
            boot("alice", programs["remove"], ["fsconsent=notify." + ids["bob"] + "." + old_head])
            phase("alice", "notify", ids["bob"], old_head, replaced)
            halt("alice")
            for _ in range(2):
                boot("bob", programs["remove"], ["fsconsent=advance." + ids["alice"] + "." + old_head])
                phase("bob", "advance", ids["alice"], old_head, replaced)
                halt("bob")
            boot("alice", "_build/apps/fs.g.bin", ["fsids=4000-4015"], programs["replaced"])
            ap.wait_log(guests["alice"], b"founder: new epoch note ready")
            halt("alice")
            exclude("bob", old_head)
            print("Fresh device reopened two epochs offline. The retired device verified the close and could not open the successor file.", flush=True)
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
            # A still-offline device can request the earlier replacement notice after removal.
            late = private / "earlier-replacement.notice"
            boot("alice", programs["remove"], ["fsconsent=notify." + ids["bob"] + "." + old_head])
            phase("alice", "notify", ids["bob"], old_head, late)
            halt("alice")
            boot("bob", programs["remove"], ["fsconsent=advance." + ids["alice"] + "." + old_head])
            assert phase("bob", "advance", ids["alice"], old_head, late).split()[-1] == previous
            halt("bob")
            for _ in range(2):
                boot("alice", "_build/apps/fs.g.bin", ["fsids=3000-3999"], programs["write"])
                ap.wait_log(guests["alice"], b"founder: new epoch note ready")
                halt("alice")
            advancing = "fsconsent=advance." + ids["alice"] + "." + previous
            tampered = private / "altered-removal"
            contents = bytearray(notice.read_bytes())
            contents[-1] ^= 1
            tampered.write_bytes(contents)
            for path in (tampered, notice, retry):
                boot("fresh", programs["remove"], [advancing])
                phase("fresh", "advance", ids["alice"], previous, path, expected=(path != tampered))
                halt("fresh")
            exclude("fresh", previous)
            boot("fresh", "_build/apps/fs.g.bin", client="_build/tests/fs_founder.g.bin")
            ap.wait_log(guests["fresh"], b"founder: session denied")
            halt("fresh")
            print("Founder reopened the new file. All retained epoch keys refused its encrypted descriptor and payload on the removed reader.", flush=True)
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
        (private / "fresh.unlock").write_bytes(secrets.token_bytes(32))
        run(args.host, private, build_guests(private, Path(binaries)), lambda _: authority("accept"))


if __name__ == "__main__":
    main()
