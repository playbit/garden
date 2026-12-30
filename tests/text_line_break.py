"""Compare Garden's UTF-8 break map with Unicode 16 LineBreakTest, byte by byte.

After gmake full, run python3 tests/text_line_break.py. To run the guest on another
Mac, use --build-only, boot the resulting binary with incognito=1, then pass
the guest console to --check. The fixture's Unicode License V3 is beside it.
"""
import argparse
import hashlib
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[1]
FIXTURE = ROOT / "tests/fixtures/unicode"
DIGEST = "910759a611a479f37df4f535d2e64d7589be3c5ac5f7491cf1fb4fa4cdb211e9"
HARD = {0x0A, 0x0B, 0x0C, 0x0D, 0x85, 0x2028, 0x2029}

# The pinned corpus lines, UTF-8 byte offsets, and Garden's tailored value.
# Every other byte of each of these cases is still held to the Unicode oracle.
TAILORED = {
    (15625, 3): (1, "LB1/LB28: Thai breaks at a grapheme edge"),
    (15627, 5): (1, "LB1/LB28: Thai breaks after the attached combining mark"),
    **{(line, offset): (0, "LB31: discretionary hyphen drawing is deferred")
       for line, offset in [(16450, 4), (16485, 7), (16491, 7), (16506, 11),
                            (16508, 12), (16509, 11), (16511, 12)]},
}


def cases():
    data = (FIXTURE / "LineBreakTest.txt").read_bytes()
    if hashlib.sha256(data).hexdigest() != DIGEST:
        sys.exit("expected Unicode 16.0.0 LineBreakTest.txt")
    for number, line in enumerate(data.decode().splitlines(), 1):
        fields = line.partition("#")[0].split()
        if not fields:
            continue
        text = bytearray()
        marks = bytearray([0])
        for cp, sign in zip(fields[1::2], fields[2::2]):
            cp = int(cp, 16)
            part = chr(cp).encode()
            text.extend(part)
            marks.extend(bytes(len(part)))
            if sign == "÷":
                marks[-1] = 2 if cp in HARD else 1
        marks[-1] = 2
        yield number, text, marks


def build(vectors):
    # Keep the test input out of the system image and the source graph.
    # The guest contains just the input strings. Only the host has the answers.
    builddir = ROOT / "_build"
    binary = builddir / "tests/line-break.g.bin"
    with tempfile.TemporaryDirectory(dir=builddir, prefix="line-break-") as scratch:
        stage = Path(scratch)
        tree = stage / "tree"
        tree.mkdir()
        shutil.copy2(ROOT / "src/prelude.g", tree)
        shutil.copytree(ROOT / "src/std", tree / "std")
        driver = tree / "lineprobe.g"
        shutil.copy2(FIXTURE / "probe.g", driver)
        with driver.open("a") as out:
            out.write("\nfn samples block int -> str = {\n")
            # Small literals keep each generated declaration within lang's limits.
            for i in range(0, len(vectors), 32):
                packed = b"".join(len(text).to_bytes(2, "big") + text
                                  for _, text, _ in vectors[i:i + 32])
                out.write(f'  if block == {i // 32} then return "{packed.hex()}"\n')
            out.write('  ""\n}\n')
        source = stage / "guest.c"
        with source.open("w") as out:
            subprocess.run([builddir / "lang", "build", tree, "lineprobe.main"],
                           stdout=out, check=True)
        subprocess.run([builddir / "app-backend", "--direct", builddir / "app.env",
                        source, stage], cwd=ROOT, check=True)
        binary.parent.mkdir(exist_ok=True)
        shutil.copy2(stage / "app.bin", binary)
    return binary


def check(vectors, transcript):
    records = [line.split() for line in transcript.splitlines() if line.startswith("linebreak ")]
    if not records or records.pop() != ["linebreak", "cases", str(len(vectors))] or len(records) != len(vectors):
        sys.exit("incomplete line-break test transcript")
    found = set()
    failures = []
    for i, ((number, text, expected), record) in enumerate(zip(vectors, records)):
        if len(record) != 3 or record[:2] != ["linebreak", str(i)] or len(record[2]) != len(expected):
            sys.exit(f"missing or malformed output for LineBreakTest.txt:{number}")
        for offset, (char, want) in enumerate(zip(record[2], expected)):
            got = ord(char) - ord("0")
            key = number, offset
            if got == want:
                continue
            tailored = TAILORED.get(key)
            if tailored and got == tailored[0]:
                found.add(key)
                print(f"LineBreakTest.txt:{number} byte {offset}: {tailored[1]}")
            else:
                failures.append(f"LineBreakTest.txt:{number} byte {offset}: "
                                f"expected {want}, got {got} in {text.hex()}")
    if failures or found != TAILORED.keys():
        sys.exit("\n".join(failures + [f"missing expected differences: {sorted(TAILORED.keys() - found)}"]))
    print(f"{len(vectors)} Unicode 16.0.0 line-break cases, {len(found)} specified differences")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--build-only", action="store_true")
    mode.add_argument("--check", type=Path, metavar="CONSOLE")
    args = parser.parse_args()
    vectors = list(cases())
    if args.check:
        transcript = args.check.read_text()
    else:
        binary = build(vectors).relative_to(ROOT)
        if args.build_only:
            print(binary)
            return
        result = subprocess.run([ROOT / "run.sh", "incognito=1", binary], cwd=ROOT,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, check=True)
        transcript = result.stdout
    check(vectors, transcript)


if __name__ == "__main__":
    main()
