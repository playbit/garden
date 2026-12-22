"""N8.6. Rebuild the source compiler from a frozen closure in isolated cells."""
import operator
from pathlib import Path
import re
import shutil
import struct
import subprocess
import tempfile
import time

import bootstrap
import entry
import lex
import linker
import snapshot
import source
import syntax
import test

DIR = test.BUILD / "selfhost"
SEED = Path("_build/tests/compiler/scan.g.bin")
ROOT = "tests.compiler.scan.main"


def narrow(stock, edited):
    # MOVZ Wd, #42 zero extends into Xd. Only bit 31 may change.
    if stock == edited:
        return True
    if len(stock) != len(edited):
        return False
    for i, (a, b) in enumerate(zip(stock, edited)):
        if a != b:
            if i % 4 != 3 or b != 0x52 or struct.unpack_from("<I", stock, i - 3)[0] & 0xffffffe0 != 0xd2800540:
                return False
    return True


def rebuild():
    subprocess.run([*source.MAKE, "guest-input", test.BUILD / "snapshot", test.BUILD / "syntax",
                    test.BUILD / "lex", test.BUILD / "measure-bedrock"], check=True)
    DIR.mkdir(exist_ok=True, parents=True)
    bootstrap.DIR.mkdir(exist_ok=True)
    initrd = bootstrap.image()
    target, sdk, page = entry.inputs(test.BUILD)

    def request(tree, name):
        root, data, *_ = snapshot.freeze(tree, name)
        return struct.pack("<I", 0xfffffff8) + root + lex.unit(data) + target + lex.unit(page) + sdk

    stock = request(Path("src"), ROOT)
    with tempfile.TemporaryDirectory() as tmp:
        tree = shutil.copytree("src", Path(tmp) / "src")
        arm = tree / "sys/compiler/arm64.g"
        original = "let base = if neg then u32 0x92800000 else u32 0xd2800000"
        edit = original.replace("else u32", "else if n == 42 then u32 0x52800000 else u32")
        text = arm.read_text()
        assert text.count(original) == 1
        arm.write_text(text.replace(original, edit))
        edited = request(tree, ROOT)
        probe = Path(tmp) / "probe"
        probe.mkdir()
        shutil.copyfile("src/prelude.g", probe / "prelude.g")
        (probe / "probe.g").write_text('fn main = { print 42 "\\n" }\n')
        sample = request(probe, "probe.main")

    for label, data in (("seed", SEED.read_bytes()), ("image", initrd.read_bytes()), ("target", target),
                        ("page", page), ("sdk", sdk), ("stock", stock), ("edited", edited), ("probe", sample)):
        print(label, len(data), source.digest(data).hex())

    # No host checker or exporter participates from here to the end of rollback.
    parent = SEED
    probes = {}

    def stage(label, pack):
        nonlocal parent
        path = DIR / (label + ".bin")

        def build(peer):
            start = time.perf_counter_ns()
            binary = test.exchange(peer, pack, linker.PROGRAM_MAX)
            elapsed = time.perf_counter_ns() - start
            print(parent, "built", label, len(binary), source.digest(binary).hex(), elapsed, "ns")
            path.write_bytes(binary)
            probes[parent] = test.exchange(peer, sample, linker.PROGRAM_MAX)

        log = test.session(build, parent=parent, image=initrd, batch=True)
        rss = re.findall(rb"reaped KiB (\d+)", log)
        assert len(rss) == 2
        print(label, "compiler peak", int(rss[0]), "KiB")
        parent = path
        return path

    initial = [stage(f"stock{i}", stock) for i in (1, 2, 3)]
    changed = [stage(f"edited{i}", edited) for i in (1, 2, 3)]
    restore = [stage(f"restore{i}", stock) for i in (1, 2)]
    assert initial[0].read_bytes() == initial[1].read_bytes() == initial[2].read_bytes() == restore[1].read_bytes()
    assert changed[1].read_bytes() == changed[2].read_bytes()
    # The first compiler after a change still contains instructions selected
    # by the previous compiler. Its own output must already use the new rule.
    for a, b in ((changed[0], changed[1]), (restore[1], restore[0])):
        left, right = a.read_bytes(), b.read_bytes()
        assert left != right and narrow(left, right)
        print(a, b, sum(x != y for x, y in zip(left, right)), "changed MOVZ instructions")
    before, after = probes[SEED], probes[changed[0]]
    assert narrow(before, after) and sum(x != y for x, y in zip(before, after)) == 1
    assert all(probes[p] == before for p in [*initial, restore[0]])
    assert all(probes[p] == after for p in changed)
    print("Rebuilt both revisions and reproduced the original compiler")
    return initial, changed


def driver(stages):
    # Verify the separate typed-job driver with the same frozen input
    # on each compiler, before consulting the checked-stream control.
    target, sdk, page = entry.inputs(test.BUILD)
    root, data, *_ = snapshot.freeze(Path("src"), "tests.compiler.rebuild.main")
    pack = struct.pack("<I", 0xfffffff8) + root + lex.unit(data) + target + lex.unit(page) + sdk
    outputs = []

    def build(peer):
        outputs.append(test.exchange(peer, pack, linker.PROGRAM_MAX))

    for stage in stages:
        test.session(build, parent=stage, batch=True)
    assert outputs[0] == outputs[1]
    path = DIR / "driver.bin"
    path.write_bytes(outputs[0])
    print(path, len(outputs[0]), source.digest(outputs[0]).hex())
    bootstrap.main(path)


def main():
    initial, changed = rebuild()
    driver(initial[1:])
    cases = list(snapshot.fixtures())
    for stages, matches in ((initial, operator.eq), (changed, narrow)):
        def scanners(check):
            for stage in stages:
                print("Testing", stage)
                test.session(lex.check, parent=stage, batch=True)
                test.session(syntax.check, parent=stage, batch=True)
                test.session(lambda peer: snapshot.check(peer, cases), parent=stage, batch=True)
                test.session(lambda peer: check(peer, matches), parent=stage, batch=True)

        # Require identical executables and diagnostics across all three
        # compilers, then run each distinct set of executables once.
        entry.main(scanners)
    print("All six source-built stages passed")


if __name__ == "__main__":
    main()
