#!/usr/bin/env python3
"""Open a signed private file on a member whose store has only its metadata."""
import argparse
from contextlib import ExitStack
import importlib.util
import os
from pathlib import Path
import secrets
import shutil
import subprocess
import tempfile
import time


def module(path):
    spec = importlib.util.spec_from_file_location(path.stem, path)
    result = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(result)
    return result


ap = module(Path(__file__).with_name("test-ap.py"))
pong = ap.pong
blob = module(pong.REPO / "tests/blob-transfer.py")


def fixture(private, binaries):
    tree = private / "src"
    shutil.copytree(pong.REPO / "src", tree, ignore=shutil.ignore_patterns(".base", "tests"))
    shutil.copytree(pong.REPO / "tests/fixtures/fs-fetch", tree / "tests/fsfetch")
    shutil.copy2(pong.REPO / "src/tests/fsclient.g", tree / "tests/fsclient.g")
    for entry in ("incoming", "read"):
        out = binaries / entry
        out.mkdir()
        source = out / "fixture.c"
        with source.open("w") as c:
            subprocess.run([pong.BUILD / "lang", "build", tree, "tests.fsfetch." + entry + ".main"],
                           stdout=c, check=True)
        subprocess.run([pong.BUILD / "app-backend", "--direct", pong.BUILD / "app.env", source, out],
                       cwd=pong.REPO, check=True)


def run(host, private, binaries, dual):
    fixture(private, binaries)
    name = "ff" + secrets.token_hex(4)
    live = []
    secret = private / "alice.unlock"

    def boot(service=None, *, online=False, reader=False):
        roles = ["offscreen=1", "service=0", "gateway=0", "source=1"]
        cells = ["apps/gateway.bin", "apps/source.bin"]
        if service:
            roles.append(f"fs={len(cells)}")
            cells.append(service)
        if service == "apps/fscreate.g.bin":
            roles.append("fsids=1000-1999")
        if online:
            roles.extend([f"quic={len(cells)}", f"gardenap={len(cells) + 1}", "apsetup=1",
                          "mac=" + ap.guest_mac("recipient")])
            cells.extend(["apps/quicprovider.g.bin", "apps/gardenap.g.bin"])
        roles.append(f"vault={len(cells)}")
        cells.append("apps/vault.g.bin")
        if reader:
            roles.append(f"fsclient={len(cells)}")
            cells.append(str((binaries / "read/app.bin").relative_to(pong.BUILD)))
        ap.boot_guest(live, name, *roles, *["_build/" + cell for cell in cells])

    def halt():
        pong.garden("halt", name)
        live.remove(name)

    def provision(online=False, actor=None):
        base = ["node", pong.REPO / "host/macos/profile.mjs"]
        endpoint = pong.BUILD / (name + (".sock" if online else ".vault"))
        args = [host, rport + "," + port, "garden.test", private / "tls.crt"] if online else []
        args.append(secret)
        if actor:
            args += [(private / (actor + ".id")).read_text(), private / (actor + ".seed"), actor + "@example.invalid"]
        subprocess.run([*base, endpoint, *args], check=True, timeout=25)

    def read(online, marker):
        boot("apps/fs.g.bin", online=online, reader=True)
        prior = ap.count_log(name, marker)
        provision(online)
        ap.wait_log(name, marker, 45, count=prior + 1)
        halt()

    def wait_file(path):
        deadline = time.monotonic() + 30
        while not path.exists():
            if time.monotonic() >= deadline:
                raise TimeoutError(f"origin did not write {path.name}")
            time.sleep(.05)
        return path.read_text()

    blob.profiles(private, dual=dual)
    with ap.guest_nics(name):
        try:
            with ExitStack() as services:
                relay, rport = ap.start_relay(private, host, "0")
                services.callback(relay.wait, 5)
                services.callback(relay.terminate)
                origin = private / "resource-origin"
                subprocess.run(["go", "test", "-c", "-o", origin, "."], cwd=pong.REPO / "tests/quic/peer", check=True)
                publication = services.enter_context(blob.origin(private, host, argparse.Namespace(s3_bucket=None),
                                                                 [origin, "-test.run=^TestResourceOrigin$"]))
                port, _ = services.enter_context(blob.provider(private, host, "0", publication, []))
                boot(online=True)
                joins = ap.count_log(name, b"Garden AP enrolled")
                provision(True, "alice")
                ap.wait_log(name, b"Garden AP enrolled", count=joins + 1)
                halt()
                boot("apps/fscreate.g.bin")
                provision()
                ap.wait_log(name, b"fs: private filesystem ready")
                halt()
                boot(str((binaries / "incoming/app.bin").relative_to(pong.BUILD)), online=True)
                provision(True)
                ap.wait_log(name, b"receiver: signed metadata only, encrypted file uploaded", 60)
                halt()
                read(False, b"receiver: file pending while offline")
                public = Path(publication["GARDEN_TEST_PUBLIC_DIR"])
                # Hold the encrypted payload after its descriptor has verified.
                carriers = [p.read_bytes() for p in public.iterdir() if p.read_bytes().startswith(b"GRDNBLB1")]
                payload, = (blob.blob_key(c[32:64]) for c in carriers
                            if not (public / blob.blob_key(c[32:64])).read_bytes().startswith(b"GRDNEBL1"))
                hold = private / "hold-body"
                hold.write_text(payload)
                boot("apps/fs.g.bin", online=True, reader=True)
                provision(True)
                assert wait_file(private / "held-body") == payload
                refusal = b"receiver: old session retired and mounted filesystem denied fresh attach"
                refused = ap.count_log(name, refusal)
                joins = ap.count_log(name, b"Garden AP enrolled")
                provision(True, "bob")
                ap.wait_log(name, b"Garden AP enrolled", count=joins + 1)
                hold.unlink()
                assert wait_file(private / "hold-done") == payload
                ap.wait_log(name, refusal, count=refused + 1)
                halt()
                read(False, b"receiver: account denied a filesystem session")
                boot(online=True)
                joins = ap.count_log(name, b"Garden AP enrolled")
                provision(True, "alice")
                ap.wait_log(name, b"Garden AP enrolled", count=joins + 1)
                halt()
                read(False, b"receiver: file pending while offline")
                read(True, b"receiver: verified signed file and refused substituted timestamps")
            read(False, b"receiver: verified signed file and refused substituted timestamps")
            print("Private OPEN resolved from signed metadata, fetched the ciphertext and reopened offline", flush=True)
        finally:
            ap.halt_guests(live)
            (pong.BUILD / (name + ".store.img")).unlink(missing_ok=True)
            print("Guest console", pong.BUILD / (name + ".console"), flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True)
    parser.add_argument("--dual", action="store_true", help="sign in both accounts with dual credentials")
    args = parser.parse_args()
    os.umask(0o077)
    with tempfile.TemporaryDirectory(prefix="garden-fs-fetch-") as work:
        with tempfile.TemporaryDirectory(prefix="fs-fetch-", dir=pong.BUILD) as binaries:
            run(args.host, Path(work), Path(binaries), args.dual)
