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
vault = module(Path(__file__).with_name("test-vault.py"))


def locator(data):
    descriptor = struct.pack("<8sQQQ32s", b"GRDNBLB1", len(data), 0, 0, hashlib.sha256(data).digest())
    return hashlib.sha256(descriptor).hexdigest()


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


def run(host, private, evidence, offscreen):
    tag = secrets.token_hex(3)
    author, friend = "ra" + tag, "rb" + tag
    live = set()
    fixture = repo / "tests/fixtures/source-resource"
    tree = private / "src"
    shutil.copytree(repo / "src", tree, ignore=shutil.ignore_patterns(".base"))
    shutil.copytree(fixture, tree, dirs_exist_ok=True)
    original = tree / "shaders/day.wgsl"
    shader_path = f"shaders/private-{tag}.wgsl"
    marker = ("private WGSL " + secrets.token_hex(16)).encode()
    shader = original.read_bytes() + b"\n// " + marker + b"\n"
    (tree / shader_path).write_bytes(shader)
    original.unlink()
    gradient = tree / "gradient.g"
    gradient.write_text(gradient.read_text().replace("shaders/day.wgsl", shader_path))
    shader_hash = hashlib.sha256(shader).hexdigest()
    assert bytes.fromhex(shader_hash) not in (build / "system-assets").read_bytes()
    large = hashlib.shake_256(b"Garden offline install").digest(1048536)
    for name, data in [("empty", b""), ("large", large), ("unused", b"never shared")]:
        (tree / name).write_bytes(data)
    (tree / "bodies.g").write_text(
        'resource EMPTY "empty"\nresource LARGE "large"\nresource UNUSED "unused"\n'
        'fn main = {\n  assert EMPTY.len == 0\n  assert LARGE.len == 1048536\n'
        '  let largehash = sha256 LARGE\n  let shaderhash = sha256 gradient.GRADIENT\n'
        + ''.join(f'  assert {name}[{i}] == {b}\n'
                  for name, body in [("largehash", large), ("shaderhash", shader)]
                  for i, b in enumerate(hashlib.sha256(body).digest()))
        + '  print "verified large, empty and shader assets\\n"\n}\n')
    (tree / "held.g").write_text(
        'fn main = {\n'
        '  let _, boot = endpoint tests.framebuffer.Boot\n'
        '  let records = std.input.events sys.InputRecord\n'
        '  let display = try recv boot\n  assert display.display\n'
        '  let input = try recv boot\n  assert input.input\n'
        '  print "waiting to read after collection\\n"\n'
        '  for event in records {\n'
        '    if event.kind == sys.Key && event.code == 42 && event.value == 1 then {\n'
        '      bodies.main ()\n      exit 0\n    }\n  }\n  assert false\n}\n')

    def boot(name, online=True, fs="fs.g.bin", program=None, display=False, stale_grant=False):
        cells = ["gateway.bin", "source.bin"]
        roles = ["service=0", "gateway=0", "source=1", "buildport=0"]
        if fs:
            roles += ["fs=2"]
            cells += [fs]
        if online:
            raw = bytearray(hashlib.sha256(f"offline assets {repo} {name}".encode()).digest()[:6])
            raw[0] = (raw[0] & 0xfc) | 2
            roles += [f"quic={len(cells)}", f"gardenap={len(cells) + 1}", "apsetup=1", "mac=" + raw.hex(":")]
            cells += ["quicprovider.g.bin", "gardenap.g.bin"]
        if online or fs == "fscreate.g.bin":
            roles += [f"vault={len(cells)}"]
            cells += ["vault.g.bin"]
        if fs == "fscreate.g.bin":
            roles += ["fsids=45000-45999"]
        elif name == author and fs:
            roles += ["sourceassets=1", "fsids=45000-45400"]
        if stale_grant:
            roles += ["sourceassets=999999"]
        if display:
            roles += ["display=640x400", "background=1", f"gpu={len(cells)}"]
            cells += ["gpu.bin"]
        else:
            roles += ["offscreen=1"]
        if program and not display:
            roles += [f"compositor={len(cells)}"]
        binaries = ["_build/apps/" + cell for cell in cells]
        live.add(name)
        if program:
            binaries.append(program.relative_to(repo))
        pong.garden("boot", name, *roles, *binaries)

    def profile(name, actor, enroll):
        args = ["node", repo / "host/macos/profile.mjs", build / (name + ".sock"),
                host, rport + "," + port, "garden.test", private / "tls.crt", private / (actor + ".unlock")]
        if enroll:
            args += [(private / (actor + ".id")).read_text(), private / (actor + ".seed"), actor + "@example.invalid"]
        marker = b"Garden AP enrolled" if enroll else b"Garden AP profile unlocked"
        count = adapter.count_log(name, marker)
        subprocess.run(args, check=True, timeout=25)
        adapter.wait_log(name, marker, count=count + 1)

    def halt(name):
        pong.garden("halt", name)
        live.remove(name)

    def add(root, wanted):
        if wanted == "failed":
            miss = ("fs: public asset cache miss " + locator(large)).encode()
            count = adapter.count_log(friend, miss)
        pong.src(friend, "add", root)
        if wanted == "failed":
            adapter.wait_log(friend, miss, count=count + 1)
        state(friend, root, wanted)
        if wanted == "failed":
            assert pong.garden("build", friend, root, check=False).returncode

    def publish(root):
        pong.src(author, "publish", root, "--export-public")

    try:
        blob.profiles(private)
        with ExitStack() as services:
            relay, rport = adapter.start_relay(private, host, "0")
            services.callback(relay.wait, 5)
            services.callback(relay.terminate)
            publication = services.enter_context(blob.origin(private, host, argparse.Namespace(s3_bucket=None)))
            public = Path(publication["GARDEN_TEST_PUBLIC_DIR"])
            with blob.provider(private, host, "0", publication, []) as (port, _):
                for name, actor in [(author, "alice"), (friend, "bob")]:
                    boot(name, fs=None if name == author else "fs.g.bin")
                    profile(name, actor, True)
                halt(author)
                boot(author, online=False, fs="fscreate.g.bin")
                subprocess.run(["node", repo / "host/macos/profile.mjs", build / (author + ".vault"),
                                private / "alice.unlock"], check=True, timeout=25)
                adapter.wait_log(author, b"fs: private filesystem ready", 30)
                halt(author)
                boot(author)
                profile(author, "alice", False)
                pong.src(author, "import", tree)
                first = pong.src(author, "hash", "main", "gradient.main").split()[0]
                extra = pong.src(author, "hash", "main", "bodies.main").split()[0]
                held = pong.src(author, "hash", "main", "held.main").split()[0]
                refused = pong.garden("src", author, "publish", first, check=False)
                assert refused.returncode and refused.stderr.endswith("--export-public\n"), refused
                state(friend, first, "absent")
                pong.src(friend, "add", first)
                topic = hashlib.sha256(b"garden.ap.source.topic.v1\0" + bytes.fromhex(first)).digest()
                join = (b"\x10" + topic).hex()
                deadline = time.monotonic() + 30
                while join not in (private / "capture").read_text().splitlines():
                    assert time.monotonic() < deadline, "the nonmember did not join the program's room"
                    time.sleep(.05)
                adapter.wait_log(friend, b"Garden AP joined")
                pong.status(friend, first, "fetching", 0, 0)
                assert pong.garden("build", friend, first, check=False).returncode
                halt(friend)
                hidden = [marker, shader_path.encode()]
                for digest in (shader_hash, locator(shader)):
                    raw = bytes.fromhex(digest)
                    hidden.extend((raw, digest.encode(), blob.blob_key(raw).encode()))
                frames = [bytes.fromhex(line) for line in (private / "capture").read_text().splitlines()]
                assert all(item not in frame for item in hidden for frame in frames)
                assert not any(public.iterdir())
                assert not any((private / "objects").iterdir())
                control = b"GRDNSTOR"
                assert vault.scan(build / (friend + ".store.img"), [control, *hidden]) == {control}
                print("Hash-only recipient received zero objects and zero bytes. Relay and recipient disk "
                      "contained no shader marker, path, digest or locator.", flush=True)
                publish(first)
                descriptor = public / blob.blob_key(bytes.fromhex(locator(shader)))
                record = public / blob.blob_key(bytes.fromhex(shader_hash))
                assert record.read_bytes() == shader
                assert hashlib.sha256(descriptor.read_bytes()).hexdigest() == locator(shader)
                assert set(public.iterdir()) == {descriptor, record}
                boot(friend)
                profile(friend, "bob", False)
                add(first, "installed")
                log = (build / f"{friend}.console").read_text()
                assert "public asset cache miss " + locator(shader) in log
                assert f"verified public asset {len(shader)} bytes {shader_hash}" in log
                print(f"cache miss {locator(shader)}, verified {len(shader)} bytes {shader_hash}", flush=True)
                publish(extra)
                published = {blob.blob_key(digest) for body in (shader, b"", large)
                             for digest in (bytes.fromhex(locator(body)), hashlib.sha256(body).digest())}
                assert {p.name for p in public.iterdir()} == published
                # The previous installation remains usable through each failed Add.
                record = public / blob.blob_key(hashlib.sha256(large).digest())
                old = record.read_bytes()
                record.unlink()
                add(extra, "failed")
                record.write_bytes(old[:-1] + bytes([old[-1] ^ 1]))
                add(extra, "failed")
                record.write_bytes(old[:16384])
                add(extra, "failed")
                state(friend, first, "installed")
                halt(friend)
                boot(friend)
                profile(friend, "bob", False)
                state(friend, first, "installed")
                assert pong.garden("build", friend, extra, check=False).returncode
                record.write_bytes(old)
                add(extra, "installed")
                publish(held)
                add(held, "installed")
                adapter.check_capture(private / "capture")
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
            assert len(slots.splitlines()) == (3 if root == extra else 1) and "UNUSED" not in slots
            assert payload not in image and payload not in emitted
            if root == extra:
                assert len(image) < len(large) and len(emitted) < len(large)
            print(f"{name} source {root}, executable {hashlib.sha256(image).hexdigest()}, "
                  f"{len(image)} executable bytes, {len(emitted)} C bytes", flush=True)
        halt(friend)
        # A missing private subtree must not revoke this disk's public receipts.
        boot(friend, online=False, stale_grant=True)
        assert "exited with 0" in pong.garden("run", friend, "-w", "15", extra).stdout
        pong.src(friend, "drop", extra)
        pong.src(friend, "collect")
        state(friend, first, "installed")
        pong.garden("build", friend, first)
        pong.garden("build", friend, held)
        halt(friend)
        # The direct GPU grant is a boot role, as in tests/resource-start.py.
        if not offscreen:
            boot(friend, online=False, program=build / "pins" / first / "program.g.bin", display=True)
            adapter.wait_log(friend, b"the surface configured", 60)
            if evidence:
                time.sleep(1)
                capture(friend, evidence)
            adapter.wait_log(friend, b"sv: cell 4: exit 0:", 90)
            log = (build / f"{friend}.console").read_text()
            assert "then 1200 frames in" in log and "gpugradient: ok" in log
            print("\n".join(s for s in log.splitlines() if "gpugradient:" in s or "cell 4: exit 0:" in s))
            halt(friend)
        boot(friend, online=False, program=build / "pins" / held / "program.g.bin")
        adapter.wait_log(friend, b"waiting to read after collection")
        for root in (first, held):
            pong.src(friend, "drop", root)
            state(friend, root, "absent")
        collected = pong.src(friend, "collect")
        assert int(collected.split()[0]) > 0, collected
        pong.garden("input", friend, "key 42 down")
        adapter.wait_log(friend, b"verified large, empty and shader assets")
        adapter.wait_log(friend, b"sv: cell 3: exit 0:")
        print("Running cell verified both digests offline after its last source pin was collected", flush=True)
    finally:
        for name in live:
            pong.garden("halt", name, check=False)
        for name in (author, friend):
            (build / (name + ".store.img")).unlink(missing_ok=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True)
    display = parser.add_mutually_exclusive_group()
    display.add_argument("--offscreen", action="store_true", help="run the storage checks without a GPU window")
    display.add_argument("--capture", type=Path, help="PNG of the offline recipient's GPU window")
    args = parser.parse_args()
    os.umask(0o077)
    with tempfile.TemporaryDirectory(prefix="garden-resource-", dir="/tmp") as tmp:
        run(args.host, Path(tmp), args.capture, args.offscreen)
