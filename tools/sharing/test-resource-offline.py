#!/usr/bin/env python3
"""Install a source hash whose program has blob constants and run its gradient on an isolated recipient."""
import argparse
from contextlib import ExitStack
import hashlib
import importlib.util
import os
from pathlib import Path
import secrets
import shutil
import subprocess
import sys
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
sys.path.insert(0, str(repo / "tools"))
from blobid import base58, blob_id  # noqa: E402


def locator(data):
    return blob_id(data).hex()


def ident(data):
    return base58(blob_id(data))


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


def boot_resource(live, name, role, online=True, fs="fs.g.bin", program=None, display=False, fsclient=False, compositor=False):
    cells = ["gateway.g.bin", "source.bin"]
    roles = ["service=0", "gateway=0", "source=1"]
    if fs:
        roles += ["fs=2"]
        cells += [fs]
    if online:
        mac = adapter.guest_mac(role)
        roles += [f"quic={len(cells)}", f"gardenap={len(cells) + 1}", "apsetup=1", "mac=" + mac]
        cells += ["quicprovider.g.bin", "gardenap.g.bin"]
    if online or fs == "fscreate.g.bin":
        roles += [f"vault={len(cells)}"]
        cells += ["vault.g.bin"]
    if fs == "fscreate.g.bin":
        roles += ["fsids=45000-45999"]
    if display:
        roles += ["display=640x400", "background=1", f"gpu={len(cells)}"]
        cells += ["gpu.g.bin"]
    else:
        roles += ["offscreen=1"]
    if program and not display:
        role = "fsclient" if fsclient else "compositor"
        roles += [f"{role}={len(cells)}"]
    if compositor:
        roles += [f"compositor={len(cells)}", f"gpu={len(cells) + 1}"]
        cells += ["compositor.g.bin", "gpu.g.bin"]
    binaries = ["_build/apps/" + cell for cell in cells]
    if program:
        binaries.append(program.relative_to(repo))
    adapter.boot_guest(live, name, *roles, *binaries)


def profile_resource(name, actor, enroll, host, port, private, publication):
    args = ["node", repo / "host/macos/profile.mjs", build / (name + ".sock"),
            host, port, "garden.test", private / "tls.crt", private / (actor + ".unlock")]
    if enroll:
        args += [(private / (actor + ".id")).read_text(), private / (actor + ".seed"), actor + "@example.invalid"]
    marker = b"Garden AP enrolled" if enroll else b"Garden AP profile unlocked"
    count = adapter.count_log(name, marker)
    subprocess.run(args, check=True, timeout=25, env={**os.environ, "GARDEN_BLOB_READ_BASE": publication["GARDEN_TEST_READ_BASE"]})
    adapter.wait_log(name, marker, count=count + 1)


def run(host, private, evidence, offscreen):
    tag = secrets.token_hex(3)
    author, friend = "ra" + tag, "rb" + tag
    with adapter.guest_nics(author, friend):
        run_pair(host, private, evidence, offscreen, author, friend)


def run_pair(host, private, evidence, offscreen, author, friend):
    live = []
    fixture = repo / "tests/fixtures/source-resource"
    tree = private / "src"
    shutil.copytree(repo / "src", tree, ignore=shutil.ignore_patterns(".base", "tests"))
    (tree / "tests").mkdir()
    for program in ("framebuffer.g", "gpu_gradient.g"):
        shutil.copy2(repo / "src/tests" / program, tree / "tests" / program)
    for name in ("gradient.g", "plain.g"):
        shutil.copy2(fixture / name, tree / name)
    original = fixture / "shaders/day.wgsl"
    marker = ("private WGSL " + secrets.token_hex(16)).encode()
    shader = original.read_bytes() + b"\n// " + marker + b"\n"
    # The author puts each blob from a file outside the source tree.
    blobs = private / "blobs"
    blobs.mkdir()
    (blobs / "shader.wgsl").write_bytes(shader)
    gradient = tree / "gradient.g"
    gradient.write_text(gradient.read_text().replace(ident(original.read_bytes()), ident(shader)))
    assert ident(shader) in gradient.read_text()
    shader_hash = hashlib.sha256(shader).hexdigest()
    assert blob_id(shader) not in (build / "system-assets").read_bytes()
    catalog = (repo / "src/std/paint/sdr.wgsl").read_bytes()
    (tree / "catalog.g").write_text(
        f'const SHADER str = blob "{ident(catalog)}"\nfn main = {{ assert SHADER.len > 0 }}\n')
    # Refuse the payload at END, after all G4 source objects are durable.
    # The offline retry must give an ordinary fs client a receipt as well.
    recovery = (repo / "src/std/paint/backdrop.wgsl").read_bytes()
    g4 = repo / "tests/fixtures/g4"
    shutil.copyfile(g4 / "system.g", tree / "system.g")
    (tree / "platform.g").write_text(f'const BEDROCK str = "{hashlib.sha256((build / "bedrock").read_bytes()).hexdigest()}"\n')
    child = (g4 / "child.g").read_text().replace("  try send report", "  assert IMAGE.len > 0\n  try send report")
    (tree / "child.g").write_text(f'const IMAGE str = blob "{ident(recovery)}"\n\n' + child)
    (tree / "receipt.g").write_text(
        'fn main = {\n  use std.fs\n  let tx, _ = endpoint fs.Attach\n  var root = fs.Root { tx }\n'
        f'  let id = sys.home.look.unhex "{locator(recovery)}"\n'
        '  let status, _ = fs.pin root id\n  assert status == fs.Ok\n  print "recovered blob receipt\\n"\n}\n')
    large = hashlib.shake_256(b"Garden offline install").digest(1048536)
    for name, data in [("empty", b""), ("large", large), ("unused", b"never shared")]:
        (blobs / name).write_bytes(data)
    (tree / "bodies.g").write_text(
        f'const EMPTY str = blob "{ident(b"")}"\nconst LARGE str = blob "{ident(large)}"\n'
        f'const UNUSED str = blob "{ident(b"never shared")}"\n'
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

    def boot(name, **options):
        boot_resource(live, name, "author" if name == author else "recipient", **options)

    def profile(name, actor, enroll):
        profile_resource(name, actor, enroll, host, port, private, publication)

    def halt(name):
        pong.garden("halt", name)
        live.remove(name)

    def add(root, wanted):
        if wanted == "failed":
            miss = ("fs: public blob cache miss " + locator(large)).encode()
            count = adapter.count_log(friend, miss)
        pong.src(friend, "add", root)
        if wanted == "failed":
            adapter.wait_log(friend, miss, count=count + 1)
        state(friend, root, wanted)
        if wanted == "failed":
            assert pong.garden("build", friend, root, check=False).returncode

    def publish(root):
        pong.src(author, "publish", root, "--export-public")

    origin = private / "resource-origin"
    subprocess.run(["go", "test", "-c", "-o", origin, "."], cwd=repo / "tests/quic/peer", check=True)
    try:
        blob.profiles(private)
        with ExitStack() as services:
            publication = services.enter_context(blob.origin(private, host, argparse.Namespace(s3_bucket=None),
                                                              [origin, "-test.run=^TestResourceOrigin$"]))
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
                for name in ("shader.wgsl", "empty", "large", "unused"):
                    data = (blobs / name).read_bytes()
                    put = pong.garden("blob", author, "put", blobs / name).stdout.strip()
                    assert put == ident(data), (name, put)
                pong.src(author, "import", tree)
                first = pong.src(author, "hash", "main", "gradient.main").split()[0]
                extra = pong.src(author, "hash", "main", "bodies.main").split()[0]
                held = pong.src(author, "hash", "main", "held.main").split()[0]
                refused = pong.garden("src", author, "publish", first, check=False)
                assert refused.returncode and refused.stderr.endswith("--export-public\n"), refused
                state(friend, first, "absent")
                joins = adapter.count_log(friend, b"Garden AP joined")
                pong.src(friend, "add", first)
                topic = hashlib.sha256(b"garden.ap.source.topic.v1\0" + bytes.fromhex(first)).digest()

                def room_sends():
                    frames = (bytes.fromhex(line) for line in (private / "capture").read_text().splitlines())
                    return [f for f in frames if f[:33] == bytes([32]) + topic]

                # Joining precedes discovery. Wait for the relay to receive the
                # recipient's actual broadcast before inspecting its outcome.
                deadline = time.monotonic() + 30
                while not room_sends():
                    assert time.monotonic() < deadline, "the relay never saw the nonmember ask for this program"
                    time.sleep(.05)
                adapter.wait_log(friend, b"Garden AP joined", count=joins + 1)
                pong.status(friend, first, "fetching", 0, 0)
                assert pong.garden("build", friend, first, check=False).returncode
                halt(friend)
                sends = room_sends()
                assert sends and all(len(f) == 75 and f[33:49] == bytes(16) for f in sends), "unexpected offer"
                hidden = [marker, ident(shader).encode()]
                for digest in (shader_hash, locator(shader)):
                    raw = bytes.fromhex(digest)
                    hidden.extend((raw, digest.encode(), blob.blob_key(raw).encode()))
                frames = [bytes.fromhex(line) for line in (private / "capture").read_text().splitlines()]
                # Both accounts join discovery. The only other Join must
                # be the recipient asking for this root. Include all of
                # the owner's imports, hashing and failed publish attempts.
                discovery = {adapter.instance_topic(private, actor) for actor in ("alice", "bob")}
                joins = [f[1:] for f in frames if f[0] == 0x10 and f[1:] not in discovery]
                assert joins == [topic], f"unexpected joins before export: {joins}"
                assert all(item not in frame for item in hidden for frame in frames)
                assert not any(public.iterdir())
                assert not any((private / "objects").iterdir())
                control = b"GRDNSTOR"
                assert vault.scan(build / (friend + ".store.img"), [control, *hidden]) == {control}
                print("Hash-only recipient received zero objects and zero bytes. Relay and recipient disk "
                      "contained no shader marker, digest or Blob ID.", flush=True)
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
                assert "public blob cache miss " + locator(shader) in log
                assert f"verified public blob {len(shader)} bytes {locator(shader)}" in log
                print(f"cache miss and verified {len(shader)} bytes of {ident(shader)}", flush=True)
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
                record.write_bytes(old)
                cut = private / "cut-body"
                cut.write_text(record.name)
                add(extra, "failed")
                assert (private / "cut-served").read_text() == record.name
                state(friend, first, "installed")
                halt(friend)
                boot(friend)
                profile(friend, "bob", False)
                state(friend, first, "installed")
                assert pong.garden("build", friend, extra, check=False).returncode
                cut.unlink()
                add(extra, "installed")
                publish(held)
                add(held, "installed")
                bundled = pong.src(author, "hash", "main", "catalog.main").split()[0]
                pong.src(author, "publish", bundled)
                add(bundled, "installed")
                verified = f"verified public blob {len(catalog)} bytes {locator(catalog)}"
                adapter.wait_log(friend, verified.encode())
                log = (build / f"{friend}.console").read_text()
                miss = "fs: public blob cache miss " + locator(catalog)
                assert miss in log and verified in log.split(miss, 1)[1]
                pong.src(friend, "drop", bundled)
                adapter.check_capture(private / "capture", discovery)
                system = pong.src(author, "hash", "main", "system.main").split()[0]
                pong.src(author, "publish", system)
                (public / blob.blob_key(hashlib.sha256(recovery).digest())).unlink()
                pong.src(friend, "add", system)
                state(friend, system, "failed")
                # A live AP retry still needs its verified read origin.
                assert pong.src(friend, "add", system) == "fetching"
                state(friend, system, "failed")
            halt(author)
            halt(friend)
        offline = pong.garden("boot", friend, "network=0", system).stdout
        assert "no slot holds" in offline and "source missing" not in offline and "G root ready" in offline, offline
        with tempfile.TemporaryDirectory(dir=build) as dirname:
            probe = Path(dirname)
            with (probe / "receipt.c").open("wb") as stream:
                subprocess.run([build / "lang", "build", tree, "receipt.main"], stdout=stream, check=True)
            subprocess.run([build / "app-backend", "--direct", build / "app.env", probe / "receipt.c", probe], check=True)
            boot(friend, online=False, program=probe / "app.bin", fsclient=True)
            state(friend, system, "installed")
            adapter.wait_log(friend, b"recovered blob receipt")
            print("Offline G4 recovery committed a receipt readable with std.fs.pin", flush=True)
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
            assert len(slots.splitlines()) == (3 if root == extra else 1) and ident(b"never shared") not in slots
            assert payload not in image and payload not in emitted
            if root == extra:
                assert len(image) < len(large) and len(emitted) < len(large)
            print(f"{name} source {root}, executable {hashlib.sha256(image).hexdigest()}, "
                  f"{len(image)} executable bytes, {len(emitted)} C bytes", flush=True)
        halt(friend)
        # Another offline boot keeps this disk's public receipts.
        boot(friend, online=False)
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
            adapter.wait_log(friend, b"bedrock: cell 4: exit 0:", 90)
            log = (build / f"{friend}.console").read_text()
            assert "then 1200 frames in" in log and "gpu_gradient: ok" in log
            print("\n".join(s for s in log.splitlines() if "gpu_gradient:" in s or "cell 4: exit 0:" in s))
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
        adapter.wait_log(friend, b"bedrock: cell 3: exit 0:")
        print("Running cell verified both digests offline after its last source pin was collected", flush=True)
    finally:
        adapter.halt_guests(live)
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
    with tempfile.TemporaryDirectory(prefix="garden-resource-") as tmp:
        run(args.host, Path(tmp), args.capture, args.offscreen)
