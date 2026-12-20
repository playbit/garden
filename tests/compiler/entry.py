"""N8.5. Compare source-built entry points with the checked-stream control."""
from pathlib import Path
import struct
import subprocess
import tempfile

import lex
import linker
import runtime
import snapshot
import source
import test


def inputs(directory):
    target = (directory / "target.bin").read_bytes()
    page = (directory / "linker/runtime.bin").read_bytes()
    sdk = (directory / "guest/sdk").read_bytes()
    return target, sdk, page


def main():
    subprocess.run([*source.MAKE, "guest-input", test.BUILD / "snapshot", test.BUILD / "export"], check=True)
    subprocess.run([*source.MAKE, "TARGET=web", "guest-input"], check=True)
    profiles = [inputs(d) for d in (test.BUILD, linker.WEB)]
    cases = {}
    for name, body in [
        ("empty", "{ }"),
        ("early", "{ if true then return }"),
        ("dead", "{ if true then return else return; assert false }"),
        ("operand", "{ assert { return; true } }"),
        ("body", "{ for i in 0..3 { assert i == 0; return; assert false } }"),
        ("range", "{ for i in 0..3 { assert i < 4 } }"),
        ("branch", "{ assert (1 < 2 && 3 > 2) }"),
        ("fault", "{ assert true; assert false }"),
    ]:
        with tempfile.TemporaryDirectory() as tmp:
            tree = Path(tmp)
            (tree / "probe.g").write_text(f"fn main = {body}\n")
            root, pack, _, _ = snapshot.freeze(tree, "probe.main")
            checked = tree / "control.in"
            subprocess.run([test.BUILD / "export", "--program", tree, "probe.main", checked], check=True)
            request = struct.pack("<I", 0xfffffff8) + root + lex.unit(pack)
            cases[name] = request, checked.read_bytes()

    refusals = []
    for text, why in [
        ("fn main x int = { }", "unsupported application entry"),
        ("global init int = { assert false; 1 }\nfn main = { return; let _ = init }", "unsupported application global"),
        ("fn helper = { }\nfn main = helper ()", "expected a single application leaf"),
    ]:
        with tempfile.TemporaryDirectory() as tmp:
            tree = Path(tmp)
            (tree / "probe.g").write_text(text + "\n")
            root, pack, _, _ = snapshot.freeze(tree, "probe.main")
            refusals.append((struct.pack("<I", 0xfffffff8) + root + lex.unit(pack), why))

    expected = {}

    def control(peer):
        for name, (_, checked) in cases.items():
            for target, sdk, page in profiles:
                expected[name, target] = linker.link(peer, target, checked, sdk, page)

    test.session(control)
    images = {}

    def check(peer):
        for name, (request, _) in cases.items():
            for target, sdk, page in profiles:
                data = request + target + lex.unit(page) + sdk
                actual = test.exchange(peer, data, linker.PROGRAM_MAX)
                assert actual == expected[name, target], (name, target)
                images[name, target] = actual
        for raw, error in refusals:
            for target, sdk, page in profiles:
                test.exchange(peer, raw + target + lex.unit(page) + sdk, 0, error)
        test.exchange(peer, request[:-1], 0, "short source pack")
        test.exchange(peer, request + target, 0, "invalid application support")
        print(len(images), "complete application images matched")

    lex.main(check)
    with tempfile.TemporaryDirectory(dir=runtime.NATIVE) as tmp:
        with runtime.instance(Path(tmp)) as (_, console, garden, _, push):
            for target, _, page in profiles:
                push(page)
                for name in cases:
                    if name == "fault":
                        continue
                    result = garden("start", "-w", "60", push(images[name, target]), name)
                    assert "exited with 0" in result, result
                start = console.stat().st_size
                result = garden("start", "-w", "60", push(images["fault", target]), "fault")
                assert "faulted" in result, result
                runtime.wait(lambda: b"main:2 assert failed" in console.read_bytes()[start:], "assertion site")
                print(len(cases) - 1, "normal exits and assertion site passed")
            assert b"cc-service:" not in console.read_bytes()


if __name__ == "__main__":
    main()
