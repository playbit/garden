#!/usr/bin/env python3
"""Exercise G2 on a disposable profile and disk. Run after gmake full on macOS."""
import argparse
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time
import uuid

from compiler_checks import app_jobs, check_program
from desktop.recovery import program_output, wait

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
HEX = r"[0-9a-f]{64}"


def main(measure):
    name = "g2" + uuid.uuid4().hex[:8]
    with tempfile.TemporaryDirectory() as tmp:
        profile = Path(tmp)
        disk = profile / "disk.img"
        link = BUILD / (name + ".store.img")
        console = BUILD / (name + ".console")
        with disk.open("xb") as f:
            f.truncate(512 << 20)
        link.symlink_to(disk)
        env = dict(os.environ, GARDEN_PROFILE=str(profile))

        def garden(op, *args, ok=True, stdin=None):
            r = subprocess.run([BUILD / "garden", op, "-n", name, *args], cwd=ROOT,
                               env=env, input=stdin, capture_output=True, text=True, timeout=240)
            out = (r.stdout + r.stderr).strip()
            assert (r.returncode == 0) == ok, (op, args, r.returncode, out)
            return out

        def boot(*options):
            garden("boot", "offscreen=1", "service=0", "gateway=0", "source=1",
                   *options, "_build/apps/gateway.g.bin", "_build/apps/source.bin")

        def code(program, where="main"):
            return re.findall(HEX, garden("src", "hash", where, program))[1]

        def start(p, label):
            begin = console.stat().st_size
            out = garden("start", "-w", "100", p, label)
            assert "exited with 0" in out, out
            program_output(console, begin, label)
            print(label, out.splitlines()[0], flush=True)

        def port_bytes():
            matches = re.findall(r"bedrock: port: build: (\d+) bytes in, (\d+) out", console.read_text(errors="replace"))
            assert matches, console.read_text(errors="replace")[-4000:]
            return tuple(map(int, matches[-1]))

        def bench():
            for app in ["hello", "clicker"]:
                program = "tests." + app + ".main"
                for i in range(6):
                    begin = time.monotonic_ns()
                    a = Path(garden("src", "build", program).splitlines()[-1])
                    # Without its record the direct build compiles again.
                    (BUILD / "obj/tests" / (app + ".g.native")).unlink(missing_ok=True)
                    middle = time.monotonic_ns()
                    direct = subprocess.check_output([ROOT / "tools/build-app.sh", program],
                                                     cwd=ROOT, text=True).strip()
                    end = time.monotonic_ns()
                    check_program(a.read_bytes(), Path(direct).read_bytes())
                    if i:
                        print("measurement", app, i, "flat", a.stat().st_size,
                              "port-ms", round((middle-begin)/1e6, 2),
                              "direct-ms", round((end-middle)/1e6, 2), flush=True)
                print("export SDK", program, garden("build", program, "main"), flush=True)
                export = BUILD / "at/main/src"
                sdk = BUILD / ("at/main/tests/" + app + ".g.bin")
                assert sdk.read_bytes() == a.read_bytes()
                print("mirror text bytes", sum(p.stat().st_size for p in export.rglob("*")
                                               if p.suffix == ".g"), flush=True)

        try:
            tree = profile / "src"
            shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns(".base"))
            probe = tree / "g2edit.g"
            probe.write_text('fn main = print "G2 revision one\\n"\n')
            (tree / "g2font.g").write_text(
                'fn main = {\n  assert std.text.inter.FONT.len == 78776\n'
                '  print "verified G2 font\\n"\n}\n')
            # Include the unreachable-at-runtime filesystem test to exceed the
            # one-megabyte transfer window. Leave room for changes to the
            # generated code with a literal too.
            (tree / "g2big.g").write_text(
                'fn main = {\n  let begin = monotime ()\n  if monotime () < begin then {\n'
                '    write "' + 'x' * (192 << 10) + '"\n'
                '    let tx, _ = channel std.fs.Attach\n    tests.fs_cross.main tx\n  }\n'
                '  print "G2 over a megabyte\\n"\n}\n')
            # Init builds this child while its caller waits. A sibling overwrites
            # the argument's source, then only yields until the start is through.
            (tree / "g2kid.g").write_text(
                'type Pair = rec a int, b int\nfn main p Pair = exit (p.a + p.b)\n')
            (tree / "g2wait.g").write_text(
                'global pair g2kid.Pair\nglobal done bool\n'
                'fn spoil = {\n  pair = g2kid.Pair { 33, 33 }\n  loop { if done then return else yield () }\n}\n'
                'fn main = {\n  pair = g2kid.Pair { 50, 9 }\n  let sibling = spawn coro spoil\n'
                '  let child = try spawn prog g2kid.main pair\n  done = true\n  try await sibling\n'
                '  assert try await child == 59\n  print "child prepared beside a busy sibling\\n"\n}\n')
            boot()
            garden("src", "import", tree)
            assert (profile / "build-cache.key").stat().st_mode & 0o777 == 0o600
            b = hashlib.sha256((BUILD / "tests/hello.bin").read_bytes()).hexdigest()
            assert code("c.hello") == b
            hello = code("tests.hello.main")
            edited = code("g2edit.main")

            def jobs():
                return app_jobs(console.read_text(errors="replace"))

            # Pushed bytes carry no selection. Init has to find each child for
            # this caller, or say that no program has the hash.
            def pushed(program, label):
                binary = Path(garden("src", "build", program).splitlines()[-1])
                assert b"spawn: malformed program interface" in binary.read_bytes(), "not native"
                garden("push", binary)
                start(hashlib.sha256(binary.read_bytes()).hexdigest(), label)

            pushed("tests.prog_spawn.main", "shared")
            assert "prog_spawn: boot type mismatch refused" in console.read_text(errors="replace")
            pushed("g2wait.main", "waits")
            assert "child prepared beside a busy sibling" in console.read_text(errors="replace")
            before = jobs()
            exported = Path(garden("src", "build", "tests.hello.main").splitlines()[-1])
            check_program(exported.read_bytes(), (BUILD / "tests/hello.g.bin").read_bytes())
            wait(lambda: jobs() == before + 1, "the build's job on the console")
            start(hello, "after-explicit-build")
            assert jobs() == before + 1
            garden("pin", "g2-corrupt-bytes", hello)
            start(hello, "warm")
            assert jobs() == before + 1
            start(code("g2font.main"), "resource-start")
            assert "verified G2 font" in console.read_text(errors="replace")
            big = code("g2big.main")
            start(big, "over-a-megabyte")
            assert "G2 over a megabyte" in console.read_text(errors="replace")
            sizes = [int(n) for n in re.findall(r"binary " + HEX + r": (\d+) bytes", garden("binaries"))]
            assert max(sizes) > 1 << 20, sizes
            flat = Path(garden("src", "build", "g2big.main").splitlines()[-1])
            assert flat.stat().st_size > 1 << 20, flat.stat().st_size
            garden("push", flat)
            start(hashlib.sha256(flat.read_bytes()).hexdigest(), "built-over-a-megabyte")
            assert console.read_text(errors="replace").count("G2 over a megabyte") == 2
            start(edited, "revision-one")
            probe.write_text('fn main = print "G2 revision two\\n"\n')
            garden("src", "import", tree)
            new = code("g2edit.main")
            assert new != edited and new not in garden("binaries")
            before = jobs()
            start(new, "revision-two")
            assert jobs() == before + 1
            garden("unpin", "app/revision-two")  # this revision must be collectible below
            assert "G2 revision two" in console.read_text(errors="replace")
            parent, child = code("tests.prog_spawn.main"), code("tests.prog_reader.main")
            # A checked link returns B. It needs the same child selection
            # as a code start, on the first link and an authenticated hit.
            linked = garden("run", "-w", "100", "tests.prog_spawn.main")
            assert "exited with 0" in linked, linked
            binary = re.search("garden: linked (" + HEX + ")", linked)[1]
            before = jobs()
            cached = garden("run", "-w", "100", "tests.prog_spawn.main")
            assert binary in cached and "exited with 0" in cached, cached
            start(parent, "g2-parent")
            assert jobs() == before
            assert console.read_text(errors="replace").count("prog_spawn: committed 41") == 4
            assert child in garden("binaries")
            garden("pin", "g2-parent", parent)
            # Keep only the installed source root. Neither the parent nor the
            # child is in a ref, commit or live edit session after abort.
            garden("src", "open", "main", "offline")
            # The child is prepared before launch. Its variable-sized
            # argument must survive a sibling overwriting the source.
            garden("src", "put", "offline", "g2child", stdin=(
                'fn main input arr byte = exit (try decode int input)\n'))
            garden("src", "put", "offline", "g2parent", stdin=(
                'persist data arr byte\n'
                'fn stamp = { data = encode (int 66) }\n'
                'fn main = {\n  data = encode (int 59)\n'
                '  let child = try spawn prog g2child.main data\n'
                '  let sibling = spawn coro stamp\n  try await sibling\n'
                '  assert try decode int data == 66\n  assert try await child == 59\n'
                '  print "installed child and concurrent sibling ran\\n"\n}\n'))
            root, offline = re.findall(HEX, garden("src", "hash", "offline", "g2parent.main"))
            assert "installed locally" in garden("src", "add", root)
            garden("src", "abort", "offline")
            before = jobs()
            start(offline, "installed-parent")
            assert jobs() == before + 2
            log = console.read_text(errors="replace").split(": installed-parent, ", 1)[1]
            assert "installed child and concurrent sibling ran" in log and not app_jobs(log)
            # A type error in an independent function is a valid edit state.
            garden("src", "open", "unfinished", "draft")
            garden("src", "put", "draft", "working", stdin='fn main = print "draft works\\n"\n')
            draft = code("working.main", "draft")
            garden("src", "put", "draft", "broken", stdin='fn broken -> bool = 1234\n')
            start(draft, "valid-draft")
            garden("src", "abort", "draft")
            # A program can have a code hash and still fail a later check. The
            # lookup ends at it, in a search and once Source remembers it.
            garden("src", "open", "main", "refused")
            garden("src", "put", "refused", "refused", stdin=(
                'fn take c cap Memory = drop c\n'
                'fn main c cap Memory = {\n  take c\n  take c\n}\n'))
            twice = code("refused.main", "refused")
            for _ in range(2):
                refusal = garden("start", twice, "moved-twice", ok=False)
                assert refusal.count("E027") == 1 and "no checked local program" not in refusal, refusal
            garden("src", "abort", "refused")
            if measure:
                bench()
            garden("halt")
            # Native jobs stay inside Garden. Only startup crosses the build port.
            assert port_bytes() == (120, 1)
            boot()
            assert not jobs()
            start(hello, "persistent")
            assert not jobs()
            garden("collect")
            listing = garden("binaries")
            assert child in listing and new not in listing, listing
            garden("halt")
            counts = port_bytes()
            assert counts == (120, 1), counts  # private preface and INFO, one acknowledgement
            print("persistent boot build port", counts, flush=True)

            # A bare test cell uses an isolated share with the same logical
            # store name. Its disk holds only this test's profile and pins.
            target = profile / "share/_build/apps"
            target.mkdir(parents=True)
            subprocess.run([BUILD / "app-backend", "--direct", BUILD / "app.env",
                            ROOT / "tests/fixtures/g2-cache-damage.c", profile], check=True)
            shutil.copyfile(profile / "app.bin", target / "init.bin")
            result = subprocess.run([BUILD / "vzrun", BUILD / "linux/Image", BUILD / "initramfs.cpio",
                                     "console=hvc0 share=garden driver_async_probe=virtio-pci -- /garden/_build/apps/init.bin",
                                     "2048", "4", "share=" + str(profile / "share"), "disk=" + str(disk)],
                                    env=dict(env, GARDEN_BUILD_PORT="0"), cwd=ROOT,
                                    capture_output=True, timeout=60)
            assert b"g2: damaged disposable rows" in result.stdout + result.stderr, result
            boot()
            fake = "da" * 32
            refusal = garden("start", fake, "misplaced", ok=False)
            assert fake in refusal and "no checked local program" in refusal, refusal
            refusal = garden("start", hello, "corrupt", ok=False)
            assert hello in refusal and "corrupt cache entry" in refusal, refusal
            listing = garden("binaries")
            assert f"binary {hello}:" not in listing and f"pin g2-corrupt-bytes: {hello}" in listing, listing
            assert jobs() == 0
            start(hello, "rebuilt")
            assert jobs() == 1
            garden("push", BUILD / "tests/hello.bin")
            start(b, "byte-hash")
            garden("halt")
            boot("buildport=0")
            refusal = garden("start", new, "unavailable", ok=False)
            assert new in refusal and "compiler unavailable" in refusal, refusal
            print(refusal, flush=True)
            # A valid flat binary with only its pinned runtime changed
            # must fail before entry, even without the compiler.
            wrong = bytearray((BUILD / "tests/hello.bin").read_bytes())
            wrong[24] ^= 1  # SYS_BINARY_RUNTIME in cell/sys.h
            path = profile / "wrong-runtime.bin"
            path.write_bytes(wrong)
            garden("push", path)
            refusal = garden("start", hashlib.sha256(wrong).hexdigest(), "wrong-runtime", ok=False)
            assert "the start was refused: -1" in refusal, refusal
            start(b, "byte-hash-without-compiler")
            assert "authenticate" in garden("collect", ok=False)
            garden("halt")
            boot()
            start(hello, "after-offline-collection")
            assert jobs() == 0
            assert child in garden("binaries")
            garden("halt")
            assert port_bytes() == (120, 1)
        finally:
            garden_halt = [BUILD / "garden", "halt", "-n", name]
            subprocess.run(garden_halt, cwd=ROOT, env=env, capture_output=True, timeout=30)
            link.unlink(missing_ok=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--measure", action="store_true")
    main(parser.parse_args().measure)
