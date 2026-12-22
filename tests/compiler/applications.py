"""N8.5. Link frozen application closures in G and run the service scenarios."""
from pathlib import Path
import re
import time

import bootstrap
import catalog
import desktop_case
import entry
import gateway_case
import linker
import selfhost
import source
import test
import vault

DIR = test.BUILD / "applications"
CASES = desktop_case.CASES | gateway_case.CASES | vault.CASES | {
    "src.sys.home.drawings.main", catalog.BURST, catalog.REPLICATOR,
    catalog.FILESYSTEM, *catalog.FILES, "src.tests.fs_moves.main", "src.tests.fs_cross.main",
    catalog.FUNDED, "src.tests.funded_parent.main", "src.tests.funded_counter.main",
    "src.tests.entry_empty.main", "src.tests.entry_note.main", "src.tests.entry_bytes.main",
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
    for scenario in (catalog.funded, catalog.files, catalog.backpressure, vault.run,
                     desktop_case.run, gateway_case.run):
        scenario(DIR, ("",))
        print(scenario.__module__, scenario.__name__, "passed")


if __name__ == "__main__":
    stock, _ = selfhost.rebuild()
    build(stock[-1])
    exercise()
