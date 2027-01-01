"""Run typed starts and explicit preparation on programs that both of Source's compilers built."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

import entry
import linker
import source
import test

sys.path.insert(0, str(source.ROOT / "tests"))
import prepare


def launcher(runtime, build, toolchain):
    """The launcher by the checked-stream compiler, whose code may differ from make's."""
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
            assert image[-140:] == prepare.LAUNCHER.read_bytes()[-140:]
            job = f"native: build {image[-132:-100].hex()} {toolchain.hex()}"
            runtime["wait"](lambda: job.encode() in console.read_bytes(), "the launcher's job on the console")
            path = build / "launcher.bin"
            path.write_bytes(image)
            return path.relative_to(source.ROOT)


def typed():
    # programs.c supplies the same six prepared handles to each receiver.
    sys.path.insert(0, str(source.ROOT / "tests/start"))
    import programs
    sys.path.pop(0)

    with tempfile.TemporaryDirectory() as scratch:
        directory = Path(scratch)
        tree = programs.prepare(directory)
        profile = entry.inputs(test.BUILD)

        def compile_all(peer):
            for name in ("typed", "editor", "quiet", "data", "model"):
                request = entry.application(tree, name + ".main", profile)
                image = test.exchange(peer, request, linker.PROGRAM_MAX)
                assert image == (directory / (name + ".bin")).read_bytes(), name

        test.session(compile_all, parent="_build/tests/compiler/scan.g.bin", batch=True)
        programs.run(directory, directory / "typed.img")


def main():
    subprocess.run([*source.MAKE, test.BUILD / "snapshot"], check=True)
    with source.fixture(target="guest-frozen") as (runtime, build):
        typed()
        toolchain = source.image(build, source.MAC, "normal")
        checked = launcher(runtime, build, toolchain)
        request = entry.application(Path("src"), "tests.prepare.main", entry.inputs(test.BUILD))
        frozen = []
        test.session(lambda peer: frozen.append(test.exchange(peer, request, linker.PROGRAM_MAX)),
                     parent="_build/tests/compiler/scan.g.bin")
        assert frozen == [prepare.LAUNCHER.read_bytes()]
        for editor in ("native", "source"):
            guest = source.BUILD if editor == "source" else build
            for caller, path in (("make", prepare.LAUNCHER), ("native", checked)):
                print("prepare launcher", caller, "editor and worker", editor, flush=True)
                prepare.exercise(path, source_build=guest)


if __name__ == "__main__":
    main()
