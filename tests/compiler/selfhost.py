"""N8.6. Rebuild the source compiler from a frozen closure in isolated cells."""
import argparse
import operator
from pathlib import Path
import re
import shutil
import struct
import subprocess
import tempfile
import time

import bootstrap
import corpus
import entry
import frontend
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


def compile_once(parent, pack, image):
    def build(peer):
        nonlocal binary, elapsed
        start = time.perf_counter_ns()
        binary = test.exchange(peer, pack, linker.PROGRAM_MAX)
        elapsed = time.perf_counter_ns() - start

    binary = elapsed = None
    log = test.session(build, parent=parent, image=image, batch=True)
    assert f"cell 0: /garden/{parent}, ".encode() in log and b"cell 0: exit 0:" in log
    compiler, init = map(int, re.findall(rb"reaped KiB (\d+)", log))
    first, last = map(int, re.findall(rb"supervisor KiB (\d+)", log))
    assert compiler > 0 and init > 0 and last >= first > 0
    # Sum of process peaks bounds the total even when their peaks
    # occur at different times. Shared pages can be counted twice.
    print(parent, len(binary), source.digest(binary).hex(), elapsed, "ns",
          compiler, "compiler KiB", compiler + init + last, "guest KiB")
    return binary


def rebuild(measure=False):
    subprocess.run([*source.MAKE, "guest-input", test.BUILD / "snapshot", test.BUILD / "syntax",
                    test.BUILD / "lex", test.BUILD / "measure-bedrock"], check=True)
    DIR.mkdir(exist_ok=True, parents=True)
    bootstrap.DIR.mkdir(exist_ok=True)
    initrd = bootstrap.image()
    profile = entry.inputs(test.BUILD)
    target, sdk, page = profile
    stock = entry.application(Path("src"), ROOT, profile)
    with tempfile.TemporaryDirectory() as tmp:
        tree = shutil.copytree("src", Path(tmp) / "src")
        arm = tree / "sys/compiler/arm64.g"
        original = "let base = if neg then u32 0x92800000 else u32 0xd2800000"
        edit = original.replace("else u32", "else if n == 42 then u32 0x52800000 else u32")
        text = arm.read_text()
        assert text.count(original) == 1
        arm.write_text(text.replace(original, edit))
        edited = entry.application(tree, ROOT, profile)
        probe = Path(tmp) / "probe"
        probe.mkdir()
        shutil.copyfile("src/prelude.g", probe / "prelude.g")
        (probe / "probe.g").write_text('fn main = { print 42 "\\n" }\n')
        sample = entry.application(probe, "probe.main", profile)

    for label, data in (("seed", SEED.read_bytes()), ("image", initrd.read_bytes()), ("target", target),
                        ("page", page), ("sdk", sdk), ("stock", stock), ("edited", edited), ("probe", sample)):
        print(label, len(data), source.digest(data).hex())

    # No host checker or exporter participates from here to the end of rollback.
    parent = SEED

    def stage(label, pack):
        nonlocal parent
        path = DIR / (label + ".bin")
        print("build", label, end=" ")
        path.write_bytes(compile_once(parent, pack, initrd))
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
    # Keep the instruction probe out of the rebuild RSS measurements.
    probes = {}
    for compiler in [SEED, *initial, *changed, *restore]:
        def probe_code(peer):
            probes[compiler] = test.exchange(peer, sample, linker.PROGRAM_MAX)

        test.session(probe_code, parent=compiler, image=initrd, batch=True)
    before, after = probes[SEED], probes[changed[0]]
    assert narrow(before, after) and sum(x != y for x, y in zip(before, after)) == 1
    assert all(probes[p] == before for p in [*initial, *restore])
    assert all(probes[p] == after for p in changed)
    print("Rebuilt both revisions and reproduced the original compiler")
    if measure:
        # One warm-up and ten alternating pairs on each frozen request.
        # The seed uses the old MOVZ rule even when building edited1.
        for label, request, stages in (("stock", stock, initial), ("edited", edited, changed)):
            pair = [(SEED, stages[0]), (stages[2], stages[2])]
            for i in range(11):
                for compiler, expected in pair:
                    print("sample", label, i, end=" ")
                    binary = compile_once(compiler, request, initrd)
                    assert binary == expected.read_bytes()
                pair.reverse()
    return initial, changed


def driver(stages):
    # Verify the separate typed-job driver with the same frozen input
    # on each compiler, before consulting the checked-stream control.
    pack = entry.application(Path("src"), "tests.compiler.rebuild.main", entry.inputs(test.BUILD))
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


def language(initial, changed):
    inputs = list(frontend.fixtures((), False, True))
    cases = list(snapshot.fixtures())
    refusals = []
    for stages, matches in ((initial, operator.eq), (changed, narrow)):
        def scanners(check):
            reference = None
            for stage in stages:
                print("Testing", stage)
                # Compile the whole-file checker with this stage. A frozen
                # program closure can omit diagnostics in unused declarations.
                checker = frontend.build_driver(stage)
                if reference is None:
                    reference = checker.read_bytes()
                assert checker.read_bytes() == reference, stage
                test.session(lambda peer: frontend.check(peer, inputs),
                             parent=checker, batch=True, memory_mib=4096)
                # Some malformed packs specify only an error code or site.
                # Compare the complete replies across revisions as well.
                replies = []
                for action in (lex.check, syntax.check, lambda p: snapshot.check(p, cases),
                               lambda p: check(p, matches)):
                    test.session(action, parent=stage, batch=True, diagnostics=replies)
                if stage == initial[0]:
                    assert replies
                    refusals.extend(replies)
                else:
                    assert len(replies) == len(refusals), (stage, len(refusals), len(replies))
                    for i, (expected, got) in enumerate(zip(refusals, replies)):
                        assert expected == got, (stage, i, expected, got)
                print(len(replies), "complete refusal replies")

        # Require identical executables and diagnostics across all three
        # compilers, then run each distinct set of executables once.
        entry.main(scanners)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--measure", action="store_true", help="measure ten seed/native pairs per revision and stop after the rebuild")
    args = parser.parse_args()
    initial, changed = rebuild(args.measure)
    if args.measure:
        return
    driver(initial[1:])
    language(initial, changed)
    rows = corpus.run(set(), initial, changed)
    for profile in (Path(), Path("web")):
        differences = 0
        for name, row in rows.items():
            if "bytes" not in row:
                continue
            path = profile / (name + ".bin")
            stock = (corpus.DIR / path).read_bytes()
            edited = (corpus.DIR / "edited" / path).read_bytes()
            assert narrow(stock, edited), path
            differences += stock != edited
        assert differences > 0
        print(profile, differences, "programs changed MOVZ width")
    print("All six source-built stages passed")


if __name__ == "__main__":
    main()
