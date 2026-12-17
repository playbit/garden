"""Reproduce the flat bytes before experimenting on copies in _build/pages."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import shlex
import shutil
import subprocess as sp
import sys
import tempfile

from run import B, P, files, binary

ld, runtime, source, cc, copy = map(shlex.split, (P / "commands").read_text().splitlines())
script = Path("cell/cell.ld").read_text()
variants = ["base", "sort", "tables", "small"]
edits = {"green": ("global ink int = 1", "global ink int = 2"),
         "square": ("if (i - a) * (i - a) + (j - b) * (j - b) <= r * r then store", "store")}


def revision(name):
    before, after = edits[name]
    with tempfile.TemporaryDirectory(dir=P) as tmp:
        tree = Path(tmp) / "src"
        shutil.copytree("src", tree, ignore=shutil.ignore_patterns(".base"))
        client = tree / "sketch/client.g"
        text = client.read_text()
        assert text.count(before) == 1
        client.write_text(text.replace(before, after))
        with (P / (name + ".c")).open("wb") as out:
            sp.run([B / "lang", "build", tree, "sketch.main"],
                   stdout=out, check=True)
    sp.check_call([*cc, "-c", P / (name + ".c"), "-o", P / (name + ".o")])


def read_map(path):
    lines = path.read_text().splitlines()
    for line in lines:
        if line.endswith(" __binary_start = ."):
            return int(line.split()[0], 16), lines
    raise ValueError(f"{path}: missing __binary_start")


def inputs(base, lines):
    for line in lines:
        if ":(" in line:
            va, _, size, _, section = line.split(maxsplit=4)
            yield int(va, 16) - base, int(size, 16), section.strip()


def link(name):
    if name in edits:
        revision(name)
    obj = P / name if name in edits else B / "obj" / files[name]
    if name in edits:
        elf = P / (name + ".elf")
        sp.check_call([*ld, *runtime, str(obj) + ".o", "-o", elf])
        sp.check_call([*copy, "-O", "binary", elf, binary(name)])
    for v in variants:
        prefix = P / (name + "-" + v)
        app = str(obj) + ".o"
        args = ld.copy()
        if v == "sort":
            args.append("-Wl,--sort-section=name")
        if v == "tables":
            # Keep nonzero, unmerged, large constants together. Order by size
            # so compiler-generated suffixes need not match across programs.
            data = binary(name).read_bytes()
            base, lines = read_map(P / (name + "-base.map"))
            large = [(n, s.split(":(")[1][:-1]) for off, n, s in inputs(base, lines)
                     if ":(.rodata" in s and not s.startswith("<") and n >= 4096
                     and any(data[off:off+n])]
            if large:
                rules = " ".join(f"*({s})" for _, s in sorted(large, reverse=True))
                ldfile = prefix.with_suffix(".ld")
                ldfile.write_text(script.replace("  .rodata :", "  .tables ALIGN(4096) : { "
                                                 + rules + " }\n  .rodata :"))
                args[args.index("cell/cell.ld")] = ldfile
        if v == "small" and name not in ("init", "source"):
            app = prefix.with_suffix(".o")
            sp.check_call([*cc, "-Oz", "-c", str(obj) + ".c", "-o", app])
        elf = prefix.with_suffix(".elf")
        flat = prefix.with_suffix(".bin")
        sp.check_call([*args, "-Wl,--emit-relocs,-Map," + str(prefix) + ".map", *runtime,
                       app, *(source if name == "source" else []), "-o", elf])
        sp.check_call([*copy, "-O", "binary", elf, flat])
        if v == "base":
            assert flat.read_bytes() == binary(name).read_bytes(), name
    print(name, flush=True)


if __name__ == "__main__":
    with ThreadPoolExecutor(4) as pool:
        list(pool.map(link, sys.argv[1:] or files))
