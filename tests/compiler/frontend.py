"""Compare complete raw-file and tree reports from the G frontend."""
import argparse
from collections import Counter
from pathlib import Path
import struct
import subprocess

import entry
import lex
import linker
import suite
import test


def files(directory):
    # Match dir.c's breadth-first, byte-ordered directory reads.
    dirs = [directory]
    for parent in dirs:
        for path in sorted(parent.iterdir()):
            if path.name.startswith("."):
                continue
            if path.is_dir():
                dirs.append(path)
            elif path.suffix == ".g" and not path.name.endswith(".binary.g"):
                yield path


def request(case):
    path, *root = case.args
    standalone = path.is_file()
    data = bytearray(struct.pack("<BB", standalone, not case.check_only))
    data.extend(lex.unit(root[0].encode() if root else b""))
    if standalone:
        paths = [path, Path("src/prelude.g")]
        paths.extend(Path("src/std", name + ".g") for name in
                     ("atomic", "display", "input", "instance", "mailbox", "clipboard/device"))
    else:
        paths = files(path)
    for file in paths:
        relative = file.relative_to("src" if standalone else path) if file != path else Path("prelude.g")
        prefix = "" if relative == Path("prelude.g") else ".".join(relative.with_suffix("").parts) + "."
        data.extend(lex.unit(prefix.encode(), bytes(file), file.read_bytes()))
    return data


def cases(project):
    for case in suite.language():
        path = case.args[0]
        if path.is_file() and not case.check_only:
            expected = suite.markers(path, "expect")
            if expected in (("ok",), ("same",)):
                yield suite.Case("check." + path.stem, (path,), check_only=True)
            else:
                case.check_only = True
        yield case
    yield from (case for case in suite.layouts() if case.code)
    if project:
        for root in ("sys.home.main", "tests.compiler.frontend.main"):
            yield suite.Case("src." + root, (Path("src"), root), check_only=True)
        yield suite.Case("src", (Path("src"),), check_only=True)


def build_driver(compiler):
    pack = entry.application(Path("src"), "tests.compiler.frontend.main", entry.inputs(test.BUILD))
    driver = test.BUILD / "frontend.bin"

    def build(peer):
        driver.write_bytes(test.exchange(peer, pack, linker.PROGRAM_MAX))

    test.session(build, parent=compiler, batch=True)
    return driver


def check(peer, names, trees, project):
    counts = Counter()
    missing = set(names)
    for case in cases(project):
        if trees and case.args[0].is_file():
            continue
        if names and case.name not in names:
            continue
        missing.discard(case.name)
        reply = test.exchange(peer, request(case), 1 << 20)
        got = reply[0], reply[1:].decode()
        expected = case.code, case.error or case.report
        if case.check_only and not case.report and not case.code:
            expected = 0, subprocess.check_output(["_build/lang", "check", *case.args], text=True)
        if got != expected:
            counts["different"] += 1
            print(case.name, "got", got, "expected", expected, flush=True)
        else:
            counts["diagnostic" if case.code else "checked" if case.check_only else "accepted"] += 1
    assert counts and not missing, missing
    print(dict(counts))
    assert not counts["different"]


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cases", nargs="*")
    parser.add_argument("--trees", action="store_true", help="only check directory inputs")
    parser.add_argument("--project", action="store_true", help="include Home, the test driver and all of src")
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--compiler", type=Path, default=Path("_build/tests/compiler/frontend.g.bin"))
    source.add_argument("--selfhost", action="store_true", help="build the driver with stock3")
    args = parser.parse_args()
    suite.OUT.mkdir(parents=True, exist_ok=True)
    driver = build_driver(test.BUILD / "selfhost/stock3.bin") if args.selfhost else args.compiler
    # The full tree keeps all declarations and bodies live in one checker.
    test.session(lambda peer: check(peer, args.cases, args.trees, args.project),
                 parent=driver, batch=True, memory_mib=4096 if args.project else 2048)
