#!/usr/bin/env python3
"""Install a resource-bearing source hash and run its gradient on an isolated recipient."""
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
import time


def module(path):
    spec = importlib.util.spec_from_file_location(path.stem, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


adapter = module(Path(__file__).with_name("test-ap.py"))
pong = adapter.pong
repo, build = pong.REPO, pong.BUILD
blob = module(repo / "tests/blob-transfer.py")
shader_hash = "6ce43b15df8e8f2c762443926d092be314c74d23fcb0fd1a9de1d1499c895e4e"


def locator(data):
    descriptor = struct.pack("<8sQQQ32s", b"GRDNBLB1", len(data), 0, 0, hashlib.sha256(data).digest())
    return hashlib.sha256(descriptor).digest()


def state(instance, root, wanted, timeout=120):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        line = pong.src(instance, "status", root)
        if line.split()[0] == wanted:
            print(instance, root, line, flush=True)
            return
        if line.startswith("failed ") and wanted == "installed":
            break
        time.sleep(.1)
    raise AssertionError((wanted, line, (build / f"{instance}.console").read_text()[-3000:]))


def capture(instance, path):
    # The renderer presents directly to the native GPU surface. Select the
    # window of this runner PID so other Garden instances cannot enter the shot.
    program = """
import CoreGraphics
let pid = Int(CommandLine.arguments[1])!
let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0) as! [[String: Any]]
for w in windows where w[kCGWindowOwnerPID as String] as? Int == pid && w[kCGWindowLayer as String] as? Int == 0 {
    print(w[kCGWindowNumber as String] as! Int)
}
"""
    pid = (build / f"{instance}.pid").read_text().strip()
    window, = subprocess.check_output(["swift", "-e", program, pid], text=True).splitlines()
    subprocess.run(["screencapture", "-x", "-o", "-l", window, path], check=True)


def run(host, private, evidence):
    tag = secrets.token_hex(3)
    author, friend = "ra" + tag, "rb" + tag
    live = set()
    fixture = repo / "tests/fixtures/source-resource"
    tree = private / "src"
    shutil.copytree(repo / "src", tree, ignore=shutil.ignore_patterns(".base"))
    shutil.copytree(fixture, tree, dirs_exist_ok=True)
    shader = (tree / "shaders/day.wgsl").read_bytes()
    assert len(shader) == 530 and hashlib.sha256(shader).hexdigest() == shader_hash
    assert bytes.fromhex(shader_hash) not in (build / "system-assets").read_bytes()
    large = hashlib.shake_256(b"Garden offline install").digest(1048536)
    for name, data in [("empty", b""), ("large", large), ("unused", b"never shared")]:
        (tree / name).write_bytes(data)
    (tree / "bodies.g").write_text(
        'resource EMPTY "empty"\nresource LARGE "large"\nresource UNUSED "unused"\n'
        'fn main = {\n  assert EMPTY.len == 0\n  assert LARGE.len == 1048536\n'
        '  let digest = sha256 LARGE\n'
        + ''.join(f'  assert digest[{i}] == {b}\n' for i, b in enumerate(hashlib.sha256(large).digest()))
        + '  print "verified large and empty assets\\n"\n}\n')

    def boot(name, online=True, renderer=None, stale_grant=False):
        cells = ["gateway.bin", "source.bin", "fs.g.bin"]
        roles = ["service=0", "gateway=0", "source=1", "fs=2", "buildport=0"]
        if online:
            raw = bytearray(hashlib.sha256(f"offline assets {repo} {name[:2]}".encode()).digest()[:6])
            raw[0] = (raw[0] & 0xfc) | 2
            roles += ["quic=3", "quic_client=4", "peer=4", "vault=5", "mac=" + raw.hex(":")]
            cells += ["quicprovider.g.bin", "gardenap.g.bin", "vault.g.bin"]
        if name == author:
            roles += ["sourceassets=1", "fsids=45000-45400"]
        if stale_grant:
            roles += ["sourceassets=999999"]
        if renderer:
            roles += ["display=640x400", "background=1", f"gpu={len(cells)}"]
            cells += ["gpu.bin"]
        else:
            roles += ["offscreen=1"]
        binaries = ["_build/apps/" + cell for cell in cells]
        live.add(name)
        pong.garden("boot", name, *roles, *binaries, *([renderer.relative_to(repo)] if renderer else []))

    def profile(name, actor, enroll):
        args = ["node", repo / "host/macos/profile.mjs", build / (name + ".account"),
                host, rport + "," + port, "garden.test", private / "tls.crt", private / (actor + ".unlock")]
        if enroll:
            args += [(private / (actor + ".id")).read_text(), private / (actor + ".seed"), actor + "@example.invalid"]
        subprocess.run(args, check=True, timeout=15)
        adapter.wait_log(name, b"Garden AP profile unlocked")

    def halt(name):
        pong.garden("halt", name)
        live.remove(name)

    def add(root, wanted):
        pong.src(friend, "add", root)
        state(friend, root, wanted)
        if wanted == "failed":
            assert pong.garden("build", friend, root, check=False).returncode

    def publish(root):
        pong.src(author, "publish", root, "--export-public")

    def files(data):
        descriptor = blob.blob_key(locator(data))
        payload = blob.blob_key(hashlib.sha256(data).digest())
        return objects / descriptor, objects / payload

    try:
        blob.profiles(private)
        with ExitStack() as services:
            relay, rport = adapter.start_relay(private, host, "0")
            services.callback(relay.wait, 5)
            services.callback(relay.terminate)
            publication = services.enter_context(blob.origin(private, host))
            port, _ = services.enter_context(blob.provider(private, host, "0", publication, None))
            for name, actor in [(author, "alice"), (friend, "bob")]:
                boot(name)
                profile(name, actor, True)
            pong.src(author, "import", tree)
            first = pong.src(author, "hash", "main", "gradient.main").split()[0]
            extra = pong.src(author, "hash", "main", "bodies.main").split()[0]
            objects = Path(publication["GARDEN_TEST_PUBLIC_DIR"])
            refused = pong.garden("src", author, "publish", first, check=False)
            assert refused.returncode and refused.stderr.endswith("--export-public\n") and not list(objects.iterdir()), refused
            publish(first)
            descriptor, payload = files(shader)
            assert hashlib.sha256(descriptor.read_bytes()).digest() == locator(shader)
            assert payload.read_bytes() == shader and set(objects.iterdir()) == {descriptor, payload}
            state(friend, first, "absent")
            add(first, "installed")
            log = (build / f"{friend}.console").read_text()
            assert "public asset cache miss " + locator(shader).hex() in log
            assert "verified public asset 530 bytes " + shader_hash in log
            print(f"cache miss {locator(shader).hex()}, verified {len(shader)} bytes {shader_hash}", flush=True)
            publish(extra)
            assert set(objects.iterdir()) == {path for data in (shader, b"", large) for path in files(data)}
            # The previous installation remains usable through each failed Add.
            _, record = files(large)
            old = record.read_bytes()
            record.unlink()
            add(extra, "failed")
            record.write_bytes(old[:-1] + bytes([old[-1] ^ 1]))
            add(extra, "failed")
            state(friend, first, "installed")
            # The descriptor still commits to the full object when the HTTP/3 body is short.
            record.write_bytes(old[:65536])
            add(extra, "failed")
            halt(friend)
            boot(friend)
            profile(friend, "bob", False)
            state(friend, first, "installed")
            assert pong.garden("build", friend, extra, check=False).returncode
            record.write_bytes(old)
            add(extra, "installed")
            halt(author)
            halt(friend)
        boot(friend, online=False)
        state(friend, first, "installed")
        pong.src(friend, "drop", extra)
        state(friend, extra, "absent")
        assert pong.garden("build", friend, extra, check=False).returncode
        assert "installed locally" in pong.src(friend, "add", extra)
        assert "exited with 0" in pong.garden("run", friend, "-w", "15", extra).stdout
        for root, name, payload in [(extra, "bodies.main", large), (first, "gradient.main", shader)]:
            pong.garden("build", friend, root)
            path = build / "pins" / root
            image = (path / "program.g.bin").read_bytes()
            emitted = subprocess.check_output([build / "lang", "build", path / "src", name])
            slots = subprocess.check_output([build / "lang", "assets", path / "src", name], text=True)
            assert len(slots.splitlines()) == (2 if root == extra else 1) and "UNUSED" not in slots
            assert payload not in image and payload not in emitted
            if root == extra:
                assert len(image) < len(large) and len(emitted) < len(large)
            print(f"{name} source {root}, executable {hashlib.sha256(image).hexdigest()}, "
                  f"{len(image)} executable bytes, {len(emitted)} C bytes", flush=True)
        halt(friend)
        # A missing private subtree must not revoke this disk's public receipts.
        boot(friend, online=False, stale_grant=True)
        assert "exited with 0" in pong.garden("run", friend, "-w", "15", extra).stdout
        halt(friend)
        # The direct GPU grant is a boot role, as in tests/resource-start.py.
        boot(friend, online=False, renderer=build / "pins" / first / "program.g.bin")
        adapter.wait_log(friend, b"the surface configured", 60)
        if evidence:
            time.sleep(1)
            capture(friend, evidence)
        adapter.wait_log(friend, b"sv: cell 4: exit 0:", 90)
        log = (build / f"{friend}.console").read_text()
        assert "then 1200 frames in" in log and "gpugradient: ok" in log
        print("\n".join(s for s in log.splitlines() if "gpugradient:" in s or "cell 4: exit 0:" in s))
    finally:
        for name in live:
            pong.garden("halt", name, check=False)
        for name in (author, friend):
            (build / (name + ".store.img")).unlink(missing_ok=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True)
    parser.add_argument("--capture", type=Path, help="PNG of the offline recipient's GPU window")
    args = parser.parse_args()
    os.umask(0o077)
    # Both listeners run TestGardenProfiles with their own ALPN and port.
    with tempfile.TemporaryDirectory(prefix="garden-resource-", dir="/tmp") as tmp:
        run(args.host, Path(tmp), args.capture)
