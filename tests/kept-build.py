"""After gmake, run python3 tests/kept-build.py.

A build outlives a halt whichever gateway passes the halt on. An edited
gateway is no operator, so init gives it a Channel that can only halt. Here
it asks init for a program that nothing has built.
"""
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time

from compiler_checks import app_jobs
from desktop.recovery import wait

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
GRANT = "      16 => {\n"
ASK = '''
fn askfile service wchan arr byte, id sys.prepare.Hash -> int, opt cap prog std.open_file.OpenFile = sys.prepare.ask service id (sourceof std.open_file.OpenFile)

fn asked service wchan arr byte = {
  let id = try decode sys.prepare.Hash (sys.home.look.unhex "ENTRY")
  select { until (monotime () + 1000000000) => print "test: asking\\n" }
  let _, result = askfile service id
  drop result
}
'''


def exercise(tmp):
    name = f"kept{os.getpid()}"
    disk, link, console = tmp / "disk.img", BUILD / (name + ".store.img"), BUILD / (name + ".console")
    with disk.open("xb") as f:
        f.truncate(1 << 30)
    link.symlink_to(disk)
    env = dict(os.environ, GARDEN_PROFILE=str(tmp))

    def garden(op, *args):
        return subprocess.run([BUILD / "garden", op, "-n", name, *args], cwd=ROOT, env=env, text=True,
                              stdout=subprocess.PIPE, check=True, timeout=180).stdout

    def log():
        return console.read_text(errors="replace")

    def boot():
        """Boot the desktop, let its gateway ask and count the compilers that ran."""
        garden("boot", "offscreen=1", "service=0", "network=0", "system=" + root)
        wait(lambda: "test: asking" in log(), "the gateway's request")
        time.sleep(1)
        wait(lambda: log().count("native us ") == app_jobs(log()), "the builds")
        time.sleep(1)  # init stores the last one
        garden("halt")
        return app_jobs(log())

    try:
        tree = tmp / "src"
        shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns("tests", "c", ".base"))
        shutil.copyfile(ROOT / "tests/fixtures/prepared-editor.g", tree / "prepared.g")
        garden("boot", "offscreen=1", "service=0", "network=0", "gateway=0", "source=1",
               "_build/apps/gateway.g.bin", "_build/apps/source.bin")
        garden("src", "import", tree)
        entry = garden("src", "hash", "main", "prepared.main").split()[0]
        garden("src", "add", entry)
        gateway = tree / "sys/gateway.g"
        text = gateway.read_text()
        assert text.count(GRANT) == 1
        gateway.write_text(text.replace(GRANT, GRANT + "        if let tx = b.tx then let _ = spawn coro asked tx\n")
                           + ASK.replace("ENTRY", entry))
        garden("src", "import", tree)
        root = re.search(r"[0-9a-f]{64}", garden("src", "hash", "main", "sys.garden.main"))[0]
        garden("stage", root)
        garden("halt")
        jobs = [boot(), boot()]
        assert jobs == [2, 0], jobs  # the editor and its worker, once
        print("both builds outlived the halt")
    finally:
        subprocess.run([BUILD / "garden", "halt", "-n", name], cwd=ROOT, env=env, capture_output=True)
        link.unlink()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir="/private/tmp") as scratch:
        exercise(Path(scratch).resolve())
