#!/usr/bin/env python3
"""Run pinned G resources on disposable instances, including a real GPU surface."""
import hashlib
from pathlib import Path
import re
import shutil
import socket
import struct
import subprocess
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
FIXTURE = ROOT / "tests/fixtures/source-resource"
MARK = "probe: resource initializer ran"


def main():
    name = "gr" + uuid.uuid4().hex[:8]
    console = BUILD / (name + ".console")

    def garden(op, *args, ok=True, stdin=None):
        r = subprocess.run([BUILD / "garden", op, "-n", name, *args], cwd=ROOT,
                           input=stdin, text=True, capture_output=True, timeout=150)
        assert (r.returncode == 0) == ok, (op, args, r.returncode, r.stdout, r.stderr)
        return (r.stdout + r.stderr).strip()

    def boot(*opts, grant=True, compiler=False, renderer=None, extra=None, filesystem="_build/apps/fs.g.bin"):
        screen = ["offscreen=1"] if renderer is None else ["display=640x400", "background=1", "gpu=3"]
        binaries = ["_build/apps/gateway.bin", "_build/apps/source.bin", filesystem]
        if renderer is not None:
            binaries += ["_build/apps/gpu.bin", renderer.resolve().relative_to(ROOT)]
        if extra is not None:
            binaries.append(extra.relative_to(ROOT))
        garden("boot", "service=0", *screen, *(["sourceassets=1"] if grant else []),
               *([] if compiler else ["buildport=0"]), *opts,
               "gateway=0", "source=1", "fs=2", *binaries)

    def wait_log(marker, seconds=60):
        until = time.monotonic() + seconds
        while time.monotonic() < until:
            log = console.read_text(errors="replace")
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

    def sdk(entry, commit):
        out = garden("build", entry, commit)
        files = list((BUILD / "at" / commit).rglob(entry.split(".")[0] + ".g.bin"))
        assert len(files) == 1, (out, files)
        return files[0]

    def source_reply(request):
        output, diagnostic = bytearray(), bytearray()
        with socket.socket(socket.AF_UNIX) as port:
            port.settimeout(15)
            port.connect(str(BUILD / (name + ".sock")))
            port.sendall(struct.pack("<II", 22, len(request)) + request)
            with port.makefile("rb") as reply:
                while True:
                    kind, size = struct.unpack("<II", reply.read(8))
                    data = reply.read(size)
                    assert len(data) == size
                    if kind == 115:  # AGENT_SOURCE_OUT
                        output.extend(data)
                    elif kind == 116:  # AGENT_SOURCE_ERR
                        diagnostic.extend(data)
                    elif kind == 107:  # AGENT_DONE
                        return struct.unpack_from("<q", data, 8)[0], output, diagnostic

    def reject_binding(binary, manifest, installed):
        # Operator SDK control request. Use an already registered B so a
        # missing row cannot account for rejection of the wrong manifest.
        request = struct.pack("<4I32s72s72s592s592s", 31, 0x80, 0, 0,
                              bytes.fromhex(binary), b"", installed.encode(), b"probe.main", manifest)
        status, _, diagnostic = source_reply(request)
        assert status != 0 and b"manifest differs from the checked program" in diagnostic, diagnostic

    def preview(root):
        # Home offers local Add only when PREVIEW returns the function name.
        request = struct.pack("<4I32s72s72s592s592s", 28, 0, 0, 0,
                              b"", b"", root.encode(), b"", b"")
        status, output, diagnostic = source_reply(request)
        assert status == 0, diagnostic
        return output

    def catalog_quota(temp, base):
        # The source cell already uses 164 MiB of its slot's share on this
        # 2 GiB guest. 120 distinct slots selecting one 512 KiB pin require
        # another 60 MiB. The tiny sibling still fits.
        tree = temp / "quota"
        tree.mkdir()
        (tree / ".base").write_text(base + "\n")
        (tree / "payload").write_bytes(bytes(512 * 1024))
        (tree / "heavy.g").write_text(
            ''.join(f'resource R{i} "payload"\n' for i in range(120))
            + 'fn main = {\n  let out, _ = endpoint int\n'
            + ''.join(f'  assert R{i}.len == 524288\n' for i in range(120))
            + '  try send out 1\n}\n')
        garden("src", "import", tree)
        target = sdk("heavy.main", (tree / ".base").read_text().strip())
        interface = target.read_bytes()[-140:]
        assert interface[:8] == b"GRNPRG1\0"
        # G exposes an optional cell. Use the raw ABI to assert the exact
        # refusal and that the endpoint still belongs to the caller.
        (temp / "target.h").write_text(
            "static const struct sys_program_key target = {"
            + ", ".join("{" + ",".join(map(str, digest)) + "}"
                        for digest in (interface[8:40], interface[40:72])) + "};\n")
        caller = temp / "catalog-full.c"
        shutil.copyfile(ROOT / "tests/fixtures/catalog-full.c", caller)
        subprocess.run([BUILD / "app-backend", "--direct", BUILD / "app.env", caller, temp],
                       cwd=ROOT, check=True)
        return target, temp / "app.bin"

    def render(binary, label):
        boot(renderer=binary)
        wait_log("gpugradient: ok")
        log = wait_log("sv: cell 4: exit 0:")
        assert "the surface configured" in log and "gpugradient: FAILED" not in log, log[-6000:]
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
            (tree / "empty").write_bytes(b"")
            (tree / "other.g").write_text(
                'resource DATA "empty"\nfn main = {\n  assert DATA.len == 0\n}\n')
            (tree / "kid.g").write_text(
                'persist calls int\nfn main = {\n  let out, _ = endpoint int\n'
                '  calls = calls + 1\n  try send out (int gradient.GRADIENT[1])\n}\n')
            (tree / "parent.g").write_text(
                'fn main = {\n  let out, inbox = channel int\n'
                '  let _ = try spawn (prog kid.main) "reader" out\n'
                '  assert (try recv inbox) == 64\n  print "parent: named child read @\\n"\n}\n')

            (tree / "full.g").write_text(
                'fn main = {\n  let m = try memcreate 2097152\n  drop m\n}\n')
            (tree / "charged.g").write_text(
                'fn main = {\n  assert gradient.GRADIENT.len == 530\n'
                '  if let _ = memcreate 2097152 then panic "uncharged startup memory\\n"\n'
                '  let m = try memcreate 1048576\n  drop m\n}\n')

            def probe(payload):
                digits = hashlib.sha256(payload).digest()
                (tree / "probe.g").write_text(
                    'resource EMPTY "empty"\nglobal size int = initialize ()\n'
                    f'fn initialize -> int = {{\n  print "{MARK}\\n"\n'
                    '  assert EMPTY.len == 0\n  return gradient.GRADIENT.len\n}\n'
                    f'fn main = {{\n  assert size == {len(payload)}\n  let hash = sha256 gradient.GRADIENT\n'
                    + ''.join(f'  assert hash[{i}] == {b}\n' for i, b in enumerate(digits))
                    + '  print "probe: verified\\n"\n}\n')

            probe(first_bytes)
            boot("fsids=41000-41400", compiler=True)
            garden("src", "import", tree)
            first = (tree / ".base").read_text().strip()
            slots = subprocess.check_output([BUILD / "lang", "assets", tree, "gradient.main"], text=True)
            assert slots == (FIXTURE / "slots.txt").read_text(), slots
            generated = subprocess.check_output([BUILD / "lang", "build", tree, "gradient.main"])
            sdk_render = sdk("gradient.main", first)
            original_sdk = sdk_render.read_bytes()
            guest_render = Path(garden("src", "build", "gradient.main", first))
            assert guest_render.read_bytes() == original_sdk, "SDK and in-instance images differ"
            for label, binary in [("SDK", sdk_render), ("In-instance", guest_render)]:
                print(f"{label} gradient SHA-256 {hashlib.sha256(binary.read_bytes()).hexdigest()}", flush=True)
            for data in [generated, sdk_render.read_bytes(), guest_render.read_bytes()]:
                assert first_bytes not in data and b"@builtin(vertex_index)" not in data
            success("load", sdk("other.main", first))
            app = sdk("probe.main", first)
            success("load", app)
            cached = hashlib.sha256(app.read_bytes()).hexdigest()
            success("load", sdk("full.main", first), "ram=2")
            success("load", sdk("charged.main", first), "ram=2")
            candidate = garden("src", "hash", first, "gradient.main").split()[0]
            named_candidate = garden("src", "hash", first, "parent.main").split()[0]
            installed = garden("src", "hash", first, "probe.main").split()[0]
            assert "installed" in garden("src", "add", installed)
            assert "program.g.bin" in garden("build", installed)
            success("run", installed)
            child = sdk("kid.main", first)
            success("load", Path(garden("src", "build", "probe.main", first)))
            image = bytearray(app.read_bytes())
            stripped = temp / "unmarked.bin"
            unmarked = bytearray(image)
            unmarked[4] &= ~2
            stripped.write_bytes(unmarked)
            refused("load", stripped)
            footer = image.rindex(b"GRNAS01\0")
            count, reserved = struct.unpack_from("<II", image, footer + 8)
            assert count == 2 and reserved == 0
            # Swap the two checked slots while keeping the code and program trailer intact.
            slot_bytes = 40
            begin = footer - count * slot_bytes
            image[begin:footer] = image[begin + slot_bytes:footer] + image[begin:begin + slot_bytes]
            digest = hashlib.sha256(image[begin:footer + 48]).hexdigest().encode()
            reject_binding(cached, digest, installed)
            wrong = temp / "mismatch.bin"
            wrong.write_bytes(image)
            refused("load", wrong)

            # A different logical pathname with the same checked bytes has
            # the same semantic P. Each binary keeps its own pin lookup.
            other = tree / "shaders/copy.wgsl"
            other.write_bytes(first_bytes)
            declaration = tree / "gradient.g"
            original_text = declaration.read_text()
            declaration.write_text(original_text.replace("shaders/day.wgsl", "shaders/copy.wgsl"))
            garden("src", "import", tree)
            moved = (tree / ".base").read_text().strip()
            assert moved != first
            moved_app = sdk("probe.main", moved)
            moved_image = moved_app.read_bytes()
            assert moved_image != app.read_bytes()
            moved_footer = moved_image.rindex(b"GRNAS01\0")
            assert moved_image[moved_footer+16:moved_footer+48] != image[footer+16:footer+48]
            assert (garden("src", "hash", moved, "probe.main").split()[1]
                    == garden("src", "hash", first, "probe.main").split()[1])
            success("load", moved_app)
            success("load", Path(garden("src", "build", "probe.main", moved)))
            success("start", cached, "original-path")
            declaration.write_text(original_text)
            other.unlink()
            garden("src", "import", tree)
            revised = first_bytes.replace(b"r, g, b, 1.0", b"b, r, g, 1.0")
            assert revised != first_bytes
            shader.write_bytes(revised)
            garden("src", "save", "mirror", uuid.uuid4().hex, "gradient.GRADIENT",
                   stdin=revised.decode())
            probe(revised)
            garden("src", "put", "mirror", "probe", stdin=(tree / "probe.g").read_text())
            second = garden("src", "commit", "mirror", "Change gradient colors")
            assert second != first
            success("run", "probe.main", second)
            revised_render = Path(garden("src", "build", "gradient.main", second))
            assert revised_render.read_bytes() != original_sdk
            shader.unlink()
            success("start", cached, "earlier-hit")
            # A build of the old revision still emits its manifest after the authoring edit.
            assert sdk("gradient.main", first).read_bytes() == original_sdk
            rebuilt = Path(garden("src", "build", "gradient.main", first))
            assert rebuilt == guest_render
            garden("stop", "-w", "5", "2")
            success("start", cached, "after-fs-restart")
            large, quota_probe = catalog_quota(temp, second)
            garden("halt")
            # The fixture retires the selection after mapping a slot. Init is
            # still waiting on Source when Source asks it for a fresh grant.
            boot("fsids=53400-53499", filesystem="_build/tests/fspinhandoff.g.bin")
            success("start", cached, "renew-working-tree")
            assert wait_log("fs: retired Source grant during resource launch").count(
                "fs: retired Source grant during resource launch") == 1
            garden("halt")
            render(sdk_render, "SDK")
            render(guest_render, "In-instance build")
            render(revised_render, "Rebound shader")
            boot("prog0=/garden/" + str(large.relative_to(ROOT)),
                 "prog1=/garden/" + str(child.relative_to(ROOT)))
            success("load", quota_probe)
            wait_log("catalog: named spawn returned FULL")
            success("run", "parent.main", first)
            wait_log("parent: named child read @")
            success("start", cached, "cold-hit")
            root = garden("stage", "sv=_build/sv", "init=_build/apps/init.bin",
                          "gateway=_build/apps/gateway.bin", "source=_build/apps/source.bin",
                          "fs=_build/apps/fs.g.bin", "fsclient=" + str(app.relative_to(ROOT)))
            root = re.search(r"staged the root ([0-9a-f]{64})", root)[1]
            garden("halt")
            garden("boot", "offscreen=1", "service=0", "buildport=0", "system=" + root,
                   "sourceassets=1", "prog0=/garden/" + str(child.relative_to(ROOT)))
            assert "(booted from it)" in garden("roots")
            wait_log("probe: verified")
            success("run", "parent.main", first)
            wait_log("parent: named child read @")
            garden("halt")
            boot(grant=False, extra=app)
            log = wait_log("is not started: required resources unavailable")
            assert MARK not in log and "probe: verified" not in log
            refused("start", cached, "no-grant")
            solo = subprocess.run(["./run.sh", "incognito=1", app.relative_to(ROOT)], cwd=ROOT,
                                  capture_output=True, text=True, timeout=90, check=True)
            log = solo.stdout + solo.stderr
            init = re.search(r"sv: cell (\d+) is init:", log)
            assert init and f"sv: cell {init[1]}: exit 1:" in log, log[-4000:]
            assert "required resources unavailable" in log and MARK not in log, log[-4000:]
            for target in (candidate, named_candidate):
                assert garden("src", "status", target).startswith("absent ")
                refusal = garden("src", "add", target, ok=False)
                assert "cannot verify local resource pins" in refusal, refusal
                assert garden("src", "status", target).startswith("failed ")
            plain = garden("src", "hash", first, "plain.main").split()[0]
            assert "installed locally" in garden("src", "add", plain)
            success("run", "plain.main", first)
            # An unmarked image may end in ordinary data containing the magic.
            legacy = temp / "footer-literal.bin"
            legacy.write_bytes(sdk("plain.main", first).read_bytes() + b"GRNAS01\0" + bytes(40))
            success("load", legacy)
            # A plausible count can also be ordinary data. Both parsers must
            # disregard an impossible slot size unless the image requires slots.
            footer = struct.pack("<8sII32s", b"GRNAS01", 1, 0, bytes(32))
            raw = bytearray(sdk("plain.main", first).read_bytes())
            raw += struct.pack("<Q32s", 2**64 - 1, bytes(32)) + footer
            legacy.write_bytes(raw)
            classify = [BUILD / "garden", "--binary-needs-resources", legacy]
            assert subprocess.check_output(classify, text=True).strip() == "0"
            success("load", legacy)
            raw[4] |= 2
            legacy.write_bytes(raw)
            assert subprocess.run(classify, capture_output=True).returncode != 0
            refused("load", legacy)
            garden("halt")
            # Repair a previous private installation without its author grant.
            boot("peer=1", grant=False)
            with socket.socket(socket.AF_UNIX) as peer:
                peer.settimeout(5)
                peer.connect(str(BUILD / (name + ".peer.sock")))
                assert preview(installed) == b""
                added = garden("src", "add", installed)
                assert "fetching" in added.splitlines(), added
                assert garden("src", "status", installed).startswith("fetching ")
                wire = bytearray()
                while wire.count(0xc0) < 2:
                    part = peer.recv(128)
                    assert part
                    wire.extend(part)
                get = wire[1:-1].replace(b"\xdb\xdc", b"\xc0").replace(b"\xdb\xdd", b"\xdb")
                assert get[:4] == bytes([42, 0, 2, 1]) and get[12:] == bytes.fromhex(installed)
                refused_frame = bytes([10, 0, 2, 6]) + get[4:12]
                escaped = refused_frame.replace(b"\xdb", b"\xdb\xdd").replace(b"\xc0", b"\xdb\xdc")
                peer.sendall(b"\xc0" + escaped + b"\xc0")
                wait_log("source: fetch failed")
                assert garden("src", "status", installed).startswith("failed ")
            garden("halt")
            boot()
            assert preview(installed) == b"probe.main"
            assert garden("src", "status", installed).startswith("installed ")
            success("run", installed)
            assert garden("src", "status", candidate).startswith("absent ")
            assert "installed locally" in garden("src", "add", candidate)
            assert garden("src", "status", candidate).startswith("installed ")
            print("Checked bytes, empty and unreachable slots, cache, catalog, cold boot, "
                  "filesystem recovery and pre-initializer refusal passed.", flush=True)
    finally:
        subprocess.run([BUILD / "garden", "halt", "-n", name], cwd=ROOT, capture_output=True, timeout=120)
        (BUILD / (name + ".store.img")).unlink(missing_ok=True)


if __name__ == "__main__":
    main()
