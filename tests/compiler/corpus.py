"""N8.5. Freeze source fixtures, then compile them in Garden."""
import argparse
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from itertools import chain
import hashlib
import json
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile

import catalog
import entry
import lex
import linker
import models
import snapshot
import source
import suite
import test
import web_corpus

DIR = test.BUILD / "corpus"


def freeze(case, scratch):
    tree = Path(case.args[0])
    standalone = tree.is_file()
    if standalone:
        # The file form shares the prelude namespace. Match standalone_entry
        # in lang/dir.c without importing the rest of the installation.
        (scratch / "prelude.g").write_bytes(Path("src/prelude.g").read_bytes() + b"\n" + tree.read_bytes())
        tree, name = scratch, "main"
    else:
        _, name = case.args
    root, pack, extra = snapshot.source(tree, name, standalone)
    if extra:
        assert not case.output or case.output[-1] != suite.PANIC
        return struct.pack("<I", 0xfffffff6) + root + lex.unit(extra) + lex.unit(pack)
    op = 0xfffffff7 if case.output and case.output[-1] == suite.PANIC else 0xfffffff8
    return struct.pack("<I", op) + root + lex.unit(pack)


# Build errors with a reachable main. The file checker can also diagnose
# unrelated declarations outside the closure supplied to this compiler.
REFUSALS = {"lang.build_lend_local", "lang.build_persist_prog", "lang.build_prog_bind"}


def fixtures(names):
    with tempfile.TemporaryDirectory(dir=DIR) as tmp:
        scratch = Path(tmp)
        for unit in ("atomic", "display", "input", "instance", "clipboard/device", "mailbox"):
            path = Path("std") / (unit + ".g")
            (scratch / path.parent).mkdir(exist_ok=True, parents=True)
            shutil.copyfile("src" / path, scratch / path)
        cases = chain(suite.language(), suite.scalars(), suite.floats(), suite.byte_ops(), suite.memory(),
                      suite.tasks(), suite.layouts(), suite.scale(),
                      suite.model_cases() if not names or any(n.startswith("model.") for n in names) else ())
        frozen = {}
        for case in cases:
            if (case.code and case.name not in REFUSALS) or case.check_only or names and case.name not in names:
                continue
            assert case.name not in frozen, case
            frozen[case.name] = case, freeze(case, scratch)
        return frozen


def programs(names):
    cases = [c for c in suite.programs() if not names or c.name in names]
    with ThreadPoolExecutor(max_workers=3) as pool:
        return {case.name: (case, request)
                for case, request in zip(cases, pool.map(lambda c: freeze(c, None), cases))}


def link(stages, frozen, profile, directory, controls, full):
    directory.mkdir(parents=True, exist_ok=True)
    target, sdk, page = profile
    support = target + lex.unit(page) + sdk
    descriptor = target[:4] + hashlib.sha256(page).digest()
    manifest = (controls / "programs.mk.list").read_text().splitlines()
    installed = {"src." + name: controls / path for name, path in map(str.split, manifest)}
    if full:
        assert installed.keys() <= frozen.keys(), installed.keys() - frozen.keys()
    rows = {}

    def build(peer):
        for name in batch:
            case, request = frozen[name]
            if case.code:
                expected = case.error.encode()
                diagnostic = test.exchange(peer, request + support, 0, expected)
                assert diagnostic == expected, (name, diagnostic, expected)
                rows[name] = dict(status="diagnostic", reason=diagnostic.decode())
                continue
            path = directory / (name + ".bin")
            try:
                binary = test.exchange(peer, request + support, linker.PROGRAM_MAX + 16)
            except AssertionError as problem:
                if len(stages) > 1 or not problem.args or not isinstance(problem.args[0], bytes):
                    raise
                rows[name] = dict(status="failed", reason=str(problem))
                print("FAILED", name, problem, flush=True)
                continue
            # Compare the complete response, including the optional
            # panic bounds. Only identical builds share an execution.
            if name in reference:
                assert binary == reference[name], (parent, name, "stage output")
                continue
            reference[name] = binary
            row = rows[name] = dict(status="linked", expected=case.output)
            if case.output and case.output[-1] == suite.PANIC:
                row["entry"] = struct.unpack_from("<QQ", binary)
                binary = binary[16:]
                assert row["entry"][0] < row["entry"][1]
            assert 0 < len(binary) <= linker.PROGRAM_MAX
            assert binary[20:56] == descriptor, (name, "target ISA or runtime page")
            # Compare the complete installed interface, including the
            # namespace flag and implicit word outside the two hashes.
            if name.startswith("src.") and name.endswith(".main"):
                control = installed[name]
                assert binary[-140:] == control.read_bytes()[-140:], (name, "program trailer")
                row["trailer"] = str(control)
            row["bytes"] = len(binary)
            path.write_bytes(binary)

    # Close the compiler cell between batches to reclaim the mappings.
    # Give each Home build the full guest memory budget.
    large = [name for name in frozen if name.startswith("src.sys.home.")]
    rest = [name for name in frozen if name not in large]
    for batch in chain((rest[i:i + 16] for i in range(0, len(rest), 16)), ([name] for name in large)):
        reference = {}
        for parent in stages:
            test.session(build, parent=parent, batch=True)
    return rows


def exercise(rows, directory):
    suite.OUT = directory
    for name, row in rows.items():
        if row["status"] != "linked" or name in suite.MIGRATIONS or name in catalog.CASES:
            continue
        expected = tuple(row["expected"])
        binary = directory / (name + ".bin")
        try:
            if name.startswith("model.") or name.removeprefix("src.") in models.MAINS:
                row["observation"] = models.run(name, binary, DIR)
                if not name.startswith("model."):
                    row["admission"] = "refused without model"
                    continue
            elif not expected:
                continue
            elif suite.restart(expected):
                suite.boots([binary] * 2, expected)
            else:
                limit = suite.limit(expected)
                log = subprocess.check_output(["./run.sh", "incognito=1", f"timeout={limit + 30}", binary],
                                              text=True, stderr=subprocess.STDOUT, timeout=limit)
                suite.output(log, expected, row.get("entry"))
            row["status"] = "ran"
        except (AssertionError, subprocess.SubprocessError) as problem:
            row.update(status="failed", reason=str(problem))
            print("FAILED", name, str(problem)[-900:], flush=True)

    linked = {name for name, row in rows.items() if row["status"] == "linked"}
    if suite.MIGRATIONS.keys() <= linked:
        suite.upgrade({name: [directory / (name + ".bin")] for name in suite.MIGRATIONS}, rows)
    missing = catalog.CASES & rows.keys() - linked
    if missing:
        print("CATALOG NOT RUN: it needs", *sorted(missing), flush=True)
    elif catalog.CASES <= linked:
        for name, observation in catalog.run(directory).items():
            rows[name]["observation"] = observation
        for name in catalog.CASES:
            if name in models.SERVICES:
                rows[name]["admission"] = "refused without model"
            else:
                rows[name]["status"] = "ran"


def run(names, stages, edited=()):
    suite.OUT = DIR
    DIR.mkdir(parents=True, exist_ok=True)
    # The builds publish different sys.platform digests and C program
    # identities in src. Freeze installed programs while each graph is live.
    subprocess.run([*source.MAKE, "-j8", "src/sys/platform.g", "_build/c-entries.ok"], check=True)
    common = fixtures(names)
    frozen = common | programs(names)
    assert not names - frozen.keys(), sorted(names - frozen.keys())
    web_corpus.prepare()
    web_frozen = common | programs(names)
    assert frozen.keys() == web_frozen.keys(), frozen.keys() ^ web_frozen.keys()
    profiles = [entry.inputs(directory) for directory in (test.BUILD, linker.WEB)]
    if catalog.CASES <= frozen.keys():
        catalog.prepare()
        # The catalog checks program dependencies against the C control.
        subprocess.run([*source.MAKE, "_build/lang"], check=True)
    if not names:
        assert suite.MIGRATIONS.keys() <= frozen.keys()
        assert catalog.CASES <= frozen.keys()
        assert REFUSALS <= frozen.keys()
    print(len(frozen), "source cases frozen", flush=True)

    def qualify(profile, target, requests):
        directory = base if target == test.BUILD else base / "web"
        rows = link(compilers, requests, profile, directory, target.parent, not names)
        report = directory / "results.json"
        report.write_text(json.dumps(rows, indent=2) + "\n")
        if target == test.BUILD:
            exercise(rows, directory)
        else:
            rows = web_corpus.run(directory, rows)
        report.write_text(json.dumps(rows, indent=2) + "\n")
        counts = Counter(row["status"] for row in rows.values())
        linked = sum("bytes" in row for row in rows.values())
        print(directory, counts["diagnostic"], "diagnostics,", linked, "linked,",
              counts["ran"], "executed,", counts["failed"], "failed", flush=True)
        return rows

    # Each profile has its own share and disk. Only the immutable
    # requests, compiler and runner inputs are shared between the jobs.
    reference = None
    for base, compilers in ((DIR, stages), (DIR / "edited", edited)):
        if not compilers:
            continue
        print("Compiling with", *compilers, flush=True)
        with ThreadPoolExecutor(max_workers=2) as pool:
            mac, web = pool.map(qualify, profiles, (test.BUILD, linker.WEB), (frozen, web_frozen))
        if reference is None:
            reference = mac
        for name in frozen:
            for field in ("status", "admission", "scenario", "observation"):
                assert reference[name].get(field) == mac[name].get(field) == web[name].get(field), (base, name, field)
        failed = [name for name in frozen if mac[name]["status"] == "failed"]
        assert not failed, failed
    return reference


def main():
    import selfhost
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path, help="use an already rebuilt compiler")
    parser.add_argument("names", nargs="*", help="restrict to named source cases")
    args = parser.parse_args()
    if args.compiler:
        subprocess.run([*source.MAKE, "guest-input", test.BUILD / "snapshot"], check=True)
    parent = args.compiler or selfhost.rebuild()[0][-1]
    run(set(args.names), [parent])


if __name__ == "__main__":
    main()
