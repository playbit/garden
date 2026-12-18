"""Cross the C and native launchers with both Source compilers on fresh stores."""
from pathlib import Path
import shutil
import sys
import tempfile

import source

sys.path.insert(0, str(source.ROOT / "tests"))
import prepare


def launcher(runtime, build, toolchain):
    # Build once before importing any of the unfamiliar editors.
    with tempfile.TemporaryDirectory(dir=source.BUILD) as name:
        profile = Path(name)
        tree = profile / "src"
        shutil.copytree("src", tree, ignore=shutil.ignore_patterns(".base"))
        with runtime["instance"](profile, build) as (_, console, garden):
            garden("boot", "offscreen=1", "service=0", "network=0", "gateway=0", "source=1",
                   "_build/apps/gateway.g.bin", "_build/apps/source.bin")
            garden("src", "import", tree)
            result = garden("src", "build", "tests.prepare.main")
            image = Path(result.splitlines()[-1]).read_bytes()
            control = prepare.LAUNCHER.read_bytes()
            assert image != control and image[-140:-132] == b"GRNPRG4\0"
            assert image[-140:] == control[-140:]
            job = f"native: build {image[-132:-100].hex()} {toolchain.hex()}"
            assert job.encode() in console.read_bytes()
            path = build / "launcher.bin"
            path.write_bytes(image)
            return path.relative_to(source.ROOT)


def main():
    with source.fixture() as (runtime, build):
        toolchain = source.image(build, source.MAC, "normal")
        native = launcher(runtime, build, toolchain)
        for caller, path in (("C", prepare.LAUNCHER), ("native", native)):
            for editor, guest in (("C", None), ("native", build)):
                print("prepare launcher", caller, "editor and worker", editor, flush=True)
                prepare.exercise(path, native_source=guest)


if __name__ == "__main__":
    main()
