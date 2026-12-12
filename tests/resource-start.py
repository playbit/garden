#!/usr/bin/env python3
"""Start programs with blob constants on disposable instances, including a real GPU surface."""
from collections import Counter
import hashlib
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
FIXTURE = ROOT / "tests/fixtures/source-resource"
MARK = "probe: blob initializer ran"
sys.path.insert(0, str(ROOT / "tools"))
from blobid import base58, blob_id  # noqa: E402


def ident(data):
    return base58(blob_id(data))


def main():
    name = "gr" + uuid.uuid4().hex[:8]
    console = BUILD / (name + ".console")

    def garden(op, *args, ok=True, stdin=None):
        r = subprocess.run([BUILD / "garden", op, "-n", name, *args], cwd=ROOT,
                           input=stdin, text=True, capture_output=True, timeout=150)
        assert ok is None or (r.returncode == 0) == ok, (op, args, r.returncode, r.stdout, r.stderr)
        return (r.stdout + r.stderr).strip()

    def put(path):
        out = garden("blob", "put", path)
        assert out == ident(path.read_bytes()), (path, out)
        return out

    def read(blob):
        r = subprocess.run([BUILD / "garden", "blob", "-n", name, "read", blob], cwd=ROOT,
                           capture_output=True, timeout=150, check=True)
        return r.stdout

    def boot(*opts, compiler=False, renderer=None, extra=None, filesystem=True, source=True):
        screen = ["offscreen=1"] if renderer is None else ["display=640x400", "background=1", "gpu=3"]
        assert source or (filesystem and renderer is None)
        roles = ["gateway=0"] + (["source=1"] if source else []) + ([f"fs={1 + source}"] if filesystem else [])
        binaries = ["_build/apps/gateway.g.bin"] + (["_build/apps/source.bin"] if source else [])
        binaries += ["_build/apps/fs.g.bin"] if filesystem else []
        if renderer is not None:
            binaries += ["_build/apps/gpu.g.bin", renderer.resolve().relative_to(ROOT)]
        if extra is not None:
            binaries.append(extra.relative_to(ROOT))
        garden("boot", "service=0", *screen, *([] if compiler else ["buildport=0"]), *opts,
               *roles, *binaries)

    def wait_log(marker, seconds=130):
        until = time.monotonic() + seconds
        while time.monotonic() < until:
            log = console.read_text(errors="replace").replace("\r", "")
            if marker in log:
                return log
            time.sleep(.1)
        raise AssertionError(console.read_text(errors="replace")[-6000:])

    def success(op, *args):
        out = garden(op, "-w", "15", *args)
        assert "exited with 0" in out, out

    def refused(op, *args):
        at = console.stat().st_size
        out = garden(op, *args, ok=False)
        assert "refused" in out.lower() or "error" in out.lower(), out
        new = console.read_bytes()[at:]
        assert MARK.encode() not in new and b"probe: verified" not in new, new
        return out

    def at_ref(entry, commit):
        out = garden("build", entry, commit)
        files = list((BUILD / "at" / commit).rglob(entry.split(".")[0] + ".g.bin"))
        assert len(files) == 1, (out, files)
        return files[0]

    # many_blobs, spawned_readers, large_blob and catalog_refusal each import
    # a directory of their own files alone, with .base the whole tree's
    # commit. That is no delta: an import replaces the tree (docs/source.md
    # 7), so main then holds those files, the earlier imports' merged in,
    # and no prelude.g. Their prints are literals alone, one write that
    # needs none of the prelude's printers; a print of a number would be
    # refused, E007 for printbytes, unless the whole tree came with it.
    def many_blobs(temp, base):
        # Every slot a program may have, each from the store: 60 distinct
        # 512 KiB blobs, 30 MiB that no cell copies. The program reads the
        # first and the last byte of each where the store's blocks are mapped,
        # then the first blob's again: 60 extents open at once, each an
        # object of the slot's share of memory while the cell has it open.
        tree = temp / "many"
        tree.mkdir()
        (tree / ".base").write_text(base + "\n")
        ids = []
        for i in range(60):
            payload = temp / "payload"
            payload.write_bytes(bytes([i]) + bytes(512 * 1024 - 2) + bytes([255 - i]))
            ids.append(put(payload))
        (tree / "heavy.g").write_text(
            ''.join(f'const R{i} str = blob "{blob}"\n' for i, blob in enumerate(ids))
            + 'fn main = {\n'
            + ''.join(f'  assert R{i}.len == 524288 && int R{i}[0] == {i} && int R{i}[524287] == {255 - i}\n'
                      for i in range(60))
            + '  assert int R0[0] == 0 && int R0[524287] == 255\n'
            + '  print "heavy: 60 blobs read\\n"\n}\n')
        garden("src", "import", tree)
        success("run", "heavy.main", (tree / ".base").read_text().strip())
        wait_log("heavy: 60 blobs read")

    def spawned_readers(temp, base):
        # A cell maps a store blob at its first use, so a cell a program
        # spawns pays its spawner's slot only for the blobs it uses. 16
        # blobs of 16 MiB and a byte, two extents each, whose ids a cell
        # keeps in a Memory object of the slot for each blob it maps: 8
        # cells alive at once, each reading both ends of one, fit, where
        # mapping all 16 at each cell's start took 8 times 17 objects.
        # Then one cell reads both ends of all 16, 32 extents open at once.
        tree = temp / "spread"
        tree.mkdir()
        (tree / ".base").write_text(base + "\n")
        size = (16 << 20) + 1
        ids = []
        for i in range(16):
            payload = temp / "payload"
            with payload.open("wb") as f:
                f.write(bytes([i]))
                f.truncate(size - 1)
                f.seek(size - 1)
                f.write(bytes([255 - i]))
            ids.append(put(payload))
        payload.unlink()
        readers = range(0, 16, 2)
        (tree / "spread.g").write_text(
            ''.join(f'const B{i} str = blob "{blob}"\n' for i, blob in enumerate(ids))
            + 'fn main = {\n  let done, results = channel int 8\n  let opener, gate = channel int 8\n'
            + ''.join(f'  let _ = try spawn cell reader {i} (clone gate) (clone done)\n' for i in readers)
            + '  drop gate\n  drop done\n  for _ in 0..8 { try send opener 1 }\n  drop opener\n'
            + '  var sum = 0\n  for v in results { sum = sum + v }\n'
            + f'  assert sum == {sum(i + 256 * (255 - i) for i in readers)}\n'
            + '  print "spread: 8 cells read a blob each of 16\\n"\n}\n'
            + 'fn reader slot int, gate rchan int, done wchan int = {\n'
            + '  assert try recv gate == 1\n  try send done (ends slot)\n}\n'
            + 'fn ends slot int -> int = {\n'
            + ''.join(f'  if slot == {i} then {{ return int B{i}[0] + 256 * int B{i}[{size - 1}] }}\n'
                      for i in range(16))
            + '  return -1\n}\n')
        (tree / "late.g").write_text(
            ''.join(f'const B{i} str = blob "{blob}"\n' for i, blob in enumerate(ids))
            + 'fn main = {\n  var sum = 0\n'
            + ''.join(f'  sum = sum + int B{i}[0] + 256 * int B{i}[{size - 1}]\n' for i in range(16))
            + f'  assert sum == {sum(i + 256 * (255 - i) for i in range(16))}\n'
            + '  print "late: 16 blobs read by one cell\\n"\n}\n')
        garden("src", "import", tree)
        success("run", "spread.main", (tree / ".base").read_text().strip())
        wait_log("spread: 8 cells read a blob each of 16")
        success("run", "late.main", (tree / ".base").read_text().strip())
        wait_log("late: 16 blobs read by one cell")

    def large_blob(temp, base):
        # A blob constant past half a GiB, more than one Memory may hold and
        # what a whole copy once bounded: put in pieces, read back in ranges,
        # and mapped by a program that reads its ends and each MiB's mark.
        size = 600 << 20
        payload = temp / "payload"
        piece = os.urandom(1 << 20)
        with payload.open("wb") as f:
            for i in range(600):
                f.write(bytes([i % 251]) + piece[1:])
        sha = hashlib.sha256()
        with payload.open("rb") as f:
            while chunk := f.read(1 << 20):
                sha.update(chunk)
        # One put at a time: a second, tried while this one runs, is refused
        # as busy and leaves this one whole.
        small = temp / "small"
        small.write_bytes(b"second")
        putting = subprocess.Popen([BUILD / "garden", "blob", "-n", name, "put", payload], cwd=ROOT,
                                   stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        busy = 0
        while putting.poll() is None:
            if "file system's draft" in garden("blob", "put", small, ok=None):
                busy += 1
        blob = putting.communicate(timeout=150)[0].strip()
        assert putting.returncode == 0 and busy > 0, (putting.returncode, blob, busy)
        assert put(small) == ident(b"second")
        assert blob == base58(hashlib.sha256(
            b"GRDNBLB1" + struct.pack("<QQQ", size, 0, 0) + sha.digest()).digest()), blob
        back = temp / "back"
        with back.open("wb") as f:
            subprocess.run([BUILD / "garden", "blob", "-n", name, "read", blob], cwd=ROOT,
                           stdout=f, timeout=150, check=True)
        assert subprocess.run(["cmp", payload, back]).returncode == 0
        back.unlink()
        payload.unlink()
        tree = temp / "large"
        tree.mkdir()
        (tree / ".base").write_text(base + "\n")
        (tree / "large.g").write_text(
            f'const BODY str = blob "{blob}"\n'
            'fn main = {\n'
            f'  assert BODY.len == {size} && int BODY[{size - 1}] == {piece[-1]}\n'
            '  var i = 0\n'
            '  while i < 600 {\n'
            '    assert int BODY[i * 1048576] == i % 251\n'
            '    i = i + 1\n'
            '  }\n'
            '  print "large: 600 MiB mapped\\n"\n}\n')
        garden("src", "import", tree)
        success("run", "large.main", (tree / ".base").read_text().strip())
        wait_log("large: 600 MiB mapped")

    def catalog_refusal(temp, base):
        # A program of the boot line with a blob this instance lacks.
        tree = temp / "absent"
        tree.mkdir()
        (tree / ".base").write_text(base + "\n")
        (tree / "absent.g").write_text(
            f'const GONE str = blob "{ident(b"no instance was given these bytes")}"\n'
            'fn main = {\n  let out, _ = endpoint int\n  assert GONE.len == 33\n  try send out 1\n}\n')
        garden("src", "import", tree)
        target = at_ref("absent.main", (tree / ".base").read_text().strip())
        interface = target.read_bytes()[-140:]
        assert interface[:8] == b"GRNPRG1\0"
        # G exposes an optional cell. Use the raw ABI to assert the exact
        # refusal and that the endpoint still belongs to the caller.
        (temp / "target.h").write_text(
            "static const struct sys_program_key target = {"
            + ", ".join("{" + ",".join(map(str, digest)) + "}"
                        for digest in (interface[8:40], interface[40:72])) + "};\n")
        caller = temp / "catalog-refused.c"
        shutil.copyfile(ROOT / "tests/fixtures/catalog-refused.c", caller)
        subprocess.run([BUILD / "app-backend", "--direct", BUILD / "app.env", caller, temp],
                       cwd=ROOT, check=True)
        return target, temp / "app.bin"

    def render(binary, label):
        boot(renderer=binary)
        wait_log("gpu_gradient: ok")
        log = wait_log("bedrock: cell 4: exit 0:")
        assert "the surface configured" in log and "gpu_gradient: FAILED" not in log, log[-6000:]
        assert "then 1200 frames in" in log, log[-4000:]
        garden("halt")
        print(f"{label}: 1,200 measured frames, gradient exited 0", flush=True)

    try:
        with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
            temp = Path(tmp)
            tree = temp / "src"
            shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns(".base"))
            shutil.copytree(FIXTURE, tree, dirs_exist_ok=True)
            shader = tree / "shaders/day.wgsl"
            first_bytes = shader.read_bytes()
            assert len(first_bytes) == 530
            shader_id = ident(first_bytes)
            assert (FIXTURE / "slots.txt").read_text() == f"0 {shader_id}\n"
            assert f'blob "{shader_id}"' in (tree / "gradient.g").read_text()
            assert subprocess.check_output([BUILD / "lang", "blob", shader], text=True).strip() == shader_id
            empty = temp / "empty"
            empty.write_bytes(b"")
            # Bytes no instance has until the test puts them.
            lost = temp / "lost"
            lost.write_bytes(b"lost blob " + uuid.uuid4().hex.encode())
            (tree / "other.g").write_text(
                f'const DATA str = blob "{ident(b"")}"\nfn main = {{\n  assert DATA.len == 0\n}}\n')
            (tree / "lost.g").write_text(
                f'const LOST str = blob "{ident(lost.read_bytes())}"\nfn main = {{\n'
                f'  assert LOST.len == {len(lost.read_bytes())}\n  print "lost: found\\n"\n}}\n')
            (tree / "kid.g").write_text(
                'persist calls int\nfn main = {\n  let out, _ = endpoint int\n'
                '  calls = calls + 1\n  try send out (int gradient.GRADIENT[1])\n}\n')
            (tree / "parent.g").write_text(
                'fn main = {\n  let out, inbox = channel int\n'
                '  let _ = try spawn prog kid.main "reader" out\n'
                '  assert (try recv inbox) == 64\n  print "parent: named child read @\\n"\n}\n')

            def probe(payload):
                digits = hashlib.sha256(payload).digest()
                (tree / "probe.g").write_text(
                    f'const EMPTY str = blob "{ident(b"")}"\nglobal size int = initialize ()\n'
                    f'fn initialize -> int = {{\n  print "{MARK}\\n"\n'
                    '  assert EMPTY.len == 0\n  return gradient.GRADIENT.len\n}\n'
                    f'fn main = {{\n  assert size == {len(payload)}\n  let hash = sha256 gradient.GRADIENT\n'
                    + ''.join(f'  assert hash[{i}] == {b}\n' for i, b in enumerate(digits))
                    + '  print "probe: verified\\n"\n}\n')

            probe(first_bytes)
            boot(compiler=True)
            # A put prints the id lang blob prints, twice the same; a read returns the bytes.
            assert put(shader) == shader_id and put(shader) == shader_id
            assert read(shader_id) == first_bytes
            assert put(empty) == ident(b"") and read(ident(b"")) == b""
            # A put and a read go a piece at a time, so no cell's memory
            # bounds them: 5 MiB and 64 MiB on this 2 GiB guest.
            large = temp / "large"
            large.write_bytes(os.urandom(5 << 20))
            large_id = put(large)
            expected = large.read_bytes()

            # Pause two real CLI streams at their first output window. Each
            # socket keeps its own grant even while another client disconnects.
            def spaces():
                return Counter(re.findall(r"^slot \d+: Space .*?, object (\d+),",
                                          garden("caps", "1"), re.MULTILINE))

            before = spaces()
            cmd = [BUILD / "garden", "blob", "-n", name, "read", large_id]
            with subprocess.Popen(cmd, stdout=subprocess.PIPE) as first_read, \
                 subprocess.Popen(cmd, stdout=subprocess.PIPE) as second_read:
                try:
                    assert first_read.stdout.read(1) == second_read.stdout.read(1) == expected[:1]
                    held = spaces() - before
                    assert len(held) == 1 and sum(held.values()) == 2, held
                    first_read.terminate()
                    first_read.wait(timeout=10)
                    # The disconnect and inspect have separate broker turns.
                    for _ in range(32):
                        if sum((spaces() - before).values()) == 1:
                            break
                    else:
                        raise AssertionError("disconnected blob reader retained its grant")
                    assert expected[:1] + second_read.stdout.read() == expected
                    assert second_read.wait(timeout=15) == 0
                finally:
                    for proc in (first_read, second_read):
                        if proc.poll() is None:
                            proc.kill()
            assert spaces() == before
            print("Two stalled CLI streams held two grants; disconnect and EOF released one each", flush=True)
            large.write_bytes(bytes(64 << 20))
            assert read(put(large)) == bytes(64 << 20)
            large.unlink()
            out = garden("blob", "read", ident(lost.read_bytes()), ok=False)
            assert "has no blob" in out, out
            garden("src", "import", tree)
            first = (tree / ".base").read_text().strip()
            slots = subprocess.check_output([BUILD / "lang", "assets", tree, "gradient.main"], text=True)
            assert slots == (FIXTURE / "slots.txt").read_text(), slots
            both = sorted([blob_id(b""), blob_id(first_bytes)])
            listed = subprocess.check_output([BUILD / "lang", "assets", tree, "probe.main"], text=True)
            assert listed == "".join(f"{i} {base58(b)}\n" for i, b in enumerate(both)), listed
            generated = subprocess.check_output([BUILD / "lang", "build", tree, "gradient.main"])
            ref_render = at_ref("gradient.main", first)
            checkout = temp / "checkout"
            checkout.mkdir()
            (checkout / "gradient.c").write_bytes(generated)
            subprocess.run([BUILD / "app-backend", "--direct", BUILD / "app.env",
                            checkout / "gradient.c", checkout], cwd=ROOT, check=True)
            reference = (checkout / "app.bin").read_bytes()
            assert ref_render.read_bytes() == reference
            guest_render = Path(garden("src", "build", "gradient.main", first))
            assert guest_render.read_bytes() == reference, "checkout and guest images differ"
            print(f"checkout and guest gradient SHA-256 {hashlib.sha256(reference).hexdigest()}", flush=True)
            for data in [generated, reference]:
                assert first_bytes not in data and b"@builtin(vertex_index)" not in data
            success("load", at_ref("other.main", first))
            app = at_ref("probe.main", first)
            success("load", app)
            cached = hashlib.sha256(app.read_bytes()).hexdigest()
            candidate = garden("src", "hash", first, "gradient.main").split()[0]
            installed = garden("src", "hash", first, "probe.main").split()[0]
            # A hash is buildable once its verified program has a local pin.
            assert "no verified program pinned" in garden("build", installed, ok=False)
            success("run", installed)
            assert garden("src", "status", installed).startswith("on-demand ")
            assert "installed" in garden("src", "add", installed)
            assert "program.g.bin" in garden("build", installed)
            success("run", installed)
            child = at_ref("kid.main", first)
            success("load", Path(garden("src", "build", "probe.main", first)))

            # The manifest: count 32-byte Blob IDs in bytewise order, then a
            # 16-byte footer, before the program trailer (cell/sys.h).
            image = bytearray(app.read_bytes())
            footer = image.rindex(b"GRNAS02\0")
            count, reserved = struct.unpack_from("<II", image, footer + 8)
            begin = footer - count * 32
            assert count == 2 and reserved == 0 and image[begin:footer] == b"".join(both)
            # The manifest, not the header bit, names what a start needs.
            unmarked = bytearray(image)
            unmarked[4] &= ~2
            stripped = temp / "unmarked.bin"
            stripped.write_bytes(unmarked)
            success("load", stripped)
            # Slots out of bytewise order are no manifest: a marked image is refused.
            swapped = bytearray(image)
            swapped[begin:footer] = image[begin + 32:footer] + image[begin:begin + 32]
            wrong = temp / "swapped.bin"
            wrong.write_bytes(swapped)
            refused("load", wrong)
            # A wrong id names a blob that exists nowhere: refused before any initializer.
            unknown = bytearray(image)
            unknown[begin + 63] ^= 1
            wrong.write_bytes(unknown)
            refused("load", wrong)

            # A program whose blob the instance lacks is refused cleanly, and
            # the same binary starts after a put, with no rebuild.
            lost_app = at_ref("lost.main", first)
            lost_hash = garden("src", "hash", first, "lost.main").split()[0]
            out = refused("load", lost_app)
            assert b"lost: found" not in console.read_bytes()
            refusal = garden("src", "add", lost_hash, ok=False)
            assert "cannot verify the program's local blobs" in refusal, refusal
            put(lost)
            success("load", lost_app)
            assert "installed locally" in garden("src", "add", lost_hash)

            # A restarted filesystem serves the same public blobs.
            garden("stop", "-w", "5", "2")
            success("start", cached, "after-fs-restart")

            # New bytes are a new id, a new program.
            revised = first_bytes.replace(b"r, g, b, 1.0", b"b, r, g, 1.0")
            assert revised != first_bytes
            shader.write_bytes(revised)
            revised_id = put(shader)
            assert revised_id != shader_id
            declaration = tree / "gradient.g"
            declaration.write_text(declaration.read_text().replace(shader_id, revised_id))
            probe(revised)
            garden("src", "import", tree)
            second = (tree / ".base").read_text().strip()
            assert second != first
            assert garden("src", "hash", second, "gradient.main") != garden("src", "hash", first, "gradient.main")
            success("run", "probe.main", second)
            revised_render = Path(garden("src", "build", "gradient.main", second))
            assert revised_render.read_bytes() != reference
            # A build of the old revision still emits its manifest.
            assert at_ref("gradient.main", first).read_bytes() == reference
            many_blobs(temp, second)
            spawned_readers(temp, second)
            large_blob(temp, second)
            parent = at_ref("parent.main", first)
            plain_binary = at_ref("plain.main", first)
            absent, refusal_probe = catalog_refusal(temp, second)
            garden("halt")

            # Cold boot: named programs from the boot line and a cached start.
            # A named spawn of the entry whose blob is missing gets its admission error.
            boot("prog0=/garden/" + str(absent.relative_to(ROOT)),
                 "prog1=/garden/" + str(child.relative_to(ROOT)))
            success("load", refusal_probe)
            wait_log("catalog: named spawn returned RIGHTS")
            success("load", parent)
            wait_log("parent: named child read @")
            success("start", cached, "cold-hit")
            root = garden("stage", "bedrock=_build/bedrock", "init=_build/apps/init.bin",
                          "gateway=_build/apps/gateway.g.bin", "source=_build/apps/source.bin",
                          "fs=_build/apps/fs.g.bin", "fsclient=" + str(app.relative_to(ROOT)))
            root = re.search(r"staged the root ([0-9a-f]{64})", root)[1]
            garden("halt")
            # A stored root's boot-line program gets its blobs from the filesystem.
            garden("boot", "offscreen=1", "service=0", "buildport=0", "system=" + root,
                   "prog0=/garden/" + str(child.relative_to(ROOT)))
            assert "(booted from it)" in garden("roots")
            wait_log("probe: verified")
            success("load", parent)
            wait_log("parent: named child read @")
            garden("halt")

            # Source with no filesystem has only the catalog's blobs.
            boot(filesystem=False, extra=app)
            log = wait_log("is not started: required resources unavailable")
            assert MARK not in log and "probe: verified" not in log
            refused("start", cached, "no-filesystem")
            success("load", plain_binary)
            garden("halt")
            # The filesystem alone serves a start: no source cell is on its path.
            boot(source=False)
            success("start", cached, "no-source")
            garden("halt")
            # A bare run has no source at all.
            solo = subprocess.run(["./run.sh", "incognito=1", app.relative_to(ROOT)], cwd=ROOT,
                                  stdin=subprocess.DEVNULL, capture_output=True, text=True,
                                  timeout=130, check=True)
            log = (solo.stdout + solo.stderr).replace("\r", "")
            init = re.search(r"bedrock: cell (\d+) is init:", log)
            assert init and f"bedrock: cell {init[1]}: exit 1:" in log, log[-4000:]
            assert "required resources unavailable" in log and MARK not in log, log[-4000:]

            boot(compiler=True)
            assert garden("src", "status", installed).startswith("installed ")
            success("run", installed)
            assert "installed locally" in garden("src", "add", candidate)
            assert garden("src", "status", candidate).startswith("installed ")
            plain = plain_binary.read_bytes()
            classify = [BUILD / "garden", "--binary-needs-resources", temp / "tail.bin"]
            # Trailing data that merely contains the magic is not a manifest.
            (temp / "tail.bin").write_bytes(plain + b"GRNAS02\0" + bytes(8))
            assert subprocess.check_output(classify, text=True).strip() == "0"
            success("load", temp / "tail.bin")
            # The marked image must have a manifest.
            marked = bytearray(plain + b"GRNAS02\0" + bytes(8))
            marked[4] |= 2
            (temp / "tail.bin").write_bytes(marked)
            assert subprocess.run(classify, capture_output=True).returncode != 0
            refused("load", temp / "tail.bin")
            # A plausible count over a plausible id is a manifest, marked or
            # not, and its start fails closed: no instance has that blob.
            (temp / "tail.bin").write_bytes(plain + bytes(32) + struct.pack("<8sII", b"GRNAS02", 1, 0))
            assert subprocess.check_output(classify, text=True).strip() == "1"
            refused("load", temp / "tail.bin")
            garden("halt")

            render(ref_render, "checkout and guest build")
            render(revised_render, "Revised shader")
            print("Blob put and read, checked slots, tampered manifests, a missing blob put late, "
                  "filesystem restart, 60 mapped blobs, 8 spawned readers of 16 blobs, a late reader of all 16, a 600 MiB blob, cold boot, stored root, no filesystem, no source and bare run passed.", flush=True)
    finally:
        subprocess.run([BUILD / "garden", "halt", "-n", name], cwd=ROOT, capture_output=True, timeout=120)
        (BUILD / (name + ".store.img")).unlink(missing_ok=True)


if __name__ == "__main__":
    main()
