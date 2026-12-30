#!/usr/bin/env python3
"""Check that rejected G float-to-integer conversions fault on Garden."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
CASES = [
    ("byte", "256.0"),
    ("i8", "-129.0"),
    # Construct a quiet NaN from its binary32 representation.
    ("i32", "{ var b = arr 4 byte; store b 0 (u32 0x7FC00000); load f32 b 0 }"),
    ("u64", "18446744073709551616.0"),
]

with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
    directory = Path(tmp)
    tree = directory / "src"
    tree.mkdir()
    shutil.copyfile(ROOT / "src/prelude.g", tree / "prelude.g")
    for target, value in CASES:
        (tree / f"to_{target}.g").write_text(f"fn main = {{ let _ = {target} ({value}) }}\n")
    subprocess.run([sys.executable, "-B", "tools/programs.py", "--build", directory, "--inputs", BUILD / "native",
                    "--tree", tree, *(f"to_{target}.main={target}.bin" for target, _ in CASES)],
                   cwd=ROOT, check=True)
    for target, value in CASES:
        binary = (directory / (target + ".bin")).relative_to(ROOT)
        run = subprocess.run([ROOT / "run.sh", "incognito=1", binary], cwd=ROOT, text=True,
                             stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60, check=True)
        diagnostic = f" {target} out of range\n"
        if diagnostic not in run.stdout or "bedrock: cell 0: fault: BRK" not in run.stdout:
            raise RuntimeError(f"Expected {target} range fault for {value}\n{run.stdout}")
        print(f"{target} conversion produced its expected range fault")
