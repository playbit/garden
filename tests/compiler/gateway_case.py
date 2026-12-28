"""Exercise test homes through an offline Gateway and disposable Source tree."""
import shutil
from pathlib import Path
import re
import runpy
import tempfile

from desktop_case import ROOT, BUILD, GATEWAY, GPU, HOME, wait

THREADS = "src.tests.thread_home.main"
REACH = "src.tests.reach.main"
PROBE = "src.tests.llm_probe.main"
CASES = {THREADS, REACH, PROBE}


def run(directory, versions):
    instance = runpy.run_path(str(ROOT / "tests/source-runtime.py"))["instance"]
    for version in versions:
        def image(name):
            return directory / f"{name}{version}.bin"

        with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
            profile = Path(tmp)
            with instance(profile, BUILD) as (_, console, garden):
                def boot(*args):
                    garden("boot", "offscreen=1", "service=0", "network=0", *args)

                def seen(marker):
                    wait(lambda: marker in console.read_text(), marker)
                    log = console.read_text()
                    assert ": fault:" not in log and "FAILED:" not in log, log[-1800:]
                    return log

                print("test homes", image(THREADS), flush=True)
                boot("compositor=0", "gateway=1", "home=2", "gpu=3", "_build/apps/compositor.g.bin",
                     image(GATEWAY), image(THREADS), image(GPU))
                seen("thread_home: a home, with three threads")
                assert "A darker title bar" in garden("thread", "list")
                assert "a little darker" in garden("thread", "read", "2")
                garden("thread", "say", "2", "test reply")
                assert "test reply" in garden("thread", "read", "2", "2")
                garden("thread", "read", "9", ok=False)
                seen("thread_home: refused a read of thread 9")
                garden("halt")

                tree = profile / "src"
                shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns(".base"))
                boot("gateway=0", "source=1", image(GATEWAY), "_build/apps/source.bin")
                garden("src", "import", tree)
                garden("halt")
                boot("compositor=0", "gateway=1", "source=2", "home=3", "gpu=4",
                     "_build/apps/compositor.g.bin", image(GATEWAY), "_build/apps/source.bin",
                     image(REACH), image(GPU), "_build/tests/wait.bin")
                log = seen("reach: ok")
                assert "reach: pause cell 5: paused" in log and "reach: resume cell 5: resumed" in log
                assert re.search(r"reach: stop cell 5 of incarnation \d+: refused, not the cell there", log)
                assert "reach: show main tests.hello.main:" in log and "fn main" in log
                garden("halt")

                boot("home=0", "gateway=1", "source=2", "gpu=3", "fs=4", "llm=5",
                     image(HOME), image(GATEWAY), "_build/apps/source.bin", image(GPU),
                     "_build/apps/fs.g.bin", image(PROBE))
                seen("llm_probe: GPU")
                seen("home: on screen")
                garden("input", "move 1096 744", "down left", "up left", "key 30 down", "key 30 up",
                       "key 28 down", "key 28 up")
                seen("llm_probe: conversation")
                garden("halt")
