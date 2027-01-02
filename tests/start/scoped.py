"""Scoped starts from native G, with no global exit receiver."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from check import BUILD, ROOT, TEST, command, fresh

with tempfile.TemporaryDirectory(dir=BUILD) as scratch:
    directory = Path(scratch)
    tree = directory / "src"
    shutil.copytree(TEST / "scoped", tree)
    shutil.copyfile(ROOT / "src/tests/entry_empty.g", tree / "empty.g")
    for name in ("std", "std.g", "prelude.g"):
        (tree / name).symlink_to(ROOT / "src" / name)
    subprocess.run([sys.executable, "-B", "tools/native-build.py", "--tree", tree,
                    "--inputs", BUILD / "native", "--out", directory, "--jobs", "2",
                    "racing.main", "failures.main", "empty.main", "supervisor.main"], cwd=ROOT, check=True)
    disk = directory / "test.img"
    fresh(disk)
    words = ("first=3 -- /garden/racing.main.bin /garden/failures.main.bin "
             "/garden/empty.main.bin /garden/supervisor.main.bin")
    log = subprocess.check_output(command(directory, disk, words), cwd=ROOT,
                                  stderr=subprocess.STDOUT, text=True, timeout=55)
    # A deliberate panic can run into the next diagnostic without a newline.
    if (log.count(": fault:") != 3 or log.count("scoped: swallowed fault") != 3
            or "scoped: ok" not in log or "bedrock: all cells exited" not in log):
        raise RuntimeError(log)
    print("scoped: ok")
