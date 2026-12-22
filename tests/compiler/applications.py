"""N8.5. Link frozen application closures in G and run the service scenarios."""
from pathlib import Path
import re
import subprocess
import time

import bootstrap
import catalog
import desktop_case
import entry
import gateway_case
import linker
import selfhost
import source
import suite
import test
import vault

DIR = test.BUILD / "applications"
STANDALONE = ("select_recv", "cell_wait", "room", "stacks_out", "slice_msg",
              "channel_admission", "compiler_replica", "co_tail", "home_source", "link")
MEASURED = ("lend_bench", "fs_resolver")
CASES = desktop_case.CASES | gateway_case.CASES | vault.CASES | {
    "src.sys.home.drawings.main", catalog.BURST, catalog.REPLICATOR,
    catalog.FILESYSTEM, *catalog.FILES, "src.tests.fs_moves.main", "src.tests.fs_cross.main",
    catalog.FUNDED, "src.tests.funded_parent.main", "src.tests.funded_counter.main",
    catalog.DIRECT_LINK, *catalog.ENTRY, "src.tests.entry.main", "src.sketch.window.main", catalog.MAIL_GRANTS,
    "src.tests.channel_home.main", "src.tests.channel_boot.main", "src.tests.fs_training.main",
    "src.tests.fs_trainer.main", "src.tests.compiler.job.worker", "src.tests.compiler.job.main",
    "src.tests.compiler.open_file.main",
    *(f"src.tests.{name}.main" for name in STANDALONE + MEASURED),
}


def build(parent):
    DIR.mkdir(exist_ok=True)
    initrd = bootstrap.image()
    profile = entry.inputs(test.BUILD)
    for name in sorted(CASES):
        request = entry.application(Path("src"), name.removeprefix("src."), profile)

        def compile_one(peer):
            start = time.perf_counter_ns()
            binary = test.exchange(peer, request, linker.PROGRAM_MAX)
            elapsed = time.perf_counter_ns() - start
            print(name, len(binary), source.digest(binary).hex(), elapsed, "ns")
            (DIR / (name + ".bin")).write_bytes(binary)

        log = test.session(compile_one, parent=parent, image=initrd, batch=True)
        rss = re.findall(rb"reaped KiB (\d+)", log)
        assert len(rss) == 2
        print(name, "peak", int(rss[0]), "KiB")


def exercise():
    for name in STANDALONE:
        binary = DIR / f"src.tests.{name}.main.bin"
        log = subprocess.check_output(["./run.sh", "incognito=1", binary],
                                      text=True, stderr=subprocess.STDOUT, timeout=90)
        suite.output(log, suite.markers(Path(f"src/tests/{name}.g"), "run"), source=True)
        print(name, "passed")
    catalog.measured(DIR, ("",), MEASURED)
    for scenario in (catalog.direct, catalog.entries, catalog.grants, catalog.funded, catalog.files,
                     catalog.backpressure, vault.run, desktop_case.run, gateway_case.run):
        scenario(DIR, ("",))
        print(scenario.__module__, scenario.__name__, "passed")


if __name__ == "__main__":
    stock, _ = selfhost.rebuild()
    build(stock[-1])
    exercise()
