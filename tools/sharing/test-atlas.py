#!/usr/bin/env python3
"""Publish and run one ordinary atlas revision by source hash on two disposable disks."""
import argparse
from contextlib import ExitStack
import hashlib
import importlib.util
import os
from pathlib import Path
import secrets
import shutil
import struct
import subprocess
import tempfile

spec = importlib.util.spec_from_file_location("resource", Path(__file__).with_name("test-resource-offline.py"))
resource = importlib.util.module_from_spec(spec)
spec.loader.exec_module(resource)
ap, pong, blob = resource.adapter, resource.pong, resource.blob
repo, build = pong.REPO, pong.BUILD
CHUNK = 2 << 20


def exercise(tmp, host, author, friend, live):
    parts = [hashlib.shake_256(b"Garden atlas" + bytes([i])).digest(n)
             for i, n in enumerate([CHUNK] * 4 + [97])]
    atlas = b"".join(parts)
    data = tmp / "atlas.bin"
    data.write_bytes(atlas)

    def digest(body):
        return hashlib.sha256(body).digest()

    def key(body):
        return blob.blob_key(digest(body))

    manifest = b"".join(map(digest, parts))
    desc = b"GRDNBLB2" + struct.pack("<Qqq", len(atlas), 0, 0) + digest(manifest)
    fixture = repo / "tests/fixtures/atlas/viewer.g"
    assert key(desc) in fixture.read_text()
    tree = tmp / "src"
    tree.mkdir()
    shutil.copy(repo / "src/prelude.g", tree)
    (tree / "std").mkdir()
    for name in ("mailbox.g", "scene.g", "start.g"):
        shutil.copy(repo / "src/std" / name, tree / "std")
    shutil.copy(fixture, tree / "viewer.g")
    log = tmp / "read-log"
    starts = tmp / "read-starts"

    def traffic(*objects, cut=False):
        expected = [f"GET /objects/{key(obj)} {len(obj)}" for obj in objects]
        if cut:
            expected[-1] = f"GET /objects/{key(objects[-1])} 16384"
        lines = log.read_text().splitlines()
        assert lines == expected, (lines, expected)
        assert starts.read_text().splitlines() == [f"/objects/{key(obj)}" for obj in objects]
        print("HTTP/3:", lines, flush=True)
        log.write_text("")
        starts.write_text("")

    def boot(name, online=True, **options):
        options.setdefault("compositor", name == friend)
        resource.boot_resource(live, name, "author" if name == author else "recipient",
                               online=online, **options)

    def halt(name):
        pong.garden("halt", name)
        live.remove(name)

    def run():
        before = ap.count_log(friend, b"atlas length")
        print(pong.garden("run", friend, root, "client").stdout, flush=True)
        ap.wait_log(friend, f"atlas length {len(atlas)}".encode(), count=before + 1)
        print("atlas length", len(atlas), flush=True)

    def click(x, offset, fault=None):
        value = atlas[offset:offset + 8].hex()
        marker = (f"remote blob {digest(desc).hex()} offset {offset} {fault}" if fault
                  else f"atlas region {offset} {value}").encode()
        previous = ap.count_log(friend, marker)
        read = ap.count_log(friend, f"atlas region {offset} ".encode())
        pong.garden("input", friend, f"move {x} 150", "down left", "up left")
        ap.wait_log(friend, marker, count=previous + 1)
        if fault:
            assert read == ap.count_log(friend, f"atlas region {offset} ".encode())
        print(marker.decode(), flush=True)

    peer = tmp / "origin"
    subprocess.run(["go", "test", "-c", "-o", peer, "."], cwd=repo / "tests/quic/peer", check=True)
    origin = [peer, "-test.run=^TestResourceOrigin$"]
    blob.profiles(tmp)
    with ExitStack() as services:
        server = ExitStack()
        services.callback(server.close)
        publication = server.enter_context(blob.origin(tmp, host, peer=origin))
        public = Path(publication["GARDEN_TEST_PUBLIC_DIR"])
        port, _ = services.enter_context(blob.provider(tmp, host, "0", publication, []))

        def profile(name, actor, enroll=False):
            resource.profile_resource(name, actor, enroll, host, port, tmp, publication)

        boot(author, fs=None)
        profile(author, "alice", True)
        halt(author)
        boot(author, False, fs="fscreate.g.bin")
        subprocess.run(["node", repo / "host/macos/profile.mjs", build / (author + ".vault"),
                        tmp / "alice.unlock"], check=True, timeout=25)
        ap.wait_log(author, b"fs: private filesystem ready", 30)
        halt(author)
        boot(author, compositor=True)
        profile(author, "alice")
        v1 = pong.garden("blob", author, "put", data).stdout.strip()
        assert v1 == resource.ident(atlas) and not any(public.iterdir())
        v2 = pong.garden("blob", author, "export-range", v1).stdout.strip()
        assert v2 == key(desc) and v2 != v1
        assert pong.garden("blob", author, "export-range", v1).stdout.strip() == v2
        pong.src(author, "import", tree)
        root = pong.src(author, "hash", "main", "viewer.main").split()[0]
        # Publishing must obtain retention from the active provider even if
        # its object set differs from the one used for the explicit export.
        (public / key(parts[3])).unlink()
        pong.src(author, "publish", root, "--export-public")
        assert (public / key(parts[3])).read_bytes() == parts[3]
        pong.garden("run", author, root, "client")
        ap.wait_log(author, f"atlas length {len(atlas)}".encode())
        print(f"author {author}, recipient {friend}, v1 {v1}, v2 {v2}, source {root}", flush=True)

        boot(friend)
        profile(friend, "bob", True)
        pong.src(friend, "open", "main", "mine")
        installed = next(bytes.fromhex(line) for line in (repo / "tools/system-ranges.txt").read_text().splitlines()
                         if line and not line.startswith("#"))
        shader = (repo / "src/std/paint/sdr.wgsl").read_bytes()
        pong.src(friend, "put", "mine", "mine",
                 text=f'const IMAGE str = blob "{key(installed)}"\nfn main = exit IMAGE.len\n'
                      f'const SHADER str = blob "{resource.ident(shader)}"\n'
                      'fn shader = exit (int SHADER[0])')
        pong.src(friend, "commit", "mine", "My program")
        authored = pong.src(friend, "hash", "main")
        # Publisher PUT receipts also probe the origin. Start the log only
        # after publication, before the recipient learns the source hash.
        for path in (log, starts):
            path.touch()

        def offline():
            boot(friend, False)
            run()
            assert pong.src(friend, "hash", "main") == authored

        middle = 2 * CHUNK + 3
        # Start each cold run from the recipient's stopped, enrolled disk.
        # It contains the friend's authored program and no shared source or assets.
        halt(friend)
        disk = build / (friend + ".store.img")
        cold = tmp / "before-run.img"
        subprocess.run(["/bin/cp", "-c", disk, cold], check=True)
        record = public / key(parts[2])
        record.write_bytes(bytes(len(parts[2])))
        boot(friend)
        profile(friend, "bob")
        run()
        traffic(desc)
        click(300, middle, "Damaged")
        traffic(manifest, parts[2])
        halt(friend)
        offline()
        click(300, middle, "Unavailable")
        traffic()
        halt(friend)

        cold.replace(disk)
        record.write_bytes(parts[2])
        boot(friend)
        profile(friend, "bob")
        resource.state(friend, root, "absent")
        run()
        traffic(desc)
        resource.state(friend, root, "on-demand")
        click(100, 7)
        traffic(manifest, parts[0])
        click(450, len(atlas) - 8)
        traffic(parts[4])
        pong.src(friend, "collect")
        halt(author)
        halt(friend)
        server.close()

        offline()
        click(100, 7)
        click(450, len(atlas) - 8)
        click(300, middle, "Unavailable")
        traffic()
        halt(friend)

        # Bring just the read origin back at its registered address.
        endpoint = publication["GARDEN_TEST_READ_BASE"].split("/")[2]
        env = {**os.environ, "GARDEN_TEST_LISTEN": host + ":" + endpoint.split(":")[1],
               "GARDEN_TEST_PROFILES": str(tmp), "GARDEN_TEST_PUBLIC_DIR": str(public)}
        srv = services.enter_context(blob.process(origin, env=env, stdout=subprocess.PIPE, text=True))
        assert srv.stdout.readline().strip() == env["GARDEN_TEST_LISTEN"]
        boot(friend)
        profile(friend, "bob")
        cut = tmp / "cut-body"
        cut.write_text(record.name)
        refused = pong.garden("src", friend, "add", root, check=False)
        assert refused.returncode and (tmp / "cut-served").read_text() == record.name, refused
        traffic(parts[1], parts[2], cut=True)
        run()
        resource.state(friend, root, "on-demand")
        traffic()
        halt(friend)
        boot(friend)
        profile(friend, "bob")
        resource.state(friend, root, "on-demand")
        cut.unlink()
        assert pong.src(friend, "add", root) == "installed locally"
        traffic(parts[2], parts[3])
        resource.state(friend, root, "installed")
        halt(friend)
    offline()
    resource.state(friend, root, "installed")
    click(300, middle)
    click(650, 3 * CHUNK + 7)
    # The image ships just this second program's asset descriptor. An offline
    # Add must refuse while its payload is missing from the filesystem.
    image_only = pong.src(friend, "hash", "main", "mine.main").split()[0]
    pong.src(friend, "publish", image_only)
    assert pong.src(friend, "status", image_only).startswith("published ")
    refused = pong.garden("src", friend, "add", image_only, check=False)
    assert refused.returncode, refused
    assert not pong.src(friend, "status", image_only).startswith("installed ")
    traffic()
    bundled = pong.src(friend, "hash", "main", "mine.shader").split()[0]
    expected = f"exited with {shader[0]}"
    assert expected in pong.garden("run", friend, "-w", "12", bundled).stdout
    resource.state(friend, bundled, "on-demand")
    halt(friend)
    boot(friend, False, fs=None, compositor=False)
    assert expected in pong.garden("run", friend, "-w", "12", bundled).stdout
    halt(friend)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True)
    args = parser.parse_args()
    os.umask(0o077)
    tag = secrets.token_hex(3)
    names = ("aa" + tag, "ar" + tag)
    with tempfile.TemporaryDirectory(prefix="garden-atlas-", dir=build) as directory, ap.guest_nics(*names):
        live = []
        try:
            exercise(Path(directory), args.host, *names, live)
        finally:
            ap.halt_guests(live)
            for name in names:
                (build / (name + ".store.img")).unlink(missing_ok=True)
